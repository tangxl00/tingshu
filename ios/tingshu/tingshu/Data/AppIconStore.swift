import Foundation
import UIKit

/// v2.5.9：App 图标 10 款（经典 + 9 款备选）
/// 系统实际图标名由 alternateKey 决定；nil 表示使用主图标 AppIcon。
struct AppIconOption: Identifiable, Equatable {
    let id: Int
    let title: String
    let alternateKey: String?
    let thumbName: String
}

@MainActor
@Observable
final class AppIconStore {
    static let options: [AppIconOption] = [
        AppIconOption(id: 0, title: "经典", alternateKey: nil, thumbName: "IconThumbClassic"),
        AppIconOption(id: 1, title: "现代", alternateKey: "AlternateModern", thumbName: "IconThumbModern"),
        AppIconOption(id: 2, title: "橘色 黑", alternateKey: "AlternateOrangeDark", thumbName: "IconThumbOrangeDark"),
        AppIconOption(id: 3, title: "粉色", alternateKey: "AlternatePink", thumbName: "IconThumbPink"),
        AppIconOption(id: 4, title: "青色", alternateKey: "AlternateCyan", thumbName: "IconThumbCyan"),
        AppIconOption(id: 5, title: "紫色 黑", alternateKey: "AlternatePurpleDark", thumbName: "IconThumbPurpleDark"),
        AppIconOption(id: 6, title: "青色 黑", alternateKey: "AlternateCyanDark", thumbName: "IconThumbCyanDark"),
        AppIconOption(id: 7, title: "多彩", alternateKey: "AlternateColorful", thumbName: "IconThumbColorful"),
        AppIconOption(id: 8, title: "多彩 黑", alternateKey: "AlternateColorfulDark", thumbName: "IconThumbColorfulDark"),
        AppIconOption(id: 9, title: "现代 2", alternateKey: "AlternateModern2", thumbName: "IconThumbModern2"),
    ]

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
        let saved = defaults.object(forKey: Self.storageKey) == nil
            ? 0
            : defaults.integer(forKey: Self.storageKey)
        iconMode = Self.clamp(saved)
    }

    static func clamp(_ mode: Int) -> Int {
        min(max(mode, 0), options.count - 1)
    }

    /// 备选图标名（nil = 主图标）
    static func alternateName(for mode: Int) -> String? {
        options[clamp(mode)].alternateKey
    }

    /// 切换图标；系统弹确认框。成功即更新内存态+持久化；失败经 onFailure 回调回滚。
    func select(_ mode: Int, onFailure: ((Error) -> Void)? = nil) {
        let clamped = Self.clamp(mode)
        let target = Self.alternateName(for: clamped)
        // v2.6.1：不做 early return。系统 alternateIconName 可能返回 asset 名
        // 且状态与桌面图标不同步；每次点击都强制调用系统 API 触发图标刷新。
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

    /// 启动后尝试用系统实际图标校正内存态。
    /// v2.6.2：冷启动时 UIApplication.shared.alternateIconName 读取时机不可靠
    /// （可能返回 nil 或旧值）；匹配不到时一律保留 UserDefaults 持久化值，
    /// 绝不回退经典——图标由系统显示、勾选由 select() 同步写入的持久化值决定。
    /// 兼容 v2.5.9/v2.6.0 存量短名图标（如 Colorful）与新版 asset 名（AlternateColorful）。
    func restore() {
        guard let name = UIApplication.shared.alternateIconName else { return }
        let systemMode = Self.options.firstIndex { option in
            guard let key = option.alternateKey else { return false }
            let legacy = String(key.dropFirst("Alternate".count))
            return key == name || legacy == name
        }
        if let systemMode, systemMode != iconMode {
            iconMode = systemMode
        }
    }
}
