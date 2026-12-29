import Foundation
import Security
#if os(macOS)
import Darwin
#endif

/// Prevents legacy macOS file-based Keychain ACL mismatches from blocking `@MainActor`
/// indefinitely inside `SecKeychainItemCopyContent` / `SecurityServer`.
enum NonInteractiveKeychain {
    #if os(macOS)
    private static let lock = NSLock()
    private typealias GetAllowedFn = @convention(c) (UnsafeMutablePointer<DarwinBoolean>?) -> OSStatus
    private typealias SetAllowedFn = @convention(c) (DarwinBoolean) -> OSStatus
    private static let getAllowed: GetAllowedFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainGetUserInteractionAllowed") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetAllowedFn.self)
    }()
    private static let setAllowed: SetAllowedFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainSetUserInteractionAllowed") else {
            return nil
        }
        return unsafeBitCast(sym, to: SetAllowedFn.self)
    }()
    #endif

    static func perform<T>(_ body: () -> T) -> T {
        #if os(macOS)
        lock.lock()
        var previous: DarwinBoolean = true
        let hadPrevious = getAllowed?(&previous) == errSecSuccess
        _ = setAllowed?(false)
        defer {
            _ = setAllowed?(hadPrevious ? previous : true)
            lock.unlock()
        }
        return body()
        #else
        return body()
        #endif
    }
}

/// Secure storage helper using system Keychain for passwords, with memory cache fallback.
public final class KeychainStore: @unchecked Sendable {
    public static let shared = KeychainStore()

    public static let defaultServiceName = "com.aethernative.aetherscreens.credentials"
    /// Service used by builds released under the TailScreens name. Items are moved to the current service on first read.
    public static let legacyServiceName = "com.tailscreens.credentials"

    private let serviceName: String
    private let legacyServiceName: String?
    private var inMemoryStore: [String: String] = [:]
    private var knownMissingKeys: Set<String> = []
    private let lock = NSLock()
    private var writeOverride: ((Data, String, String) -> Bool)?
    private var readOverride: ((String, String) -> Data?)?
    private var deleteOverride: ((String, String) -> OSStatus)?

    public init(serviceName: String = KeychainStore.defaultServiceName,
                legacyServiceName: String? = KeychainStore.legacyServiceName) {
        self.serviceName = serviceName
        self.legacyServiceName = legacyServiceName
    }

    convenience init(serviceName: String, legacyServiceName: String? = nil,
                     readOverride: ((String, String) -> Data?)? = nil,
                     deleteOverride: ((String, String) -> OSStatus)? = nil,
                     writeOverride: @escaping (Data, String, String) -> Bool) {
        self.init(serviceName: serviceName, legacyServiceName: legacyServiceName)
        self.readOverride = readOverride
        self.deleteOverride = deleteOverride
        self.writeOverride = writeOverride
    }

    /// Purge cached plaintext passwords and negative-lookup hints from memory (e.g. when App Lock engages).
    public func purgeInMemoryCache() {
        lock.lock()
        inMemoryStore.removeAll(keepingCapacity: false)
        knownMissingKeys.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    /// Save a password for a given device ID or key.
    @discardableResult
    public func savePassword(_ password: String, forKey key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        inMemoryStore[key] = password
        knownMissingKeys.remove(key)

        guard let data = password.data(using: .utf8) else { return false }
        return writeItem(data, service: serviceName, key: key)
    }

    /// Retrieve a saved password for a given device ID or key.
    public func loadPassword(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }

        if let cached = inMemoryStore[key] {
            return cached
        }
        if knownMissingKeys.contains(key) {
            return nil
        }

        if let data = readItem(service: serviceName, key: key),
           let password = String(data: data, encoding: .utf8) {
            inMemoryStore[key] = password
            return password
        }

        // Migrate a password saved by a TailScreens build, then drop the legacy copy.
        if let legacyServiceName,
           let data = readItem(service: legacyServiceName, key: key),
           let password = String(data: data, encoding: .utf8) {
            if writeItem(data, service: serviceName, key: key) {
                deleteItem(service: legacyServiceName, key: key)
                AppLogger.shared.info("Migrated legacy Keychain password for \(key)", category: "Auth")
            }
            inMemoryStore[key] = password
            return password
        }

        if readOverride == nil {
            knownMissingKeys.insert(key)
        }
        return nil
    }

    /// Delete a saved password.
    @discardableResult
    public func deletePassword(forKey key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        inMemoryStore.removeValue(forKey: key)
        knownMissingKeys.insert(key)

        if let legacyServiceName {
            deleteItem(service: legacyServiceName, key: key)
        }
        let status = deleteItem(service: serviceName, key: key)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // MARK: - Keychain primitives (callers hold `lock`)

    private func readItem(service: String, key: String) -> Data? {
        if let readOverride { return readOverride(service, key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = NonInteractiveKeychain.perform {
            SecItemCopyMatching(query as CFDictionary, &item)
        }
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    private func writeItem(_ data: Data, service: String, key: String) -> Bool {
        if let writeOverride { return writeOverride(data, service, key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecAttrSynchronizable as String] = false
        let status = NonInteractiveKeychain.perform {
            Self.upsert(
                update: { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) },
                add: { SecItemAdd(addQuery as CFDictionary, nil) })
        }
        if status != errSecSuccess {
            // Report the system failure without including credential data or identifiers.
            AppLogger.shared.warning("Keychain password write failed (OSStatus \(status))", category: "Auth")
        }
        return status == errSecSuccess
    }

    /// Never delete an existing credential to replace it. An add race is resolved
    /// by a second update, while access/lock failures stop without destructive work.
    static func upsert(update: () -> OSStatus, add: () -> OSStatus) -> OSStatus {
        let status = update()
        guard status == errSecItemNotFound else { return status }
        let added = add()
        return added == errSecDuplicateItem ? update() : added
    }

    @discardableResult
    private func deleteItem(service: String, key: String) -> OSStatus {
        if let deleteOverride { return deleteOverride(service, key) }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        return NonInteractiveKeychain.perform {
            SecItemDelete(query as CFDictionary)
        }
    }
}
