import Foundation
import IppOidcCore
import Network

/// Localhost IPP/HTTP proxy (`127.0.0.1`) that injects fresh OIDC Bearer tokens for macOS CUPS.
final class LoopbackIppProxy: @unchecked Sendable {
    static let preferredPort: UInt16 = 19631

    private let authManager: AuthManager
    private let transport: HTTPTransport
    private let queue = DispatchQueue(label: "family.full.ippoidc.proxy", attributes: .concurrent)
    private let lock = NSLock()
    private var listener: NWListener?
    private var currentPort: UInt16 = 0

    init(authManager: AuthManager, transport: HTTPTransport) {
        self.authManager = authManager
        self.transport = transport
    }

    var listeningPort: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return currentPort
    }

    func start() async throws -> UInt16 {
        if listeningPort > 0 {
            return listeningPort
        }
        do {
            return try await startListener(port: Self.preferredPort)
        } catch {
            return try await startListener(port: nil)
        }
    }

    func stop() {
        lock.lock()
        let active = listener
        listener = nil
        currentPort = 0
        lock.unlock()
        active?.cancel()
    }

    //#region Listener lifecycle
    private func startListener(port: UInt16?) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener = try NWListener(using: params)
        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let boundPort = newListener.port?.rawValue ?? 0
                    guard boundPort > 0 else {
                        if once.tryMark() {
                            newListener.cancel()
                            continuation.resume(throwing: ProxyError.failedToBind)
                        }
                        return
                    }
                    self.lock.lock()
                    self.listener = newListener
                    self.currentPort = boundPort
                    self.lock.unlock()
                    if once.tryMark() {
                        continuation.resume(returning: boundPort)
                    }

                case .failed(let error):
                    newListener.cancel()
                    if once.tryMark() {
                        continuation.resume(throwing: error)
                    }

                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            newListener.start(queue: queue)
        }
    }
    //#endregion

    //#region Connection handling
    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        Task {
            await processConnection(connection)
        }
    }

    private func processConnection(_ connection: NWConnection) async {
        defer { connection.cancel() }
        do {
            guard let request = try await readHTTPRequest(from: connection) else {
                return
            }
            let responseBytes = await forwardRequest(request)
            try? await sendAll(responseBytes, on: connection)
        } catch let wireError as HttpWireError {
            let status: Int
            switch wireError {
            case .headersTooLarge, .bodyTooLarge:
                status = 413
            case .malformedRequest, .malformedChunk:
                status = 400
            }
            let response = HttpWireCodec.serializeResponse(statusCode: status)
            try? await sendAll(response, on: connection)
        } catch {
            let response = HttpWireCodec.serializeResponse(statusCode: 502)
            try? await sendAll(response, on: connection)
        }
    }

    private func readHTTPRequest(from connection: NWConnection) async throws -> IncomingHTTPRequest? {
        var buffer = Data()
        var parsedHead: ParsedHTTPHead?
        var sentContinue = false

        while true {
            if parsedHead == nil {
                if let head = try HttpWireCodec.parseRequestHead(from: buffer) {
                    parsedHead = head
                    if head.expectsContinue && !sentContinue {
                        sentContinue = true
                        try await sendAll(HttpWireCodec.serializeContinueResponse(), on: connection)
                    }
                }
            }

            if let head = parsedHead {
                let bodySlice = buffer.subdata(in: head.bodyStartOffset..<buffer.count)
                if head.isChunked {
                    if let decodedBody = try HttpWireCodec.tryDecodeChunkedBody(from: bodySlice) {
                        return IncomingHTTPRequest(head: head, body: decodedBody)
                    }
                } else if let contentLength = head.contentLength {
                    if bodySlice.count >= contentLength {
                        return IncomingHTTPRequest(
                            head: head,
                            body: bodySlice.prefix(contentLength)
                        )
                    }
                } else {
                    return IncomingHTTPRequest(head: head, body: Data())
                }
            }

            guard let chunk = try await receiveChunk(from: connection) else {
                if let head = parsedHead, !head.isChunked, head.contentLength == nil {
                    return IncomingHTTPRequest(head: head, body: Data())
                }
                return nil
            }
            buffer.append(chunk)
            if buffer.count > HttpWireCodec.maxBodyBytes + HttpWireCodec.maxHeaderBytes {
                throw HttpWireError.bodyTooLarge
            }
        }
    }

    private func forwardRequest(_ incoming: IncomingHTTPRequest) async -> Data {
        guard let serverURLString = await authManager.currentServerURL(),
              let upstreamURL = buildUpstreamURL(serverURL: serverURLString, target: incoming.head.target)
        else {
            return HttpWireCodec.serializeResponse(statusCode: 503)
        }

        let localPort = listeningPort
        let contentType = incoming.head.headerValue("content-type")
        let isIPP = contentType?.lowercased().hasPrefix(IppProtocol.contentType) ?? false

        let upstreamBody: Data?
        if incoming.body.isEmpty {
            upstreamBody = nil
        } else if isIPP {
            upstreamBody = IppUriRewriter.rewriteRequestToUpstream(incoming.body, localPort: localPort)
        } else {
            upstreamBody = incoming.body
        }

        do {
            var token = try await authManager.getValidAccessToken(forceRefresh: false)
            for attempt in 0..<2 {
                var headers: [String: String] = [
                    "Authorization": "Bearer \(token)",
                ]
                if let contentType {
                    headers["Content-Type"] = contentType
                }
                if let accept = incoming.head.headerValue("accept") {
                    headers["Accept"] = accept
                }

                let response = try await transport.send(
                    HTTPTransportRequest(
                        method: incoming.head.method,
                        url: upstreamURL,
                        headers: headers,
                        body: upstreamBody
                    )
                )

                if response.statusCode == 401 && attempt == 0 {
                    token = try await authManager.getValidAccessToken(forceRefresh: true)
                    continue
                }
                if response.statusCode == 401 || response.statusCode == 403 {
                    // Return 503 rather than 401 so macOS Print Center does not prompt for Basic auth.
                    return HttpWireCodec.serializeResponse(statusCode: 503)
                }

                let responseContentType = response.headerValue("content-type")
                let responseIsIPP = responseContentType?.lowercased().hasPrefix(IppProtocol.contentType) ?? false
                let responseBody = responseIsIPP
                    ? IppUriRewriter.rewriteResponseToLocal(
                        response.body,
                        localPort: localPort,
                        remoteHost: upstreamURL.host
                    )
                    : response.body

                return HttpWireCodec.serializeResponse(
                    statusCode: response.statusCode,
                    contentType: responseContentType,
                    body: responseBody
                )
            }
            return HttpWireCodec.serializeResponse(statusCode: 503)
        } catch {
            return HttpWireCodec.serializeResponse(statusCode: 503)
        }
    }

    private func buildUpstreamURL(serverURL: String, target: String) -> URL? {
        guard var base = URLComponents(string: serverURL) else { return nil }
        let cleanTarget: String
        if let parsedTarget = URLComponents(string: target), parsedTarget.scheme != nil {
            cleanTarget = parsedTarget.percentEncodedPath
        } else {
            cleanTarget = target
        }
        let parts = cleanTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = String(parts[0])
        base.percentEncodedPath = pathPart.hasPrefix("/") ? pathPart : "/\(pathPart)"
        base.percentEncodedQuery = parts.count > 1 ? String(parts[1]) : nil
        return base.url
    }

    private func receiveChunk(from connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func sendAll(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
    //#endregion
}

private struct IncomingHTTPRequest {
    let head: ParsedHTTPHead
    let body: Data
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false

    func tryMark() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if marked { return false }
        marked = true
        return true
    }
}

private enum ProxyError: Error, LocalizedError {
    case failedToBind

    var errorDescription: String? {
        "Failed to bind loopback IPP proxy"
    }
}
