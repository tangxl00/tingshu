import XCTest
@testable import tingshu

/// 开屏动态 + 更新页内卡片守卫（双端同构）。
/// 1. 开屏最小展示 0.8s + 预热完成即提前进主页 + 3s 兜底，失败不阻塞；
/// 2. 更新检测结果在「我的」页内展开卡片，不再遮罩弹窗；
/// 3. 自动检测命中且未「暂不更新」时自动展开一次。
final class LaunchAndUpdateTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testSplashAndPreloaderOnIOS() throws {
        let splash = try Self.source("tingshu/UI/Launch/SplashView.swift")
        XCTAssertTrue(splash.contains("private static let totalTicks = 60"), "3s 兜底")
        XCTAssertTrue(splash.contains("private static let minTicks = 16"), "0.8s 最小展示")
        XCTAssertTrue(splash.contains("50_000_000"), "50ms/tick")
        XCTAssertTrue(splash.contains("@Binding var isReady: Bool"), "Binding 读取最新就绪态")
        XCTAssertTrue(splash.contains("if tick >= Self.minTicks, isReady"), "预热完成即提前结束")
        XCTAssertTrue(splash.contains("accessibilityIdentifier(\"splash_step\")"))
        XCTAssertTrue(splash.contains("await MainActor.run { onDone() }"))

        let preload = try Self.source("tingshu/Services/LaunchPreloader.swift")
        XCTAssertTrue(preload.contains("static func run(container: AppContainer) async"))
        XCTAssertTrue(preload.contains("SourceRegistry.TINGYOU, \"recommend\""))
        XCTAssertTrue(preload.contains("SourceRegistry.YTYSXS, \"yanqing\""))
        XCTAssertFalse(preload.contains("SourceRegistry.TINGYOU_XIMALAYA"))
        XCTAssertFalse(preload.contains("autoCheckOnLaunch"), "更新检测已由 ContentView 承担，不得重复")

        let content = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(content.contains("@State private var showSplash = true"))
        XCTAssertTrue(content.contains("@State private var preloadReady = false"))
        XCTAssertTrue(content.contains("}, isReady: $preloadReady)"))
        XCTAssertTrue(content.contains("await LaunchPreloader.run(container: container)"))
        XCTAssertTrue(content.contains("preloadReady = true"), "预热完成回写就绪信号")
        XCTAssertTrue(content.contains("XCTestConfigurationFilePath"),
                      "预热须跳过测试宿主，避免 CI 被请求拖慢")
    }

    func testInlineUpdateCardOnIOS() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("if showUpdateDialog, let info = updateInfo {"),
                      "更新卡片须在「版本」Section 内展开")
        XCTAssertTrue(mine.contains("updateDialog(info)"))
        XCTAssertTrue(mine.contains("@State private var didAutoPresentUpdate = false"))
        XCTAssertTrue(mine.contains("dismissedVersion != updateAvailableVersion, updateInfo == nil"))
        XCTAssertTrue(mine.contains("Task { await checkUpdate() }"))
        XCTAssertTrue(mine.contains(".background(Color(uiColor: .secondarySystemBackground))"),
                      "卡片不得再是黑色遮罩弹窗")
        XCTAssertFalse(mine.contains("Color.black.opacity(0.38)"), "遮罩须移除")
    }

    func testSplashAndInlineUpdateOnAndroid() throws {
        let splash = try Self.source("../../android_app/lib/ios_style/splash_screen.dart")
        XCTAssertTrue(splash.contains("class LaunchSplash extends StatefulWidget"))
        XCTAssertTrue(splash.contains("static const _totalTicks = 60"))
        XCTAssertTrue(splash.contains("static const _minTicks = 16"), "0.8s 最小展示")
        XCTAssertTrue(splash.contains("Duration(milliseconds: 50)"))
        XCTAssertTrue(splash.contains("_preloadDone"), "预热完成就绪信号")
        XCTAssertTrue(splash.contains("_tick >= _minTicks && _preloadDone"), "预热完成即提前结束")
        XCTAssertTrue(splash.contains("_warm(router, SourceRegistry.ytysxs, 'yanqing')"))
        XCTAssertTrue(splash.contains("if (_done) return widget.child;"))

        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("const LaunchSplash(child: HomeShell())"),
                      "移动端仍须 LaunchSplash + HomeShell")
        XCTAssertTrue(app.contains("Platform.isWindows ? const DesktopShell() : const HomeShell()"),
                      "Windows 必须走 DesktopShell 分支")

        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("bool _didAutoPresentUpdate = false"))
        XCTAssertTrue(mine.contains("_dismissedVersion != v &&"))
        XCTAssertTrue(mine.contains("await _checkUpdate(context);"),
                      "自动检测命中后须展开页内面板，而非只写红点")
    }
}
