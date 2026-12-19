import XCTest
@testable import tingshu

/// v2.4.7：匿名使用统计守卫（音源分布 / 播放失败 / 网络失败 / 版本分布 / 设备数）。
/// 无登录、无个人信息：只存聚合计数与 SHA-256 设备摘要，不存搜索词/时长/章节内容。
final class Build246FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    // MARK: - 1. iOS 埋点

    func testIOSUsageTrackingHooks() throws {
        let tracker = try Self.source("tingshu/Services/UsageTracker.swift")
        XCTAssertTrue(tracker.contains("final class UsageTracker"), "iOS 须有 UsageTracker")
        XCTAssertTrue(tracker.contains("X-Device-Id"), "须带匿名设备头")
        XCTAssertTrue(tracker.contains("/usage"), "须上报 /usage")
        XCTAssertTrue(tracker.contains("recordSourcePlay"), "音源分布入口")
        XCTAssertTrue(tracker.contains("recordPlayFailure"), "播放失败入口")
        XCTAssertTrue(tracker.contains("recordNetworkFailure"), "网络失败入口")
        XCTAssertFalse(tracker.contains("searchTerm"), "不得上报搜索词")

        let pm = try Self.source("tingshu/Playback/PlaybackManager.swift")
        XCTAssertTrue(pm.contains("UsageTracker.shared.recordSourcePlay"), "起播须记音源")

        let upd = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(upd.contains("UsageTracker.shared.recordNetworkFailure"), "网络失败须计数")

        let cv = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(cv.contains("UsageTracker.shared.start()"), "冷启动须启统计")
        XCTAssertTrue(cv.contains("flushOnBackground"), "退后台须上报")

        let player = try Self.source("tingshu/UI/Player/PlayerScreen.swift")
        XCTAssertTrue(player.contains("recordPlayFailure"), "播放失败 UI 须计数")
    }

    // MARK: - 2. Android 埋点（双端同构）

    func testAndroidUsageTrackingHooks() throws {
        let tracker = try Self.source("../../android_app/lib/services/usage_tracker.dart")
        XCTAssertTrue(tracker.contains("class UsageTracker"), "Android 须有 UsageTracker")
        XCTAssertTrue(tracker.contains("X-Device-Id"), "须带匿名设备头")
        XCTAssertTrue(tracker.contains("/usage"), "须上报 /usage")
        XCTAssertTrue(tracker.contains("recordSourcePlay"), "音源分布入口")
        XCTAssertTrue(tracker.contains("recordPlayFailure"), "播放失败入口")
        XCTAssertTrue(tracker.contains("recordNetworkFailure"), "网络失败入口")

        let pm = try Self.source("../../android_app/lib/ios_style/playback_manager.dart")
        XCTAssertTrue(pm.contains("UsageTracker.instance.recordSourcePlay"), "起播须记音源")
        XCTAssertTrue(pm.contains("UsageTracker.instance.recordPlayFailure"), "播放失败须计数")

        let upd = try Self.source("../../android_app/lib/services/app_update.dart")
        XCTAssertTrue(upd.contains("UsageTracker.instance.recordNetworkFailure"), "网络失败须计数")

        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("UsageTracker.instance.start()"), "冷启动须启统计")
        XCTAssertTrue(app.contains("flushOnBackground"), "退后台须上报")
    }

    // MARK: - 3. 云函数聚合

    func testCloudUsageAggregation() throws {
        let js = try Self.source("../../tingyou-update-proxy/index.js")
        XCTAssertTrue(js.contains("'/usage'"), "须有 /usage 路由")
        XCTAssertTrue(js.contains("function recordUsage"), "须有 usage 计数函数")
        XCTAssertTrue(js.contains("function currentUsage"), "须有 usage 读函数")
        XCTAssertTrue(js.contains("usage: await currentUsage()"), "/stats 须返回 usage")
        XCTAssertTrue(js.contains("TingYou\\/([0-9.]+)"), "版本分布从 UA 提取")
        XCTAssertTrue(js.contains("hashDevice(rawDeviceId)"), "设备只存摘要")
        XCTAssertFalse(js.contains("searchTerm"), "不得上报搜索词")
    }

    // MARK: - 4. 版本

    func testVersionIs246() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.7"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 116"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.7</string>"))
        XCTAssertTrue(plist.contains("<string>116</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.7+65"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.7'"))
    }
}
