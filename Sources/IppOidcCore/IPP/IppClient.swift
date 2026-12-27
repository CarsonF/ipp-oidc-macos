import Foundation

/// Authenticated IPP-over-HTTPS client for enumerating CUPS queues or standalone IPP printers.
public actor IppClient {
    public static let defaultIPPPath = "/ipp/print"
    public static let defaultStandaloneName = "ipp"

    private let transport: HTTPTransport
    private let tokenProvider: AuthTokenProvider
    private var nextRequestId: Int32 = 1

    public init(transport: HTTPTransport, tokenProvider: AuthTokenProvider) {
        self.transport = transport
        self.tokenProvider = tokenProvider
    }

    public func getPrinters(serverURL: String) async throws -> [CupsPrinterSummary] {
        let enteredPath = extractNormalizedPath(serverURL)
        if !enteredPath.isEmpty {
            let fallbackName = defaultQueueNameForPath(enteredPath)
            let summary = try await fetchSinglePrinter(
                serverURL: serverURL,
                fallbackQueueName: fallbackName,
                endpointPath: enteredPath
            )
            return [summary]
        }

        let request = IppOperations.buildCupsGetPrinters(requestId: nextId())
        let response: IppMessage
        do {
            response = try await executeIPP(
                url: try buildEndpointURL(serverURL: serverURL, path: "/"),
                body: IppCodec.encode(request)
            )
        } catch let httpError as IppHTTPError where httpError.httpCode == 404 || httpError.httpCode == 405 {
            return try await probeStandaloneIPP(serverURL: serverURL, allowEmptyOnNotFound: false)
        }

        if Self.cupsFallbackStatusCodes.contains(response.code) {
            let allowEmpty = response.code == IppProtocol.statusClientErrorNotFound
            return try await probeStandaloneIPP(serverURL: serverURL, allowEmptyOnNotFound: allowEmpty)
        }

        return try IppOperations.parseCupsGetPrinters(response)
    }

    //#region Helpers
    private static let cupsFallbackStatusCodes: Set<UInt16> = [
        IppProtocol.statusServerErrorOperationNotSupported,
        IppProtocol.statusClientErrorNotFound,
        IppProtocol.statusClientErrorBadRequest,
    ]

    private func fetchSinglePrinter(
        serverURL: String,
        fallbackQueueName: String,
        endpointPath: String
    ) async throws -> CupsPrinterSummary {
        let cleanPath = normalizeEndpointPath(endpointPath)
        let request = IppOperations.buildGetPrinterAttributes(
            requestId: nextId(),
            printerURI: IppOperations.localEndpointURI(cleanPath)
        )
        let response = try await executeIPP(
            url: try buildEndpointURL(serverURL: serverURL, path: cleanPath),
            body: IppCodec.encode(request)
        )
        return try IppOperations.parseSinglePrinter(
            response,
            fallbackQueueName: fallbackQueueName,
            endpointPath: cleanPath
        )
    }

    private func probeStandaloneIPP(
        serverURL: String,
        allowEmptyOnNotFound: Bool
    ) async throws -> [CupsPrinterSummary] {
        do {
            let summary = try await fetchSinglePrinter(
                serverURL: serverURL,
                fallbackQueueName: Self.defaultStandaloneName,
                endpointPath: Self.defaultIPPPath
            )
            return [summary]
        } catch let httpErr as IppHTTPError where allowEmptyOnNotFound && httpErr.httpCode == 404 {
            return []
        } catch let ippErr as IppProtocolError
            where allowEmptyOnNotFound && ippErr.statusCode == IppProtocol.statusClientErrorNotFound
        {
            return []
        }
    }

    private func executeIPP(url: URL, body: Data) async throws -> IppMessage {
        var token = try await tokenProvider.getValidAccessToken(forceRefresh: false)
        for attempt in 0..<2 {
            let response = try await transport.send(
                HTTPTransportRequest(
                    method: "POST",
                    url: url,
                    headers: [
                        "Authorization": "Bearer \(token)",
                        "Content-Type": IppProtocol.contentType,
                        "Accept": IppProtocol.contentType,
                    ],
                    body: body
                )
            )

            if response.statusCode == 401 && attempt == 0 {
                token = try await tokenProvider.getValidAccessToken(forceRefresh: true)
                continue
            }
            if response.statusCode == 401 {
                throw IppAuthError.sessionExpired("Server rejected Bearer token (HTTP 401)")
            }
            if response.statusCode == 403 {
                throw IppAuthError.forbidden("Account is not authorized to print (HTTP 403)")
            }
            guard (200..<300).contains(response.statusCode) else {
                throw IppHTTPError(
                    httpCode: response.statusCode,
                    message: "IPP HTTP error \(response.statusCode)"
                )
            }
            return try IppCodec.decode(response.body)
        }
        throw IppAuthError.sessionExpired("Server rejected Bearer token (HTTP 401)")
    }

    private func buildEndpointURL(serverURL: String, path: String) throws -> URL {
        guard var components = URLComponents(string: serverURL.trimmingTrailingSlashes()) else {
            throw OAuthDiscoveryError.invalidURL(serverURL)
        }
        components.path = normalizeEndpointPath(path)
        components.query = nil
        components.fragment = nil
        guard let url = components.url else {
            throw OAuthDiscoveryError.invalidURL(serverURL)
        }
        return url
    }

    private func extractNormalizedPath(_ serverURL: String) -> String {
        guard let path = URLComponents(string: serverURL.trimmingTrailingSlashes())?.path else {
            return ""
        }
        let clean = path.trimmingTrailingSlashes()
        return clean.isEmpty || clean == "/" ? "" : clean
    }

    private func normalizeEndpointPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" { return "/" }
        return "/" + trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func defaultQueueNameForPath(_ endpointPath: String) -> String {
        let clean = normalizeEndpointPath(endpointPath)
        if clean.hasPrefix("/printers/") {
            return String(clean.dropFirst("/printers/".count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .nilIfEmpty ?? Self.defaultStandaloneName
        }
        return Self.defaultStandaloneName
    }

    private func nextId() -> Int32 {
        let id = nextRequestId
        nextRequestId = id == Int32.max ? 1 : id + 1
        return id
    }
    //#endregion
}

public struct IppHTTPError: Error, LocalizedError, Sendable, Equatable {
    public let httpCode: Int
    public let message: String

    public init(httpCode: Int, message: String) {
        self.httpCode = httpCode
        self.message = message
    }

    public var errorDescription: String? { message }
}
