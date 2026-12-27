import Foundation

/// Rewrites IPP URI attribute values (`0x45`) between the loopback proxy and upstream server.
/// Preserves all other attribute tags and trailing document bytes verbatim.
public enum IppUriRewriter {
    /// Example: `ipp://127.0.0.1:19631/printers/Canon_MX490` -> `ipp://localhost/printers/Canon_MX490`.
    public static func rewriteRequestToUpstream(_ rawIPP: Data, localPort: UInt16) -> Data {
        rewriteURIs(in: rawIPP) { uri in
            rewriteLoopbackToUpstream(uri, localPort: localPort)
        }
    }

    /// Example: `ipp://localhost/jobs/42` -> `ipp://127.0.0.1:19631/jobs/42`.
    public static func rewriteResponseToLocal(
        _ rawIPP: Data,
        localPort: UInt16,
        remoteHost: String?
    ) -> Data {
        let normalizedRemote = remoteHost?.lowercased()
        return rewriteURIs(in: rawIPP) { uri in
            rewriteUpstreamToLoopback(
                uri,
                localPort: localPort,
                remoteHost: normalizedRemote
            )
        }
    }

    /// Walks the raw IPP wire stream and transforms every `TAG_URI` (`0x45`) value.
    public static func rewriteURIs(
        in rawIPP: Data,
        transform: (String) -> String
    ) -> Data {
        guard rawIPP.count >= 9 else { return rawIPP }
        var out = Data(capacity: rawIPP.count)
        let start = rawIPP.startIndex
        out.append(rawIPP[start..<(start + 8)])
        var cursor = start + 8

        while cursor < rawIPP.endIndex {
            let tag = rawIPP[cursor]
            cursor += 1
            out.append(tag)

            if tag == IppProtocol.tagEndOfAttributes {
                out.append(rawIPP[cursor..<rawIPP.endIndex])
                return out
            }
            if tag < 0x10 {
                continue
            }

            guard cursor + 2 <= rawIPP.endIndex else { return rawIPP }
            let nameLen = (Int(rawIPP[cursor]) << 8) | Int(rawIPP[cursor + 1])
            let nameEnd = cursor + 2 + nameLen
            guard nameEnd + 2 <= rawIPP.endIndex else { return rawIPP }
            out.append(rawIPP[cursor..<nameEnd])
            cursor = nameEnd

            let valueLen = (Int(rawIPP[cursor]) << 8) | Int(rawIPP[cursor + 1])
            let valueStart = cursor + 2
            let valueEnd = valueStart + valueLen
            guard valueEnd <= rawIPP.endIndex else { return rawIPP }

            if tag == IppProtocol.tagURI,
               let original = String(data: rawIPP[valueStart..<valueEnd], encoding: .utf8)
            {
                let rewritten = Data(transform(original).utf8)
                if rewritten.count <= Int(UInt16.max) {
                    out.append(UInt8((rewritten.count >> 8) & 0xff))
                    out.append(UInt8(rewritten.count & 0xff))
                    out.append(rewritten)
                } else {
                    out.append(rawIPP[cursor..<valueEnd])
                }
            } else {
                out.append(rawIPP[cursor..<valueEnd])
            }
            cursor = valueEnd
        }

        return rawIPP
    }

    //#region Helpers
    private static func rewriteLoopbackToUpstream(_ uri: String, localPort: UInt16) -> String {
        guard var components = URLComponents(string: uri),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              scheme == "ipp" || scheme == "ipps" || scheme == "http" || scheme == "https"
        else {
            return uri
        }
        let isLocalHost = host == "127.0.0.1" || host == "localhost" || host == "::1"
        guard isLocalHost, components.port == Int(localPort) else { return uri }
        components.scheme = "ipp"
        components.host = "localhost"
        components.port = nil
        return components.string ?? uri
    }

    private static func rewriteUpstreamToLoopback(
        _ uri: String,
        localPort: UInt16,
        remoteHost: String?
    ) -> String {
        guard var components = URLComponents(string: uri),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              scheme == "ipp" || scheme == "ipps"
        else {
            return uri
        }
        let matchesUpstream = host == "localhost"
            || host == "127.0.0.1"
            || (remoteHost != nil && host == remoteHost)
        guard matchesUpstream else { return uri }
        components.scheme = "ipp"
        components.host = "127.0.0.1"
        components.port = Int(localPort)
        return components.string ?? uri
    }
    //#endregion
}
