import Foundation
import Security

/// UUID 与开关分开保存。关闭时读取开关即可，不读取或生成统计标识。
protocol StatisticsKeychainStorage {
    func read(_ account: String) throws -> String?
    func write(_ value: String, for account: String) throws
}

private struct StatisticsKeychain: StatisticsKeychainStorage {
    enum StorageError: Error { case unavailable }

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.tingyou.app.ios") + ".statistics",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    func read(_ account: String) throws -> String? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw StorageError.unavailable }
        return value
    }

    func write(_ value: String, for account: String) throws {
        var attributes = query(account)
        let changes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        // 原位更新，禁止先删后写，以免暂时不可用时丢失旧标识或关闭偏好。
        var status = SecItemUpdate(attributes as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            attributes.merge(changes) { _, new in new }
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StorageError.unavailable }
    }
}

/// 一个应用专用的随机 UUID。用户允许时通过 HTTPS 发给自有服务，服务端按摘要去重。
/// 同一签名访问组重装后可能沿用钥匙串。系统清除项目或签名变化时不保证恢复。
final class DeviceIdStore {
    static let shared = DeviceIdStore(defaults: .standard, keychain: StatisticsKeychain())
    private static let legacyKey = "tingshu.anonymous.device.id"
    private static let enabledKey = "tingshu.statistics.enabled"
    private static let pendingOptOutKey = "tingshu.statistics.pendingOptOut"
    private let defaults: UserDefaults
    private let keychain: StatisticsKeychainStorage
    private let lock = NSLock()
    private var cachedEnabled: Bool?
    private var cachedID: String?

    init(defaults: UserDefaults, keychain: StatisticsKeychainStorage) {
        self.defaults = defaults
        self.keychain = keychain
    }

    var isEnabled: Bool { lock.withLock { enabledLocked() } }

    private func enabledLocked() -> Bool {
        if let cachedEnabled { return cachedEnabled }
        if defaults.object(forKey: Self.enabledKey) as? Bool == false {
            // 上次保存关闭偏好时钥匙串不可用，下一次启动重试。当前安装始终以关闭为准。
            if defaults.bool(forKey: Self.pendingOptOutKey) {
                do {
                    try keychain.write("off", for: "participation")
                    defaults.removeObject(forKey: Self.pendingOptOutKey)
                } catch { return false }
            }
            cachedEnabled = false
            return false
        }
        do {
            switch try keychain.read("participation") {
            case "off":
                defaults.set(false, forKey: Self.enabledKey)
                cachedEnabled = false
                return false
            case nil, "on":
                cachedEnabled = true
                return true
            default:
                return false
            }
        } catch {
            // 读不到偏好时暂停统计，不把它当成首次安装。
            return false
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        try lock.withLock {
            if !enabled {
                cachedID = nil
                cachedEnabled = false
                defaults.set(false, forKey: Self.enabledKey)
                defaults.set(true, forKey: Self.pendingOptOutKey)
            }
            try keychain.write(enabled ? "on" : "off", for: "participation")
            defaults.removeObject(forKey: Self.pendingOptOutKey)
            defaults.set(enabled, forKey: Self.enabledKey)
            cachedEnabled = enabled
        }
    }

    var current: String? {
        lock.withLock {
            guard enabledLocked() else { return nil }
            if let cachedID { return cachedID }
            do {
                let value: String
                if let saved = try keychain.read("identifier") {
                    guard UUID(uuidString: saved) != nil else { return nil }
                    value = saved
                } else {
                    // 保留旧安装的原始大小写，避免改变服务端统计摘要。
                    let old = defaults.string(forKey: Self.legacyKey)
                    if let old, UUID(uuidString: old) != nil {
                        value = old
                    } else {
                        value = UUID().uuidString
                    }
                    try keychain.write(value, for: "identifier")
                }
                defaults.removeObject(forKey: Self.legacyKey)
                cachedID = value
                return value
            } catch {
                // 临时读取失败、未签名或写入失败均跳过本次上报，不能每次生成新身份。
                return nil
            }
        }
    }

    func resetIdentifier() throws {
        try lock.withLock {
            let fresh = UUID().uuidString
            try keychain.write(fresh, for: "identifier")
            defaults.removeObject(forKey: Self.legacyKey)
            cachedID = nil
        }
    }
}
