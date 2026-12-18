import Foundation

/// v2.4.4：匿名设备标识。仅用于检查更新代理按设备去重统计 DAU/新增/累计，
/// 不含任何个人信息、不绑定账号、不用于登录。卸载重装会重新生成（视为新设备）。
enum DeviceIdStore {
    private static let key = "tingshu.anonymous.device.id"

    /// 首次调用生成 UUID 并持久化到 UserDefaults，后续直接读回。
    /// - Note: 云函数侧只接收其 SHA-256 摘要，原始 UUID 不出本机。
    static var current: String {
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }
}
