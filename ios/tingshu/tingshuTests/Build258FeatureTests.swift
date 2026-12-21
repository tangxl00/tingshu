import XCTest
@testable import tingshu

/// v2.5.7 守卫：
/// 1) 切源竞态——旧请求结果不得覆盖新音源页面（双端）；
/// 2) B站「热门推荐」大IP轮换池（盗墓笔记/凡人修仙传等，8 本轮换）。
/// 不锁版本号、不锁 README。
final class Build258FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    private static let hotIPs = [
        "盗墓笔记 有声小说",
        "凡人修仙传 有声小说",
        "斗破苍穹 有声小说",
        "斗罗大陆 有声小说",
        "鬼吹灯 有声小说",
        "遮天 有声小说",
        "完美世界 有声小说",
        "庆余年 有声小说",
    ]

    func testIosDiscardsStaleResultAfterSourceSwitch() throws {
        let vm = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")

        // 完成 / 失败 / 翻页三条路径都须检查排队中的新目标
        let guardCount = vm.components(separatedBy: "pendingTarget == nil || pendingTarget == target").count - 1
        XCTAssertEqual(guardCount, 3,
                       "iOS 过期结果保护须覆盖完成、失败、翻页三条路径")

        // 排队新目标仍存在（切源不丢用户操作）
        XCTAssertTrue(vm.contains("pendingTarget = target"),
                      "iOS 切源时仍须排队最新目标，待当前请求结束后补跑")
        // 切源时先同步显示目标缓存
        XCTAssertTrue(vm.contains("albums = freshMemory(key)"),
                      "iOS 切源时须先显示目标音源缓存")
    }

    func testAndroidGenerationGuardsStaleResult() throws {
        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")

        XCTAssertTrue(and.contains("int _loadGeneration = 0;"),
                      "Android 须有切源竞态令牌")
        XCTAssertTrue(and.contains("final gen = ++_loadGeneration;"),
                      "Android 每次加载须递增令牌")

        let guardCount = and.components(separatedBy: "gen != _loadGeneration").count - 1
        XCTAssertEqual(guardCount, 5,
                       "Android 五处异步返回点均须校验令牌")

        // 旧实现用 _loading 吞掉切源触发的刷新，会导致 B 源永不加载
        XCTAssertFalse(and.contains("if (_loading) return;\n    if (refresh) {"),
                       "Android 不得再用 _loading 吞掉切源刷新")
        XCTAssertTrue(and.contains("if (!refresh && _loading) return;"),
                      "Android 仅翻页禁止并发，首屏刷新须可切入")
        XCTAssertTrue(and.contains("final cacheKey = _cacheKey;"),
                      "Android 缓存键须在请求发起时捕获，切源后不得写错源")
    }

    func testBiliHotRecommendationUsesBigIpMix() throws {
        let bili = try Self.source("tingshu/Services/BiliSearchApi.swift")
        XCTAssertTrue(bili.contains("enum BiliHotIPs"), "iOS 须有大IP混排池")
        XCTAssertTrue(bili.contains("static let keywords: [String] = ["),
                      "iOS 大IP池须为静态清单")
        for ip in Self.hotIPs {
            XCTAssertTrue(bili.contains("\"\(ip)\""), "iOS 大IP池须含 \(ip)")
        }
        XCTAssertTrue(bili.contains("static let mixSize = 3"), "iOS 首屏须混排 3 个 IP")
        XCTAssertTrue(bili.contains("static func rotate()"), "iOS 须支持冷启动/切源换组")
        XCTAssertTrue(bili.contains("static func currentMix()"), "iOS 须有会话内稳定混排")
        XCTAssertTrue(bili.contains("static var cacheToken"), "iOS 缓存键须带混排签名")

        let router = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(router.contains("let mix = BiliHotIPs.currentMix()"),
                      "iOS 热门推荐须走多IP混排")
        XCTAssertTrue(router.contains("hotSearchResults("), "iOS 须并发搜多个 IP")
        XCTAssertTrue(router.contains("Self.interleaveBili("), "iOS 须按 IP 交错合并")
        XCTAssertTrue(router.contains("BiliCategories.ORDER_CLICK"),
                      "iOS 热门推荐须按播放量取热门版本")
        XCTAssertTrue(router.contains("pages.contains { $0.hasMore }"),
                      "iOS 任一 IP 有更多则允许翻页")

        let vm = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(vm.contains("BiliHotIPs.cacheToken"),
                      "iOS 热门缓存键须带混排签名，避免旧会话内容闪现")
        let app = try Self.source("tingshu/App/TingYouApp.swift")
        XCTAssertTrue(app.contains("BiliHotIPs.rotate()"), "iOS 冷启动须换组")
        let discover = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(discover.contains("if src == SourceRegistry.BILI { BiliHotIPs.rotate() }"),
                      "iOS 切到 B站音源须换组")

        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("import 'dart:math';"), "Android 须引入随机数")
        XCTAssertTrue(andRouter.contains("class BiliHotIps"), "Android 须有大IP混排池")
        for ip in Self.hotIPs {
            XCTAssertTrue(andRouter.contains("'\(ip)'"), "Android 大IP池须含 \(ip)")
        }
        XCTAssertTrue(andRouter.contains("static const int mixSize = 3"), "Android 首屏须混排 3 个 IP")
        XCTAssertTrue(andRouter.contains("static void rotate()"), "Android 须支持冷启动/切源换组")
        XCTAssertTrue(andRouter.contains("static List<String> currentMix()"), "Android 须有会话内稳定混排")
        XCTAssertTrue(andRouter.contains("static String get cacheToken"), "Android 缓存键须带混排签名")
        XCTAssertTrue(andRouter.contains("final mix = BiliHotIps.currentMix();"),
                      "Android 热门推荐须走多IP混排")
        XCTAssertTrue(andRouter.contains("Future.wait<List<Book>>"), "Android 须并发搜多个 IP")
        XCTAssertTrue(andRouter.contains("_interleaveBili(pages)"), "Android 须按 IP 交错合并")
        XCTAssertTrue(andRouter.contains("order: 'click'"),
                      "Android 热门推荐须按播放量取热门版本")

        let andVM = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(andVM.contains("BiliHotIps.cacheToken"),
                      "Android 热门缓存键须带混排签名")
        XCTAssertTrue(andVM.contains("if (source == SourceRegistry.bili) BiliHotIps.rotate();"),
                      "Android 切到 B站音源须换组")
        let andApp = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(andApp.contains("BiliHotIps.rotate();"), "Android 冷启动须换组")
    }
}
