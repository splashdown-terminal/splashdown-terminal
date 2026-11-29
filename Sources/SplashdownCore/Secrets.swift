import Foundation

/// Where secret values are kept. The whole set is one record, keyed by secret id.
public protocol SecretStore: AnyObject {
    func load() throws -> [ID: String]
    func save(_ values: [ID: String]) throws
    /// Shown to the user: where the values are.
    var location: String { get }
}

public struct SecretStoreError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// Keeps values in memory only (tests).
public final class MemorySecretStore: SecretStore {
    public var values: [ID: String]
    public var failure: SecretStoreError?
    public init(_ values: [ID: String] = [:]) { self.values = values }
    public var location: String { "memory" }
    public func load() throws -> [ID: String] {
        if let failure { throw failure }
        return values
    }
    public func save(_ values: [ID: String]) throws {
        if let failure { throw failure }
        self.values = values
    }
}

/// Keeps values in a plain file that only the user can read. Not safe storage: it exists for
/// automated tests, which must not touch the real Keychain, and is used only when
/// `SPLASHDOWN_SECRETS_FILE` names a path.
public final class FileSecretStore: SecretStore {
    let url: URL
    public init(url: URL) { self.url = url }
    public var location: String { url.path }
    public func load() throws -> [ID: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            return try JSONDecoder().decode([ID: String].self, from: Data(contentsOf: url))
        } catch {
            throw SecretStoreError("The secrets file could not be read")
        }
    }
    public func save(_ values: [ID: String]) throws {
        try AtomicFile.write(try JSONEncoder().encode(values), to: url)
        chmod(url.path, 0o600)
    }
}
