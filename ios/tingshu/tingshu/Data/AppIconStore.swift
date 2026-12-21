import Foundation
import UIKit

/// v2.5.8：App 图标切换（现有 / M 深底 / M 浅底）
/// - 0 = 现有（nil alternate）
/// - 1 = M 深底浅字（AlternateDark）
/// - 2 = M 浅底深字（AlternateLight）
@MainActor
@Observable
final class AppIconStore {
    static let ICON_CURRENT = 0
    static let ICON_DARK = 1
    static let ICON_LIGHT = 2

    static let storageKey = "app_icon_mode"

    private let defaults: UserDefaults

    var iconMode: Int {
        didSet {
            guard oldValue != iconMode else { return }
            defaults.set(iconMode, forKey: Self.storageKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        iconMode = defaults.object(forKey: Self.storageKey) == nil
            ? Self.ICON_CURRENT
            : min(max(defaults.integer(forKey: Self.storageKey), Self.ICON_CURRENT), Self.ICON_LIGHT)
    }

    /// 备选图标名（nil = 现有图标）
    static func alternateName(for mode: Int) -> String? {
        switch mode {
        case ICON_DARK: return "Dark"
        case ICON_LIGHT: return "Light"
        default: return nil
        }
    }

    /// 切换图标；系统弹确认框。成功即更新内存态+持久化；失败经 onFailure 回调回滚。
    func select(_ mode: Int, onFailure: ((Error) -> Void)? = nil) {
        let clamped = min(max(mode, Self.ICON_CURRENT), Self.ICON_LIGHT)
        let target = Self.alternateName(for: clamped)
        if UIApplication.shared.alternateIconName == target {
            iconMode = clamped
            return
        }
        UIApplication.shared.setAlternateIconName(target) { error in
            Task { @MainActor in
                if let error {
                    onFailure?(error)
                } else {
                    self.iconMode = clamped
                }
            }
        }
    }

    /// 启动后按系统实际图标校正内存态（系统已持久化，无需重设图标）
    func restore() {
        let name = UIApplication.shared.alternateIconName
        let systemMode = name == "Dark" ? Self.ICON_DARK
            : name == "Light" ? Self.ICON_LIGHT : Self.ICON_CURRENT
        if systemMode != iconMode {
            iconMode = systemMode
        }
    }
}
