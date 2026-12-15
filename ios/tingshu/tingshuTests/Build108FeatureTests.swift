import XCTest
@testable import tingshu

/// v2.3.8 守卫：儿童独立音源（children）——听友FM「儿童故事 + 儿童」双关键词聚合，
/// 复用云函数 /children?page=N；发现页下拉、音源管理、搜索聚合、五链路双端同步。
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
        XCTAssertTrue(ios.contains("WUYU_QINGTING, TINGYOU_WEB, CHILDREN]"))
        let store = try Self.source("tingshu/Data/DataStore.swift")
        XCTAssertTrue(store.contains("SourceRegistry.CHILDREN,"))
        XCTAssertTrue(SourceEnabledStore.searchSources.contains(SourceRegistry.CHILDREN))

        let android = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(android.contains("static const String children = 'children'"))
        XCTAssertTrue(android.contains("case children:"))
        XCTAssertTrue(android.contains("tingyouWeb, children"))
    }

    func testAdapterUsesPaginatedChildrenEndpointOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/ChildrenAdapter.swift")
        XCTAssertTrue(ios.contains("/children"))
        XCTAssertTrue(ios.contains("URLQueryItem(name: \"page\""))
        XCTAssertTrue(ios.contains("sourceOverride: source"))
        let android = try Self.source("../../android_app/lib/ios_style/children_api.dart")
        XCTAssertTrue(android.contains("fetchJson('/children'"))
        XCTAssertTrue(android.contains("'page': page"))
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

    func testDiscoverAndSourceManageShowChildren() throws {
        XCTAssertTrue(DiscoverCatalog.sourceOptions.contains { $0.id == SourceRegistry.CHILDREN })
        let cats = DiscoverCatalog.categories(for: SourceRegistry.CHILDREN)
        XCTAssertEqual(cats.count, 1)
        XCTAssertEqual(cats.first?.id, "recommend")

        let iosManage = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(iosManage.contains("Row(id: SourceRegistry.CHILDREN, name: \"儿童\""))
        let androidReg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(androidReg.contains("DiscoverCategory('recommend', '推荐')"))
        let androidManage = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(androidManage.contains("id: SourceRegistry.children, name: '儿童'"))
    }
}
