import XCTest
@testable import tingshu

/// CI 稳定性守卫（v2.3.9 后优化）：防止 flaky 治理措施被后续改动回退。
/// 1. 失败只重跑失败用例 + 区分 infra / 逻辑重试路径；
/// 2. 收键盘判定下沉纯函数 + 单测，UI 用例缩为 smoke；
/// 3. 上游不可达 XCTSkip，不误报 App 回归；
/// 4. flaky 看板脚本存在。
final class CIStabilityTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testWorkflowRerunsFailedCasesOnly() throws {
        let wf = try Self.source("../../.github/workflows/ios.yml")
        XCTAssertTrue(wf.contains("ci_failed_tests.py"), "须用脚本从日志提取失败用例")
        XCTAssertTrue(wf.contains("$ONLY_ARGS"), "重试须带 -only-test 参数，不得每次全量")
        XCTAssertTrue(wf.contains("infra flaky detected"), "须区分 infra 抖动路径")
        XCTAssertTrue(wf.contains("logic failure detected"), "须区分逻辑失败路径")
        XCTAssertTrue(wf.contains("xcrun simctl shutdown all"), "infra 路径须重置模拟器")
    }

    func testKeyboardPolicyPureFunctionExtracted() throws {
        let src = try Self.source("tingshu/App/GlobalKeyboardDismiss.swift")
        XCTAssertTrue(src.contains("enum KeyboardDismissPolicy"))
        XCTAssertTrue(src.contains("static func shouldDismissKeyboard(from hitView: UIView?) -> Bool"))
        XCTAssertTrue(src.contains("KeyboardDismissPolicy.shouldDismissKeyboard(from: touch.view)"),
                      "delegate 必须调用纯函数，不得再内联遍历父链")

        let test = try Self.source("tingshuTests/KeyboardDismissPolicyTests.swift")
        XCTAssertTrue(test.contains("testTextFieldHitDoesNotDismiss"))
        XCTAssertTrue(test.contains("testDescendantOfTextFieldDoesNotDismiss"))
    }

    func testUIUseCaseIsSmokeAndSkipsUpstreamFailure() throws {
        let ui = try Self.source("tingshuUITests/BiliPlaybackUITests.swift")
        XCTAssertFalse(ui.contains("infraFlakeDetected"), "infra 容错已上移到 workflow，UI 不得重复")
        XCTAssertTrue(ui.contains("throw XCTSkip"), "上游不可达须跳过而非判失败")
        XCTAssertTrue(ui.contains("isHittable"), "点行前须轮询可点击，避免转场落空")
        XCTAssertTrue(ui.contains("firstCell.waitForExistence(timeout: 10)"),
                      "Build45 的 10s 章节锚守卫不得回退")
    }

    /// v2.3.9 音源检测「不可用」根因守卫：双端探测 switch 必须显式覆盖 teller 分离源。
    /// iOS 曾因缺 case 落入 default .failed，检测恒红；Android 虽 default 兜底可通，
    /// 同样显式列出，防后续分类扩展时错配。
    func testSourceProbeCoversTellerSourcesOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(ios.contains("case SourceRegistry.TINGYOU_XIMALAYA, SourceRegistry.TINGYOU_QINGTING:"),
                      "iOS 音源检测须显式覆盖 teller 分离源，不得落 default .failed")
        XCTAssertTrue(ios.contains("discoverCategory(src: id, categoryId: \"recommend\", page: 1)"))

        let android = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(android.contains("case SourceRegistry.tingyouXimalaya:"))
        XCTAssertTrue(android.contains("case SourceRegistry.tingyouQingting:"))
    }

    /// v2.3.9+ 分类丰富守卫：双端 teller 源分类清单与 category_type 映射逐项一致。
    func testTellerSourceCategoriesEnrichedOnBothPlatforms() throws {
        let iosCatalog = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        let iosAdapter = try Self.source("tingshu/Services/TingyouTellerAdapter.swift")
        let andCatalog = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        let andAdapter = try Self.source("../../android_app/lib/ios_style/tingyou_teller_api.dart")

        // 喜马 13 类（推荐/最新 + 11 个 category_type），蜻蜓 5 类（只列有数据的）。
        for id in ["urban", "fantasy", "mystery", "apocalypse", "history", "romance",
                   "military", "female", "love", "xianxia", "other"] {
            XCTAssertTrue(iosCatalog.contains("DiscoverCategory(id: \"\(id)\""), "iOS 喜马缺分类 \(id)")
            XCTAssertTrue(andCatalog.contains("DiscoverCategory('\(id)'"), "Android 喜马缺分类 \(id)")
            XCTAssertTrue(iosAdapter.contains("\"\(id)\":"), "iOS 映射缺 \(id)")
            XCTAssertTrue(andAdapter.contains("'\(id)':"), "Android 映射缺 \(id)")
        }
        XCTAssertTrue(iosCatalog.contains("case SourceRegistry.TINGYOU_XIMALAYA:"))
        XCTAssertTrue(iosCatalog.contains("case SourceRegistry.TINGYOU_QINGTING:"))

        // 路由必须传 categoryId 走分类过滤，而非只调 search。
        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("Ximalaya.categoryBooks(categoryId: categoryId"))
        XCTAssertTrue(iosRouter.contains("Qingting.categoryBooks(categoryId: categoryId"))
        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("_tingyouXimalaya.categoryBooks(categoryId"))
        XCTAssertTrue(andRouter.contains("_tingyouQingting.categoryBooks(categoryId"))
    }

    func testFlakyDashboardScriptExists() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for rel in ["tools/ci_failed_tests.py", "tools/ci_flaky_dashboard.py"] {
            let path = root.appendingPathComponent(rel)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path.path), "缺少 \(rel)")
        }
    }
}
