import Foundation
import UIKit

/// v2.0.10：主屏/锁屏快捷入口——用系统动态 Quick Action（长按 App 图标），
/// 不引入 WidgetKit 扩展（避免 unsigned IPA 自签链路新增 target 的签名风险）。
/// 快捷项：继续收听（最近书名）、搜索。点击通过 URL scheme 路由到 App。
enum HomeShortcuts {
    static let scheme = "tingshu://"
    static let actionResume = "\(scheme)resume"
    static let actionSearch = "\(scheme)search"

    /// 依据最近收听标题刷新动态快捷项（最多 3 条，系统上限由 iOS 管理）。
    static func refresh(lastAlbumTitle: String?) {
        var items: [UIApplicationShortcutItem] = [
            UIApplicationShortcutItem(
                type: actionResume,
                localizedTitle: "继续收听",
                localizedSubtitle: lastAlbumTitle,
                icon: UIApplicationShortcutIcon(type: .play),
                userInfo: nil),
            UIApplicationShortcutItem(
                type: actionSearch,
                localizedTitle: "搜索",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(type: .search),
                userInfo: nil),
        ]
        UIApplication.shared.shortcutItems = items
    }

    /// 判断 URL 是否为本 App 快捷入口动作。
    static func action(for url: URL) -> String? {
        guard url.scheme == "tingshu" else { return nil }
        return url.host
    }

    /// v2.2.6：从 `tingshu://settoken?jwt=<JWT>` 深链提取网关 token。
    /// 只接受 scheme=tingshu 且 host=settoken，jwt 非空。
    static func gatewayToken(from url: URL) -> String? {
        guard url.scheme == "tingshu", url.host == "settoken" else { return nil }
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let jwt = items.first(where: { $0.name == "jwt" })?.value,
              !jwt.isEmpty else { return nil }
        return jwt
    }
}
