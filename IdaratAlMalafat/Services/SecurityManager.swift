import CryptoKit
import Foundation
import LocalAuthentication
import Security

@MainActor
final class SecurityManager: ObservableObject {
    static let shared = SecurityManager()

    @Published var isAppLockEnabled: Bool = false
    @Published var isBiometricsEnabled: Bool = true
    @Published var isAppUnlocked: Bool = true
    @Published private(set) var lockedFolderPaths: Set<String> = []
    @Published private(set) var sessionUnlockedFolders: Set<String> = []

    private let keychainService = "com.personal.idaratalmalafat.security"
    private let passcodeAccount = "app_passcode_sha256"
    private let appLockKey = "security_app_lock_enabled"
    private let bioKey = "security_biometrics_enabled"
    private let lockedFoldersKey = "security_locked_folder_relpaths"

    init() {
        let defaults = UserDefaults.standard
        let hasPin = readKeychainHash() != nil
        self.isAppLockEnabled = hasPin && defaults.bool(forKey: appLockKey)
        self.isBiometricsEnabled = defaults.object(forKey: bioKey) as? Bool ?? true
        if let saved = defaults.stringArray(forKey: lockedFoldersKey) {
            self.lockedFolderPaths = Set(saved)
        }
        // Always lock protected folders by default
        if !self.lockedFolderPaths.contains("خزنة خاصة") && hasPin {
            self.lockedFolderPaths.insert("خزنة خاصة")
        }
        self.isAppUnlocked = !self.isAppLockEnabled
    }

    var hasConfiguredPasscode: Bool {
        readKeychainHash() != nil
    }

    func setPasscode(_ rawPin: String, enableAppLock: Bool) {
        let hash = sha256Hex(rawPin)
        saveKeychainHash(hash)
        isAppLockEnabled = enableAppLock
        UserDefaults.standard.set(enableAppLock, forKey: appLockKey)
        isAppUnlocked = true
    }

    func disablePasscode() {
        deleteKeychainHash()
        isAppLockEnabled = false
        isAppUnlocked = true
        lockedFolderPaths.removeAll()
        sessionUnlockedFolders.removeAll()
        UserDefaults.standard.set(false, forKey: appLockKey)
        UserDefaults.standard.removeObject(forKey: lockedFoldersKey)
    }

    func setAppLockEnabled(_ enabled: Bool) {
        guard hasConfiguredPasscode else { return }
        isAppLockEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: appLockKey)
        if !enabled {
            isAppUnlocked = true
        }
    }

    func setBiometricsEnabled(_ enabled: Bool) {
        isBiometricsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: bioKey)
    }

    func lockAppIfNeeded() {
        if isAppLockEnabled && hasConfiguredPasscode {
            isAppUnlocked = false
        }
        sessionUnlockedFolders.removeAll()
    }

    func verifyPasscode(_ candidate: String) -> Bool {
        guard let stored = readKeychainHash() else { return true }
        return sha256Hex(candidate) == stored
    }

    func unlockApp(withPin pin: String) -> Bool {
        if verifyPasscode(pin) {
            isAppUnlocked = true
            return true
        }
        return false
    }

    func authenticateWithBiometrics(reason: String = "يرجى التحقق من هويتك لفتح القفل") async -> Bool {
        guard isBiometricsEnabled else { return false }
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            return false
        }
        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            )
            return success
        } catch {
            return false
        }
    }

    // MARK: - Folder Locking

    func relativeKey(for url: URL, rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        if targetPath.hasPrefix(rootPath) {
            var sub = String(targetPath.dropFirst(rootPath.count))
            while sub.hasPrefix("/") { sub.removeFirst() }
            return sub
        }
        return url.lastPathComponent
    }

    func isFolderLocked(_ url: URL, rootURL: URL) -> Bool {
        let key = relativeKey(for: url, rootURL: rootURL)
        return lockedFolderPaths.contains(key)
    }

    func requiresFolderUnlock(_ url: URL, rootURL: URL) -> Bool {
        let key = relativeKey(for: url, rootURL: rootURL)
        return lockedFolderPaths.contains(key) && !sessionUnlockedFolders.contains(key)
    }

    func markFolderUnlockedForSession(_ url: URL, rootURL: URL) {
        let key = relativeKey(for: url, rootURL: rootURL)
        sessionUnlockedFolders.insert(key)
    }

    func toggleFolderLock(_ url: URL, rootURL: URL) {
        let key = relativeKey(for: url, rootURL: rootURL)
        if lockedFolderPaths.contains(key) {
            lockedFolderPaths.remove(key)
            sessionUnlockedFolders.remove(key)
        } else {
            lockedFolderPaths.insert(key)
            sessionUnlockedFolders.insert(key)
        }
        UserDefaults.standard.set(Array(lockedFolderPaths), forKey: lockedFoldersKey)
    }

    // MARK: - Crypto & Keychain

    private func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func saveKeychainHash(_ hash: String) {
        let data = Data(hash.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: passcodeAccount
        ]
        SecItemDelete(query as CFDictionary)

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(insert as CFDictionary, nil)
    }

    private func readKeychainHash() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: passcodeAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychainHash() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: passcodeAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
