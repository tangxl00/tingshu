import XCTest
@testable import tingshu

/// v2.3.8 守卫：儿童独立音源（children）——听友FM 儿童关键词 10 分类聚合，
/// 复用云函数 /children?page=N&category=X；发现页下拉、音源管理、搜索聚合、五链路双端同步。
final class Build108FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testRegistryAndSearchListsIncludeChildren() throws {
        let ios = try Self.source("tingshu/Services/SourceRegistry.swift")
        XCTAssertTrue(ios.contains("static let CHILDREN = \"children\""))
        XCTAssertTrue(ios.contains("case CHILDREN: return \"儿童\""))
        XCTAssertTrue(ios.contains("CHILDREN, TINGYOU_XIMALAYA, TINGYOU_QINGTING]"))
        let store = try Self.source("tingshu/Data/DataStore.swift")
        XCTAssertTrue(store.contains("SourceRegistry.CHILDREN,"))
        XCTAssertTrue(SourceEnabledStore.searchSources.contains(SourceRegistry.CHILDREN))

        let android = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(android.contains("static const String children = 'children'"))
        XCTAssertTrue(android.contains("case children:"))
        XCTAssertTrue(android.contains("children, tingyouXimalaya, tingyouQingting"))
    }

    func testAdapterUsesPaginatedChildrenEndpointOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/ChildrenAdapter.swift")
        XCTAssertTrue(ios.contains("/children"))
        XCTAssertTrue(ios.contains("URLQueryItem(name: \"page\""))
        XCTAssertTrue(ios.contains("URLQueryItem(name: \"category\""))
        XCTAssertTrue(ios.contains("sourceOverride: source"))
        let android = try Self.source("../../android_app/lib/ios_style/children_api.dart")
        XCTAssertTrue(android.contains("fetchJson('/children'"))
        XCTAssertTrue(android.contains("'page': page"))
        XCTAssertTrue(android.contains("'category': category"))
        XCTAssertTrue(android.contains("source: SourceRegistry.children"))
    }

    func testRouterAndPlaybackHandleChildrenOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertGreaterThanOrEqual(
            ios.components(separatedBy: "case SourceRegistry.CHILDREN:").count - 1, 4)
        for marker in ["ChildrenAdapter.search", "ChildrenAdapter.detail",
                       "ChildrenAdapter.chapters", "ChildrenAdapter.categoryBooks"] {
            XCTAssertTrue(ios.contains(marker), "iOS SourceRouter 缺 \(marker)")
        }
        let playback = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(playback.contains("ChildrenAdapter.playUrl"))

        let android = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertGreaterThanOrEqual(
            android.components(separatedBy: "case SourceRegistry.children:").count - 1, 5)
        for marker in ["_children.search", "_children.detail", "_children.chapters",
                       "_children.categoryBooks", "_children.playUrl"] {
            XCTAssertTrue(android.contains(marker), "Android SourceRouter 缺 \(marker)")
        }
    }

    func testLoadMoreDeduplicatesAcrossPagesOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(ios.contains("let seen = Set(albums.map(\\.albumId))"),
                      "iOS 翻页去重被移除")
        XCTAssertTrue(ios.contains("result.items.filter { !seen.contains($0.albumId) }"))
        let android = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(android.contains("final seen = _albums.map((a) => a.albumId).toSet()"),
                      "Android 翻页去重被移除")
        XCTAssertTrue(android.contains("result.items.where((a) => !seen.contains(a.albumId))"))
    }

    func testDiscoverAndSourceManageShowChildren() throws {
        XCTAssertTrue(DiscoverCatalog.sourceOptions.contains { $0.id == SourceRegistry.CHILDREN })
        let cats = DiscoverCatalog.categories(for: SourceRegistry.CHILDREN)
        let expected: [(String, String)] = [
            ("recommend", "推荐"),
            ("tonghua", "童话"),
            ("shuqian", "睡前故事"),
            ("shaoner", "少儿"),
            ("yuyan", "寓言"),
            ("huiben", "绘本"),
            ("erge", "儿歌"),
            ("qinzi", "亲子"),
            ("qimeng", "启蒙"),
            ("yingyu", "少儿英语"),
        ]
        XCTAssertEqual(cats.count, expected.count)
        for (idx, pair) in expected.enumerated() {
            XCTAssertEqual(cats[idx].id, pair.0)
            XCTAssertEqual(cats[idx].name, pair.1)
        }
        let iosAdapter = try Self.source("tingshu/Services/ChildrenAdapter.swift")
        for (id, _) in expected {
            XCTAssertTrue(iosAdapter.contains("\"" + id + "\""), "iOS 适配器缺分类 \(id)")
        }
        let androidApi = try Self.source("../../android_app/lib/ios_style/children_api.dart")
        for (id, _) in expected {
            XCTAssertTrue(androidApi.contains("'" + id + "'"), "Android 适配器缺分类 \(id)")
        }

        let iosManage = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(iosManage.contains("Row(id: SourceRegistry.CHILDREN, name: \"儿童\""))
        let androidReg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        let androidCats = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(androidCats.contains("DiscoverCategory('yingyu', '少儿英语')"))
        XCTAssertTrue(androidCats.contains("DiscoverCategory('huiben', '绘本')"))
        let androidManage = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(androidManage.contains("id: SourceRegistry.children, name: '儿童'"))
    }
}
