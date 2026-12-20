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

    func testBiliHotRecommendationUsesBigIpRotation() throws {
        let bili = try Self.source("tingshu/Services/BiliSearchApi.swift")
        XCTAssertTrue(bili.contains("enum BiliHotIPs"), "iOS 须有大IP轮换池")
        XCTAssertTrue(bili.contains("static let keywords: [String] = ["),
                      "iOS 大IP池须为静态清单")
        for ip in Self.hotIPs {
            XCTAssertTrue(bili.contains("\"\(ip)\""), "iOS 大IP池须含 \(ip)")
        }
        XCTAssertTrue(bili.contains("now.timeIntervalSince(selectedAt) < 120"),
                      "iOS 2 分钟内须复用同一 IP，防止翻页串书单")
        XCTAssertTrue(bili.contains("if idx == lastIndex { idx = (idx + 1) % keywords.count }"),
                      "iOS 轮换时须排除上次 IP")

        let router = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(router.contains("isHot ? BiliHotIPs.nextKeyword()"),
                      "iOS 热门推荐须走大IP轮换词")
        XCTAssertTrue(router.contains("isHot ? BiliCategories.ORDER_CLICK"),
                      "iOS 热门推荐须按播放量取该IP热门版本")
        XCTAssertTrue(router.contains("(cat?.order ?? BiliCategories.ORDER_TOTALRANK)"),
                      "iOS 其余分类仍沿用各自排序")

        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("import 'dart:math';"), "Android 须引入随机数")
        XCTAssertTrue(andRouter.contains("class BiliHotIps"), "Android 须有大IP轮换池")
        for ip in Self.hotIPs {
            XCTAssertTrue(andRouter.contains("'\(ip)'"), "Android 大IP池须含 \(ip)")
        }
        XCTAssertTrue(andRouter.contains("now.difference(_selectedAt!).inSeconds < 120"),
                      "Android 2 分钟内须复用同一 IP")
        XCTAssertTrue(andRouter.contains("if (idx == _lastIndex) idx = (idx + 1) % keywords.length;"),
                      "Android 轮换时须排除上次 IP")
        XCTAssertTrue(andRouter.contains("isHot ? BiliHotIps.nextKeyword()"),
                      "Android 热门推荐须走大IP轮换词")
        XCTAssertTrue(andRouter.contains("isHot ? 'click'"),
                      "Android 热门推荐须按播放量取该IP热门版本")
    }
}
