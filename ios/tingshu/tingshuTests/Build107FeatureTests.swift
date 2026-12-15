import XCTest
@testable import tingshu

/// v2.3.7 守卫：听友FM 网站音源（tingyou_web）接入完整性。
/// 双端同步：注册表 / 搜索源清单 / 发现页清单 / 五链路路由 / 分类映射 / 代理适配器。
final class Build107FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testRegistryRegistersTingyouWebOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/SourceRegistry.swift")
        XCTAssertTrue(ios.contains("static let TINGYOU_WEB = \"tingyou_web\""))
        XCTAssertTrue(ios.contains("case TINGYOU_WEB: return \"听友FM网站\""))
        XCTAssertTrue(ios.contains("TINGYOU_WEB"))

        let android = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(android.contains("static const String tingyouWeb = 'tingyou_web'"))
        XCTAssertTrue(android.contains("case tingyouWeb:"))
    }

    func testSourceRouterHandlesFiveChainsOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/SourceRouter.swift")
        for marker in [
            "case SourceRegistry.TINGYOU_WEB:",
            "TingyouWebAdapter.search",
            "TingyouWebAdapter.detail",
            "TingyouWebAdapter.chapters",
        ] {
            XCTAssertTrue(ios.contains(marker), "iOS SourceRouter 缺 \(marker)")
        }
        let playback = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(playback.contains("TingyouWebAdapter.playUrl"))

        let android = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        for marker in [
            "case SourceRegistry.tingyouWeb:",
            "_tingyouWeb.search",
            "_tingyouWeb.detail",
            "_tingyouWeb.chapters",
            "_tingyouWeb.categoryBooks",
            "_tingyouWeb.playUrl",
        ] {
            XCTAssertTrue(android.contains(marker), "Android SourceRouter 缺 \(marker)")
        }
    }

    func testCategoryKeywordsMatchBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/TingyouWebAdapter.swift")
        let android = try Self.source("../../android_app/lib/ios_style/tingyou_web_api.dart")
        for keyword in ["有声小说", "儿童故事", "历史", "悬疑", "玄幻", "武侠", "都市", "评书", "言情", "科幻"] {
            XCTAssertTrue(ios.contains(keyword), "iOS 分类映射缺 \(keyword)")
            XCTAssertTrue(android.contains(keyword), "Android 分类映射缺 \(keyword)")
        }
        XCTAssertEqual(DiscoverCatalog.categories(for: SourceRegistry.TINGYOU_WEB).count, 10)
    }

    func testProxyUsesHeaderAuthAndLivePlayUrl() throws {
        let ios = try Self.source("tingshu/Services/TingyouWebAdapter.swift")
        XCTAssertTrue(ios.contains("X-API-Key"), "代理必须 Header-only 鉴权")
        XCTAssertFalse(ios.contains("?key="), "不得把 key 放进 URL")
        XCTAssertTrue(ios.contains("chapterIdx"), "播放须传上游 1-based 章节序号")
        XCTAssertTrue(ios.contains("URLQueryItem(name: \"page\""), "搜索须支持分页")
    }
}
