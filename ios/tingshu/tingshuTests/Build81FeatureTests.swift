import XCTest
@testable import tingshu

/// v2.1.3 守卫：三项用户反馈修复（双端对称）。
/// 1. 发现页音源下拉补入蜻蜓FM（双端）；
/// 2. 冷启动「加载失败：cancelled」——iOS 脱离 .task 取消传播 + cancelled 纳入重试/中文文案，
///    Android _retryable 纳入 cancel 口径；
/// 3. 启动自动检测更新——iOS 独立 Task 先于启动恢复发起、独立守卫，
///    Android bootstrap 前置到最开头。
/// 版本号 2.1.3 / build 81 / Android build 30。
final class Build81FeatureTests: XCTestCase {

    // MARK: - 需求 1：发现页蜻蜓FM 音源选项

    func testIOSDiscoverDerivesFromRegistry() throws {
        let reg = try Self.source("tingshu/Services/SourceRegistry.swift")
        XCTAssertTrue(reg.contains("static let discoverSources: [String] = [TINGYOU, BILI, YTYSXS, CHILDREN, QINGTING]"),
                      "注册表须有发现页音源唯一真源，且为 v2.4.1 五源（teller 喜马移除）")
        let src = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(src.contains("SourceRegistry.discoverSources.compactMap"),
                      "下拉须从注册表派生，禁止逐源手写 if 分支（蜻蜓FM 遗漏教训）")
        XCTAssertFalse(src.contains("isEnabled(SourceRegistry.QINGTING)"),
                       "不得在下拉里硬编码单个音源分支")
    }

    func testAndroidDiscoverDerivesFromRegistry() throws {
        let reg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(reg.contains("static const List<String> discoverSources = ["),
                      "安卓注册表须有发现页音源唯一真源")
        XCTAssertTrue(reg.contains("static const List<String> discoverSources = [\n    tingyou, bili, ytysxs, children, qingting\n  ];"),
                      "安卓发现页清单须为 v2.4.1 五源（teller 喜马移除）")
        let src = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(src.contains("SourceRegistry.discoverSources"),
                      "下拉须从注册表派生，禁止逐源手写 if 分支")
        XCTAssertFalse(src.contains("isSourceEnabled(SourceRegistry.qingting)"),
                       "不得在下拉里硬编码单个音源分支")
    }

    /// 双端清单逐项一致——新音源接入必须双端同步登记（用户要求长期执行）。
    func testDiscoverSourceListsMatchBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/SourceRegistry.swift")
        let android = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        for src in ["TINGYOU", "BILI", "YTYSXS", "CHILDREN", "QINGTING"] {
            XCTAssertTrue(ios.contains(src), "iOS 发现页清单缺 \(src)")
        }
        for src in ["tingyou", "bili", "ytysxs", "children", "qingting"] {
            XCTAssertTrue(android.contains(src), "Android 发现页清单缺 \(src)")
        }
    }

    func testQingtingCategoriesExistBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        XCTAssertTrue(ios.contains("SourceRegistry.QINGTING"))
        let android = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(android.contains("SourceRegistry.qingting"))
        XCTAssertTrue(android.contains("3496"), "蜻蜓评书分类须在列")
    }

    // MARK: - 需求 2：加载失败 cancelled

    func testIOSDetachesDiscoveryTaskCancellation() throws {
        let src = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(src.contains("Task { await loadCurrent() }"),
                      "首屏加载须用非结构化 Task，脱离 .task 取消传播")
        XCTAssertFalse(src.contains("if viewModel.albums.isEmpty || viewModel.loadError != nil {\n                await loadCurrent()"),
                       "不允许在 .task 内直接 await 首屏加载")
    }

    func testIOSRetriesCancelledAndShowsChineseText() throws {
        let vm = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(vm.contains("urlError.code == .cancelled { return true }"),
                      "URLError.cancelled 须纳入应用层重试")
        XCTAssertTrue(vm.contains("return \"加载被中断，请重试\""),
                      "cancelled 须映射为中文提示，不再透出英文")
    }

    func testAndroidRetryableCoversCancel() throws {
        let src = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(src.contains("text.contains('cancel')"),
                      "安卓自动重试须覆盖 canceled/cancelled")
    }

    // MARK: - 需求 3：启动自动检测更新

    func testIOSAutoUpdateCheckIndependentOfRestore() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(src.contains("didAutoCheckOnLaunch"),
                      "自动检测须有独立守卫，不与启动恢复共用")
        XCTAssertTrue(src.contains("_ = await AppUpdate.autoCheckOnLaunch()"),
                      "自动检测须用非结构化 Task 优先发起")
        // 关键顺序：autoCheckOnLaunch 必须出现在 restoreLastSession 之前
        let autoIdx = src.range(of: "_ = await AppUpdate.autoCheckOnLaunch()")?.lowerBound
        let restoreIdx = src.range(of: "await restoreLastSession()")?.lowerBound
        XCTAssertNotNil(autoIdx)
        XCTAssertNotNil(restoreIdx)
        if let a = autoIdx, let r = restoreIdx {
            XCTAssertLessThan(a, r, "自动检测须排在启动恢复之前，避免串行阻塞")
        }
    }

    func testAndroidAutoUpdateCheckAtBootstrapHead() throws {
        let src = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(src.contains("unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch())"))
        let autoIdx = src.range(of: "unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch())")?.lowerBound
        let waitIdx = src.range(of: "await Future.wait([")?.lowerBound
        XCTAssertNotNil(autoIdx)
        XCTAssertNotNil(waitIdx)
        if let a = autoIdx, let w = waitIdx {
            XCTAssertLessThan(a, w, "自动检测须前置到本地存储加载之前")
        }
        // 只允许一处发起，避免重复
        XCTAssertEqual(src.components(separatedBy: "unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch())").count - 1,
                       1, "bootstrap 内自动检测只应发起一次")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.7</string>"))
        XCTAssertTrue(plist.contains("<string>116</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.7+65"))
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
