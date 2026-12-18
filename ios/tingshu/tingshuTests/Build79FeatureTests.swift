import XCTest
@testable import tingshu

/// v2.1.1 守卫：打开软件自动检测更新（双端对称）。
/// - 节流纯函数边界（6h 窗口、从未检测、窗口内跳过）
/// - 启动入口挂载（iOS ContentView.task / Android bootstrap）
/// - 静默降级：失败不动标记、不弹窗
/// - 双端 key/节流常量同源
final class Build79FeatureTests: XCTestCase {

    // MARK: - 节流纯函数

    func testShouldRunAutoCheckWhenNeverChecked() {
        XCTAssertTrue(
            AppUpdate.shouldRunAutoCheck(now: 1_000_000, lastCheckAt: 0,
                                         interval: AppUpdate.autoCheckInterval),
            "从未检测过（lastCheckAt<=0）必须立即检测"
        )
    }

    func testShouldRunAutoCheckAfterInterval() {
        let now: TimeInterval = 1_000_000
        XCTAssertTrue(
            AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: now - 6 * 3600,
                                         interval: 6 * 3600),
            "满 6h 窗口必须重新检测"
        )
        XCTAssertTrue(
            AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: now - 7 * 3600,
                                         interval: 6 * 3600),
            "超过 6h 窗口必须重新检测"
        )
    }

    func testShouldSkipAutoCheckWithinInterval() {
        let now: TimeInterval = 1_000_000
        XCTAssertFalse(
            AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: now - 60,
                                         interval: 6 * 3600),
            "窗口内（1 分钟前刚检测）必须跳过"
        )
        XCTAssertFalse(
            AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: now - (6 * 3600 - 1),
                                         interval: 6 * 3600),
            "差 1 秒满窗口也应跳过"
        )
    }

    func testAutoCheckIntervalIsSixHours() {
        XCTAssertEqual(AppUpdate.autoCheckInterval, 6 * 3600)
    }

    // MARK: - 源码级守卫（双端对称）

    /// iOS 启动入口必须在 ContentView.task 内调用 autoCheckOnLaunch，
    /// 且复用「只跑一次 + 测试宿主跳过」守卫，避免 XCTest 发真网络请求。
    func testIOSLaunchHook() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(src.contains("await AppUpdate.autoCheckOnLaunch()"),
                      "ContentView 启动 task 必须调用自动检测")
        let guardIdx = src.range(of: "XCTestConfigurationFilePath")?.lowerBound
        let callIdx = src.range(of: "autoCheckOnLaunch")?.lowerBound
        XCTAssertNotNil(guardIdx, "必须保留测试宿主跳过守卫")
        XCTAssertNotNil(callIdx)
        XCTAssertTrue(guardIdx! < callIdx!,
                      "自动检测必须位于测试宿主守卫之后，XCTest 不发真网络请求")
    }

    /// Android 启动入口必须在 bootstrap 内以 unawaited 调用（不阻塞冷启动）。
    func testAndroidLaunchHook() throws {
        let src = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(src.contains("AutoUpdateChecker.instance.autoCheckOnLaunch()"),
                      "bootstrap 必须调用自动检测")
        XCTAssertTrue(src.contains("unawaited(AutoUpdateChecker"),
                      "自动检测必须 unawaited，避免阻塞冷启动")
    }

    /// 静默降级守卫（v2.1.5 语义）：失败返回 nil、不写时间戳、不动标记、不直接弹窗。
    /// 时间戳只在请求成功后写，避免一次网络失败静默 6 小时。
    func testAutoCheckSilentFallback() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("guard let info = try? await check() else { return nil }"),
                      "网络失败必须静默返回 nil，交由调用方决定是否弹窗")
        XCTAssertTrue(src.contains("defaults.set(now, forKey: lastAutoCheckKey)"),
                      "请求成功后须写时间戳，供 6 小时节流")
        let guardIdx = src.range(of: "guard let info = try? await check()")?.lowerBound
        let stampIdx = src.range(of: "defaults.set(now, forKey: lastAutoCheckKey)")?.lowerBound
        XCTAssertNotNil(guardIdx)
        XCTAssertNotNil(stampIdx)
        if let g = guardIdx, let s = stampIdx {
            XCTAssertLessThan(g, s, "时间戳写入必须在请求成功之后")
        }
        XCTAssertTrue(src.contains("defaults.removeObject(forKey: availableVersionKey)"),
                      "无新版本须清除标记，升级后徽标自动消失")
        XCTAssertFalse(src.contains("showUpdateDialog"),
                       "自动检测不得直接弹更新对话框（仅手动检查才弹）")
    }

    /// 双端 key / 节流常量同源，避免一端写标记另一端读不到。
    func testCrossPlatformKeysMatch() throws {
        let iosSrc = try Self.source("tingshu/Services/AppUpdate.swift")
        let andSrc = try Self.source("../../android_app/lib/services/auto_update_checker.dart")

        XCTAssertTrue(iosSrc.contains("\"updateAvailableVersion\""),
                      "iOS 须用 updateAvailableVersion 标记 key")
        XCTAssertTrue(andSrc.contains("'updateAvailableVersion'"),
                      "Android 须用同样的 updateAvailableVersion 标记 key")
        XCTAssertTrue(iosSrc.contains("\"lastAutoUpdateCheckAt\""),
                      "iOS 须用 lastAutoUpdateCheckAt 时间戳 key")
        XCTAssertTrue(andSrc.contains("'lastAutoUpdateCheckAt'"),
                      "Android 须用同样的 lastAutoUpdateCheckAt 时间戳 key")
        XCTAssertTrue(andSrc.contains("6 * 60 * 60 * 1000"),
                      "Android 节流窗口须为 6 小时（毫秒）")
    }

    /// Android 徽标必须监听广播，确保异步自动检测完成后即时刷新。
    func testAndroidBadgeListensToBroadcast() throws {
        let src = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(src.contains("addListener(_onAutoUpdateChanged)"),
                      "MineScreen 须监听自动检测结果")
        XCTAssertTrue(src.contains("removeListener(_onAutoUpdateChanged)"),
                      "dispose 须移除监听，避免泄漏")
        XCTAssertTrue(src.contains("AutoUpdateChecker.instance.availableVersion.value"),
                      "徽标状态须来自 AutoUpdateChecker 广播")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.6</string>"))
        XCTAssertTrue(plist.contains("<string>115</string>"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // TingYou (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
