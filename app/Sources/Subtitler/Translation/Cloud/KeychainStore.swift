import Foundation
import Security

/// Where API keys live. The app never keeps a key in UI state; it's read when a request is built.
protocol SecretStore: Sendable {
    /// The secret itself: only when sending a request.
    func read(_ name: String) -> String?
    /// Whether a secret is saved, without reading it (no Keychain prompt).
    func contains(_ name: String) -> Bool
    /// "••••1234": all the UI may ever show of a saved key, without reading the key.
    func hint(_ name: String) -> String?
    func save(_ secret: String, for name: String) throws
    func delete(_ name: String) throws
}

enum SecretHint {
    static func of(_ secret: String) -> String { "••••" + String(secret.suffix(4)) }
}

enum SecretStoreError: LocalizedError {
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            "The Keychain refused the change (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"))."
        }
    }
}

/// API keys in the macOS Keychain, only readable while the Mac is unlocked, never synced to
/// other devices (iCloud Keychain) or backups.
///
/// All of one store's secrets live in a single item (a small JSON dictionary). Without an
/// Apple team ID macOS asks before an app reads each item, so one item per key meant one
/// prompt per key: an OpenSubtitles download (key and password) or a film with a cloud key
/// and a TMDB key asked twice. Keys saved by older builds as items of their own are moved in
/// the first time they're read.
struct KeychainStore: SecretStore {
    static let app = KeychainStore(servicePrefix: "com.syantxhub.subtitler.cloud.")

    let servicePrefix: String
    var itemLabel = "Subtitler API key"
    private static let account = "api-key"
    /// The item holding every secret of this store.
    private static let vault = "all"

    /// Tests: forget what was read, so the next read goes to the Keychain.
    static func forgetLoaded() { lock.withLock { loaded = [:] } }

    /// One Keychain read at a time, so two callers wanting a key at once see one prompt.
    private static let lock = NSLock()
    /// Each store's secrets once read, kept for the app's lifetime: a film is hundreds of
    /// requests. Private here, so no view can snapshot or show it.
    nonisolated(unsafe) private static var loaded: [String: [String: String]] = [:]

    func read(_ name: String) -> String? {
        Self.lock.withLock {
            guard var secrets = try? loadVault() else { return nil }
            if let secret = secrets[name] { return secret }
            guard let legacy = readItem(name) else { return nil }
            secrets[name] = legacy
            if writeVault(secrets) == errSecSuccess { deleteItem(name) }
            return legacy
        }
    }

    func contains(_ name: String) -> Bool { hint(name) != nil }

    /// Stored beside the keys as an attribute when they're saved, so showing it never reads a key.
    func hint(_ name: String) -> String? {
        if let hint = vaultHints()[name] { return hint }
        guard let legacy = attributes(name) else { return nil }
        return legacy[kSecAttrComment as String] as? String ?? "••••"
    }

    func save(_ secret: String, for name: String) throws {
        try Self.lock.withLock {
            // Couldn't read what's there (permission refused): writing now would lose the rest.
            var secrets = try loadVault()
            secrets[name] = secret
            let status = writeVault(secrets)
            guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
            deleteItem(name)
        }
    }

