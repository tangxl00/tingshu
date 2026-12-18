import SwiftUI
import UIKit

/// v2.4.3：把下载好的 IPA 从沙盒交给系统分享面板。
/// 用户选「存储到「文件」」即可保存到文件 App，再用 AltStore / Sideloadly 等自签安装；
/// 也可直接分享到支持 .ipa 的自签工具。iOS 17 的分享面板原生识别通用文件 URL。
struct IPAShareSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        // iPad 上分享面板必须以 popover 锚定，否则 present 会崩溃。
        if let popover = vc.popoverPresentationController {
            popover.sourceView = context.coordinator.hostView
            popover.sourceRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return vc
    }

    final class Coordinator {
        let hostView: UIView
        init(hostView: UIView) { self.hostView = hostView }
    }

    func makeCoordinator() -> Coordinator {
        // 用当前 keyWindow 的 rootView 作锚，避免 iPad 崩溃的同时不依赖具体 cell。
        let view = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?.rootViewController?.view
            ?? UIView()
        return Coordinator(hostView: view)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
