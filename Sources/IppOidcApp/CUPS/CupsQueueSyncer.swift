import Foundation
import IppOidcCore

/// Synchronizes IPP OIDC-managed local macOS CUPS queues using `/usr/sbin/lpadmin`.
actor CupsQueueSyncer {
    func sync(
        printers: [CupsPrinterSummary],
        proxyPort: UInt16,
        serverName: String?,
        serverURL: String,
        previouslyManaged: [String]
    ) async throws -> [String] {
        let existingURIs = listExistingQueueURIs()
        var desiredQueues: [String] = []

        for printer in printers {
            let localName = CupsQueueNaming.localQueueName(forRemoteQueue: printer.queueName)
            let targetURI = CupsQueueNaming.localProxyURI(
                port: proxyPort,
                endpointPath: printer.endpointPath
            )
            desiredQueues.append(localName)

            let needsDriverSetup = existingURIs[localName] != targetURI
            if needsDriverSetup {
                // Run `-m everywhere` before `-D`/`-L` so PPD generation cannot wipe metadata.
                try runCommand(
                    "/usr/sbin/lpadmin",
                    arguments: ["-p", localName, "-E", "-v", targetURI, "-m", "everywhere"]
                )
            }

            var metadataArgs = ["-p", localName, "-E", "-D", printer.displayName]
            if let location = CupsQueueNaming.resolvedLocation(
                printerLocation: printer.location,
                serverName: serverName,
                serverURL: serverURL
            ) {
                metadataArgs.append(contentsOf: ["-L", location])
            }
            try runCommand("/usr/sbin/lpadmin", arguments: metadataArgs)
        }

        let desiredSet = Set(desiredQueues)
        let managedNow = Set(previouslyManaged).union(
            existingURIs.keys.filter { CupsQueueNaming.isManagedQueue($0) }
        )
        for stale in managedNow where !desiredSet.contains(stale) {
            _ = try? runCommand("/usr/sbin/lpadmin", arguments: ["-x", stale])
        }

        return desiredQueues.sorted()
    }

    func removeAllManaged(previouslyManaged: [String]) async {
        let existing = listExistingQueueURIs().keys.filter { CupsQueueNaming.isManagedQueue($0) }
        let allToRemove = Set(previouslyManaged).union(existing)
        for queue in allToRemove {
            _ = try? runCommand("/usr/sbin/lpadmin", arguments: ["-x", queue])
        }
    }

    //#region Helpers
    private func listExistingQueueURIs() -> [String: String] {
        guard let output = try? runCommand("/usr/bin/lpstat", arguments: ["-v"]) else {
            return [:]
        }
        var result: [String: String] = [:]
        for line in output.split(separator: "\n") {
            // Format: "device for IPPOIDC_Canon_MX490: ipp://127.0.0.1:19631/printers/Canon_MX490"
            guard line.hasPrefix("device for "),
                  let colonIndex = line.firstIndex(of: ":")
            else {
                continue
            }
            let nameStart = line.index(line.startIndex, offsetBy: "device for ".count)
            let name = String(line[nameStart..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let uri = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                result[name] = uri
            }
        }
        return result
    }

    @discardableResult
    private func runCommand(_ path: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        process.waitUntilExit()

        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw CupsSyncError.commandFailed(
                command: "\(path) \(arguments.joined(separator: " "))",
                status: process.terminationStatus,
                stderr: errText
            )
        }
        return String(data: outData, encoding: .utf8) ?? ""
    }
    //#endregion
}

enum CupsSyncError: Error, LocalizedError {
    case commandFailed(command: String, status: Int32, stderr: String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(_, let status, let stderr):
            if stderr.isEmpty {
                return "CUPS printer setup failed (exit \(status))"
            }
            return "CUPS printer setup failed: \(stderr)"
        }
    }
}