    func delete(_ name: String) throws {
        try Self.lock.withLock {
            // Only read the vault (which can ask permission) when the key is in it.
            if vaultHints()[name] != nil {
                var secrets = try loadVault()
                secrets.removeValue(forKey: name)
                let status = secrets.isEmpty ? deleteItem(Self.vault) : writeVault(secrets)
                if secrets.isEmpty, status == errSecSuccess { Self.loaded[servicePrefix] = [:] }
                guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw SecretStoreError.keychain(status) }
            }
            let status = deleteItem(name)
            guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw SecretStoreError.keychain(status) }
        }
    }

    /// "••••1234" per key, from the vault's attributes: no permission needed.
    private func vaultHints() -> [String: String] {
        guard let comment = attributes(Self.vault)?[kSecAttrComment as String] as? String,
              let hints = try? JSONDecoder().decode([String: String].self, from: Data(comment.utf8)) else { return [:] }
        return hints
    }

    /// This store's secrets, [:] when none are saved. Throws when the Keychain wouldn't give
    /// them (the viewer clicked Deny), which isn't remembered, so the next use asks again.
    private func loadVault() throws -> [String: String] {
        if let secrets = Self.loaded[servicePrefix] { return secrets }
        var secrets: [String: String] = [:]
        switch readData(Self.vault) {
        case .success(let data?):
            // Unreadable contents: refuse rather than let the next save overwrite every key.
            guard let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
                throw SecretStoreError.keychain(errSecDecode)
            }
            secrets = decoded
        case .success(nil):
            break
        case .failure(let error):
            throw error
        }
        Self.loaded[servicePrefix] = secrets
        return secrets
    }

    private func writeVault(_ secrets: [String: String]) -> OSStatus {
        guard let data = try? JSONEncoder().encode(secrets),
              let hints = try? JSONEncoder().encode(secrets.mapValues(SecretHint.of)) else { return errSecParam }
        let comment = String(decoding: hints, as: UTF8.self)
        // Update in place: deleting first would lose every key if the new item couldn't be added.
        let changes: [String: Any] = [kSecValueData as String: data, kSecAttrComment as String: comment]
        for dataProtection in [true, false] {
            let status = SecItemUpdate(base(Self.vault, dataProtection: dataProtection) as CFDictionary, changes as CFDictionary)
            if status == errSecSuccess { Self.loaded[servicePrefix] = secrets; return status }
            if ![errSecItemNotFound, errSecMissingEntitlement].contains(status) { return status }
        }
        var status = add(Self.vault, data, comment: comment, dataProtection: true)
        // The data-protection keychain needs a keychain-access-groups entitlement, which
        // ad-hoc signed builds don't have; the login keychain works everywhere.
        if status == errSecMissingEntitlement { status = add(Self.vault, data, comment: comment, dataProtection: false) }
        if status == errSecSuccess { Self.loaded[servicePrefix] = secrets }
        return status
    }

    /// A key saved by an older build in an item of its own.
    private func readItem(_ name: String) -> String? {
        guard case .success(let data?) = readData(name) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// nil data: no such item. A failure: there is one, but it couldn't be read.
    private func readData(_ name: String) -> Result<Data?, SecretStoreError> {
        var failure: OSStatus?
        for dataProtection in [true, false] {
            var query = base(name, dataProtection: dataProtection)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data { return .success(data) }
            if ![errSecItemNotFound, errSecMissingEntitlement].contains(status) { failure = status }
        }
        return failure.map { .failure(.keychain($0)) } ?? .success(nil)
    }

    /// Reading an item's attributes (not its data) doesn't need the user's permission.
    private func attributes(_ name: String) -> [String: Any]? {
        for dataProtection in [true, false] {
            var query = base(name, dataProtection: dataProtection)
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let attributes = result as? [String: Any] {
                return attributes
            }
        }
        return nil
    }

    /// errSecItemNotFound when there was nothing to delete.
    @discardableResult
    private func deleteItem(_ name: String) -> OSStatus {
        var outcome = errSecItemNotFound
        for dataProtection in [true, false] {
            let status = SecItemDelete(base(name, dataProtection: dataProtection) as CFDictionary)
            if status == errSecMissingEntitlement || status == errSecItemNotFound { continue }
            // A failure on either keychain wins over a success on the other.
            if outcome == errSecSuccess || outcome == errSecItemNotFound { outcome = status }
        }
        return outcome
    }

    private func add(_ name: String, _ data: Data, comment: String, dataProtection: Bool) -> OSStatus {
        var item = base(name, dataProtection: dataProtection)
        item[kSecValueData as String] = data
        item[kSecAttrComment as String] = comment
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = itemLabel
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func base(_ name: String, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: servicePrefix + name,
            kSecAttrAccount as String: Self.account,
            kSecAttrSynchronizable as String: false,
        ]
        if dataProtection { query[kSecUseDataProtectionKeychain as String] = true }
        return query
    }
}

/// For tests and `--snapshot`: nothing touches the real Keychain.
final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String]

    init(_ secrets: [String: String] = [:]) { self.secrets = secrets }

    func read(_ name: String) -> String? { lock.withLock { secrets[name] } }
    func contains(_ name: String) -> Bool { read(name) != nil }
    func hint(_ name: String) -> String? { read(name).map(SecretHint.of) }
    func save(_ secret: String, for name: String) throws { lock.withLock { secrets[name] = secret } }
    func delete(_ name: String) throws { _ = lock.withLock { secrets.removeValue(forKey: name) } }
}
