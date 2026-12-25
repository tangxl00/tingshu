import XCTest
@testable import tingshu

/// v2.5.5 守卫：悦听发现页一级菜单改为「推荐 / 分类」两胶囊（连同音源共 3 项），
/// 分类下拉含三段及详细类，推荐按站点浏览量降序。双端同构，不锁版本号、不锁 README。
final class Build255FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testYtysxsThreeCapsulesCenteredOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("browseSource == SourceRegistry.YTYSXS"),
                      "iOS 须有悦听专属胶囊分支")
        XCTAssertTrue(ios.contains("Text(\"推荐\")"), "iOS 须有推荐胶囊（固定文案）")
        // v2.5.6：分类胶囊文案跟随所选二级分类（默认「分类」）
        XCTAssertTrue(ios.contains("Text(manualLabels[\"ytysxs-category\"] ?? \"分类\")"),
                      "iOS 分类胶囊须显示所选分类名")
        XCTAssertTrue(ios.contains(".frame(maxWidth: .infinity, alignment: .center)"),
                      "胶囊行须保持居中，不改成横向滚动")
        XCTAssertFalse(ios.contains("ScrollView(.horizontal)"),
                       "胶囊行不得横向滚动（保持 2.5.3 居中设定）")
        XCTAssertTrue(ios.contains("if src == SourceRegistry.YTYSXS {\n            selectedCategoryId = \"hot\""),
                      "iOS 切到悦听须默认落推荐榜")

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        func compact(_ text: String) -> String {
            text.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        }
        XCTAssertTrue(compact(and).contains(compact("_source == SourceRegistry.ytysxs")),
                      "Android 须有悦听专属胶囊分支")
        XCTAssertTrue(compact(and).contains(compact("_capsuleChild(\n                                  '推荐',")), "Android 须有推荐胶囊（固定文案）")
        // v2.5.6：分类胶囊文案跟随所选二级分类（默认「分类」）
        XCTAssertTrue(compact(and).contains(compact("_manualLabels['ytysxs-category'] ?? '分类'")),
                      "Android 分类胶囊须显示所选分类名")
        XCTAssertTrue(compact(and).contains(compact("mainAxisAlignment: MainAxisAlignment.center")),
                      "Android 胶囊行须居中")
        XCTAssertTrue(compact(and).contains(compact("final isYtysxs = source == SourceRegistry.ytysxs;")),
                      "Android 切到悦听须默认落推荐榜")
    }

    func testYtysxsCategoryGroupsInsideOneMenuOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        // v2.5.6：iOS 分类胶囊改单级扁平 10 详细类（去掉原嵌套 Menu 的三级结构）
        XCTAssertTrue(ios.contains("ForEach(groups.flatMap { $0.categories }) { cat in"),
                      "iOS 分类胶囊须单级扁平遍历全部详细类")
        XCTAssertFalse(ios.contains("ForEach(groups) { group in"),
                       "iOS 不得再保留嵌套段 Menu")
        let catalog = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        XCTAssertEqual(DiscoverCatalog.groups(for: SourceRegistry.YTYSXS).count, 3,
                       "悦听仍为三段（言情仙侠 / 历史都市 / 武侠科幻）")
        XCTAssertEqual(DiscoverCatalog.categories(for: SourceRegistry.YTYSXS).count, 10,
                       "悦听详细分类仍为 10 个（不动 Build50 断言）")

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("'${g.name} ▾'"), "Android 分类下拉须显示段名 ▾")
        XCTAssertTrue(and.contains("enabled: false"), "Android 段名须作禁用标题")
        XCTAssertTrue(and.range(of: #"EdgeInsets\.only\(\s*left:\s*12\s*,?\s*\)"#, options: .regularExpression) != nil, "Android 详细类须缩进")
    }

    func testYtysxsHotRankIndexAndRoutingOnBothPlatforms() throws {
        let iosAdapter = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(iosAdapter.contains("categoryId == \"hot\""), "iOS 须有 hot 伪分类分支")
        XCTAssertTrue(iosAdapter.contains("ytysxs_hot_index"), "iOS 须读热度索引")
        XCTAssertTrue(iosAdapter.contains("let views: Int64"), "iOS IndexRow 须含 views")
        let iosScreen = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(iosScreen.contains("if src.id == SourceRegistry.YTYSXS {\n                return .category(src: src.id, categoryId: \"hot\")"),
                      "iOS 预热须含悦听推荐榜")

        let andAdapter = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(andAdapter.contains("categoryId == 'hot'"), "Android 须有 hot 伪分类分支")
        XCTAssertTrue(andAdapter.contains("assets/ytysxs_hot_index.txt"), "Android 须读热度索引")
        XCTAssertTrue(andAdapter.contains("final int views"), "Android IndexRow 须含 views")
        let pub = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pub.contains("- assets/ytysxs_hot_index.txt"), "Android 须注册热度索引资源")

        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("playCount: row.views > 0 ? row.views : nil"),
                      "iOS 热度榜须透传 views 到 playCount")
        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("playCount: r.views > 0 ? r.views : null"),
                      "Android 热度榜须透传 views 到 playCount")
    }
}
