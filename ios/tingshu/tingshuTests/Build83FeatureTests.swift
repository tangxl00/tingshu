import XCTest
@testable import tingshu

/// v2.1.5 守卫：三项用户反馈修复（双端对称）。
/// 1. 蜻蜓FM 分类拉取失败——三级数据源回退 + WAF 验证页识别；
/// 2. 启动自动检测更新未实装——返回结果主动弹窗，失败不写 6h 时间戳；
/// 3. 「我的」Tab 红点提示——由更新标记驱动。
/// 版本号 2.1.5 / build 83 / Android build 32。
final class Build83FeatureTests: XCTestCase {

    // MARK: - 需求 1：蜻蜓FM 分类多源回退

    func testIOSQingtingCategoryHasThreeSourceFallback() throws {
        let src = try Self.source("tingshu/Services/QingtingAdapter.swift")
        XCTAssertTrue(src.contains("webapi.qtfm.cn/api/mobile/categories/new/"),
                      "主源必须为 qtfm.cn JSON")
        XCTAssertTrue(src.contains("webapi.qingting.fm/api/mobile/categories/new/"),
                      "备源必须为 qingting.fm JSON")
        XCTAssertTrue(src.contains("search.qtfm.cn/v3/search"),
                      "末级兜底必须为搜索接口")
        XCTAssertTrue(src.contains("static let categoryFallbackKeywords"),
                      "须有分类 ID → 搜索关键词映射")
        XCTAssertTrue(src.contains("isVerificationPage"),
                      "须识别 WAF 验证页，避免误判为业务失败")
        XCTAssertTrue(src.contains("QingtingCategoryUnavailableError"),
                      "全部失败须抛中文可读错误，不透出 -1011")
    }

    func testAndroidQingtingCategoryHasThreeSourceFallback() throws {
        let src = try Self.source("../../android_app/lib/ios_style/qingting_api.dart")
        XCTAssertTrue(src.contains("https://webapi.qtfm.cn/api/mobile/categories/new/"),
                      "主源必须为 qtfm.cn JSON")
        XCTAssertTrue(src.contains("https://webapi.qingting.fm/api/mobile/categories/new/"),
                      "备源必须为 qingting.fm JSON")
        XCTAssertTrue(src.contains("categoryFallbackKeywords"),
                      "须有分类 ID → 搜索关键词映射")
        XCTAssertTrue(src.contains("isVerificationPage"),
                      "须识别 WAF 验证页")
        XCTAssertTrue(src.contains("await search(keyword)"),
                      "末级兜底须走搜索接口")
    }

    func testQingtingFallbackKeywordsMatchBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/QingtingAdapter.swift")
        let android = try Self.source("../../android_app/lib/ios_style/qingting_api.dart")
        for id in ["521", "1599", "3613", "529", "537", "531", "3251", "3496"] {
            XCTAssertTrue(ios.contains("\"\(id)\":"), "iOS 分类映射缺 \(id)")
            XCTAssertTrue(android.contains("'\(id)':"), "Android 分类映射缺 \(id)")
        }
    }

    /// WAF 验证页识别纯函数：必须覆盖两种站点特征 + 否定样本。
    func testVerificationPageDetection() {
        XCTAssertTrue(QingtingAdapter.isVerificationPage("Access Verification HuaweiCloudWAF"))
        XCTAssertTrue(QingtingAdapter.isVerificationPage("<html><title>captcha</title></html>"))
        XCTAssertFalse(QingtingAdapter.isVerificationPage("{\"recommend\":[]}"))
    }

    // MARK: - 需求 2：启动自动检测主动提示

    func testIOSAutoCheckReturnsInfoForPrompt() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("async -> UpdateInfo?"),
                      "自动检测须返回更新结果供启动弹窗")
        XCTAssertTrue(src.contains("guard let info = try? await check() else { return nil }"),
                      "失败须直接返回，不写时间戳")
        // 时间戳必须在 check() 成功之后，避免一次失败静默 6h。
        let guardIdx = src.range(of: "guard let info = try? await check()")?.lowerBound
        let stampIdx = src.range(of: "defaults.set(now, forKey: lastAutoCheckKey)")?.lowerBound
        XCTAssertNotNil(guardIdx)
        XCTAssertNotNil(stampIdx)
        if let g = guardIdx, let s = stampIdx {
            XCTAssertLessThan(g, s, "时间戳写入必须在请求成功之后")
        }
    }

    func testIOSContentViewShowsLaunchUpdatePrompt() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        // v2.2.5：启动/回前台不再主动弹窗，仅触发检测写「我的」红点标记。
        XCTAssertTrue(src.contains("AppUpdate.autoCheckOnLaunch()"),
                      "冷启动仍须触发自动检测（写红点标记）")
        XCTAssertFalse(src.contains("launchUpdateInfo"),
                       "不得持有启动弹窗状态——启动不主动弹窗")
        XCTAssertFalse(src.contains("launchUpdateDialog"),
                       "不得渲染启动弹窗——由用户主动进「我的」检查更新")
        XCTAssertTrue(src.contains("hasUpdateBadge"),
                      "须保留「我的」Tab 红点引导")
    }

    func testAndroidAutoCheckReturnsResultForPrompt() throws {
        let checker = try Self.source("../../android_app/lib/services/auto_update_checker.dart")
        XCTAssertTrue(checker.contains("Future<UpdateResult?> autoCheckOnLaunch()"),
                      "自动检测须返回更新结果")
        XCTAssertTrue(checker.contains("final ValueNotifier<UpdateResult?> launchUpdateResult"),
                      "须有广播字段供启动弹窗")
        let checkIdx = checker.range(of: "final result = await AppUpdate.check()")?.lowerBound
        let stampIdx = checker.range(of: "await prefs.setInt(lastCheckKey, now)")?.lowerBound
        if let c = checkIdx, let s = stampIdx {
            XCTAssertLessThan(c, s, "时间戳写入必须在请求成功之后")
        }
        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        // v2.2.5：Android 启动/回前台不再写弹窗广播、不再主动弹窗。
        XCTAssertFalse(app.contains("launchUpdateResult"),
                       "不得写启动弹窗广播——启动不主动弹窗")
        XCTAssertFalse(app.contains("showDialog<void>"),
                       "启动不得主动 showDialog——由用户进「我的」检查更新")
        XCTAssertTrue(app.contains("autoCheckOnLaunch()"),
                      "冷启动仍须触发检测（写红点标记）")
    }

    // MARK: - 需求 3：「我的」Tab 红点

    func testIOSMineTabHasUpdateBadge() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(src.contains("hasUpdateBadge"),
                      "须有更新红点判定")
        XCTAssertTrue(src.contains("@AppStorage(\"updateAvailableVersion\")"),
                      "红点须与 MineScreen 同源更新标记")
        // v2.3.0：红点改用 iOS 17 原生 .badge 挂在「我的」tab 内容视图上。
        // 旧实现在 tabItem 的 Image 上 .overlay + .offset 画 Circle，被系统裁剪不可见。
        XCTAssertTrue(src.contains(".badge(hasUpdateBadge ? 1 : 0)"),
                      "红点须用原生 .badge，勿回退到 tabItem 内 overlay Circle")
        XCTAssertFalse(src.contains(".offset(x: 5, y: -4)"),
                       "不得再用 .offset 画红点（会被 UITabBar 裁剪）")
        let mineIdx = src.range(of: "MineScreen()")?.lowerBound
        let badgeIdx = src.range(of: ".badge(hasUpdateBadge ? 1 : 0)")?.lowerBound
        XCTAssertNotNil(mineIdx)
        XCTAssertNotNil(badgeIdx)
        if let m = mineIdx, let b = badgeIdx {
            XCTAssertLessThan(m, b, "红点 badge 须挂在「我的」tab 内容视图上")
        }
    }

    func testAndroidMineTabHasUpdateBadge() throws {
        let src = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(src.contains("_hasUpdateBadge"),
                      "须有更新红点判定")
        XCTAssertTrue(src.contains("Badge(child: Icon(Icons.person_outline))"),
                      "「我的」Tab 须用 Badge 显示红点")
        XCTAssertTrue(src.contains("_hasUpdateBadge\n                      ? const Badge("),
                      "红点须由更新标记驱动，无更新时完全隐藏")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.8</string>"))
        XCTAssertTrue(plist.contains("<string>107</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.8+56"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
