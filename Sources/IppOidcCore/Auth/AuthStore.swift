import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Persistence interface for `StoredAuthState`.
public protocol AuthStorage: Sendable {
    func load() -> StoredAuthState?
    func save(_ state: StoredAuthState) throws
    func clear() throws
}

/// Atomic 0600 file-backed store under `Application Support/IPP OIDC/session.json`.
/// Avoids macOS Keychain ACL prompts whenever an ad-hoc signed app auto-updates.
public final class FileAuthStore: AuthStorage, @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("IPP OIDC", isDirectory: true)
            .appendingPathComponent("session.json")
    }

    public func load() -> StoredAuthState? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(StoredAuthState.self, from: data)
    }

    public func save(_ state: StoredAuthState) throws {
        lock.lock()
        defer { lock.unlock() }

        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)

        // Write to a sibling temp file with 0600 permissions, then atomically rename into place.
        let tempURL = dir.appendingPathComponent(".session-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(tempURL.path, fileURL.path) != 0 {
            let err = POSIXErrorCode(rawValue: errno) ?? .EIO
            try? FileManager.default.removeItem(at: tempURL)
            throw POSIXError(err)
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
