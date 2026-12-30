import SplashdownCore
import Foundation
import Security

/// Keeps secret values in the user's login Keychain: encrypted at rest and locked with the Mac.
///
/// All values live in one Keychain item, so macOS asks for access at most once
/// (per app update, until the app is signed with a Developer ID) rather than once per secret.
public final class KeychainSecretStore: SecretStore {
    public let service: String
    let account = "secrets"
    /// How the item is named in Keychain Access.
    let label: String
    let purpose: String

    public init(service: String = "io.github.splashdown-terminal.splashdown.secrets", label: String = "Splashdown secrets",
                purpose: String = "Secret environment variables for Splashdown sessions") {
        self.service = service
        self.label = label
        self.purpose = purpose
    }

    /// The store for a Splashdown home. A relocated home (development, tests) gets its own item.
    public static func forHome(_ paths: SplashdownPaths) -> KeychainSecretStore {
        KeychainSecretStore(service: service("io.github.splashdown-terminal.splashdown.secrets", for: paths), label: "\(appName(for: paths)) secrets")
    }

    /// The item holding the key that opens what "Improve my workflow" has counted. An item of its
    /// own, so deleting what was counted can delete its key without touching the secrets.
    public static func workflowKey(forHome paths: SplashdownPaths) -> KeychainSecretStore {
        KeychainSecretStore(service: service("io.github.splashdown-terminal.splashdown.workflow", for: paths), label: "\(appName(for: paths)) workflow key",
                            purpose: "Opens what Splashdown has counted for Improve my workflow")
    }

    /// Told apart in Keychain Access and in macOS's questions.
    static func appName(for paths: SplashdownPaths) -> String {
        (paths.isStandardHome(of: .dev) ? AppVariant.dev : .release).name
    }

    static func service(_ base: String, for paths: SplashdownPaths) -> String {
        // The released app's, whichever app asks: Splashdown Dev's own folder gets items of its own like any other.
        if paths == SplashdownPaths(environment: ["HOME": NSHomeDirectory()], variant: .release) { return base }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in paths.home.path.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return base + "." + String(hash, radix: 16)
    }

    public var location: String { "macOS Keychain (\(service))" }

    var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() throws -> [ID: String] {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainSecretStore.error(status, "read") }
        guard let values = try? JSONDecoder().decode([ID: String].self, from: data) else {
            throw SecretStoreError("The Keychain item “\(service)” does not hold what Splashdown stored there")
        }
        return values
    }

    public func save(_ values: [ID: String]) throws {
        if values.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainSecretStore.error(status, "update") }
            return
        }
        let data = try JSONEncoder().encode(values)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            item[kSecAttrDescription as String] = purpose
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainSecretStore.error(status, "update") }
    }

    static func error(_ status: OSStatus, _ verb: String) -> SecretStoreError {
        let text = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
        return SecretStoreError("Splashdown could not \(verb) its secrets in the Keychain: \(text)")
    }
}
