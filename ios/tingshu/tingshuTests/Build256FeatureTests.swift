import XCTest
@testable import tingshu

/// v2.5.6 守卫：发现页胶囊文案跟随用户所选的二级分类。
/// 默认段名，手动选二级分类后胶囊显示该分类名；切源/回推荐重置为默认态。
/// 双端同构；不锁版本号、不锁 README。
final class Build256FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testIosCapsuleLabelFollowsManualCategory() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")

        // 状态字典 + 切源/回落重置
        XCTAssertTrue(ios.contains("@State private var manualLabels: [String: String] = [:]"),
                      "iOS 须有 manualLabels 状态")
        XCTAssertTrue(ios.contains("manualLabels = [:]"),
                      "iOS 切源须清空 manualLabels")

        // 非悦听分段胶囊：默认段名，选中后显示分类名，且写入字典
        XCTAssertTrue(ios.contains("Text(manualLabels[group.id] ?? group.name)"),
                      "iOS 分段胶囊默认段名、选中后显示分类名")
        XCTAssertTrue(ios.contains("manualLabels[group.id] = cat.name"),
                      "iOS 分段胶囊选中时须记录分类名")

        // 悦听分类胶囊：单级扁平 + 文案跟随 + 回推荐清空
        XCTAssertTrue(ios.contains("ForEach(groups.flatMap { $0.categories }) { cat in"),
                      "iOS 悦听分类须单级扁平")
        XCTAssertTrue(ios.contains("Text(manualLabels[\"ytysxs-category\"] ?? \"分类\")"),
                      "iOS 悦听分类胶囊须显示所选分类名")
        XCTAssertTrue(ios.contains("manualLabels[\"ytysxs-category\"] = cat.name"),
                      "iOS 悦听分类选中时须记录分类名")
        XCTAssertTrue(ios.contains("manualLabels[\"ytysxs-category\"] = nil"),
                      "iOS 回推荐时须清空分类胶囊文案")

        // 推荐胶囊与音源胶囊文案固定，不受影响
        XCTAssertTrue(ios.contains("Text(\"推荐\")"), "iOS 推荐胶囊须固定文案")
        XCTAssertTrue(ios.contains("Text(browseSourceName)"), "iOS 音源胶囊须固定文案")
    }

    func testAndroidCapsuleLabelFollowsManualCategory() throws {
        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        func compact(_ text: String) -> String {
            text.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        }

        // 状态字典 + 切源/回推荐重置
        XCTAssertTrue(compact(and).contains(compact("final Map<String, String> _manualLabels = <String, String>{};")),
                      "Android 须有 _manualLabels 状态")
        XCTAssertTrue(compact(and).contains(compact("_manualLabels.clear()")),
                      "Android 切源须清空 _manualLabels")
        XCTAssertTrue(compact(and).contains(compact("_manualLabels.remove('ytysxs-category')")),
                      "Android 回推荐须清空分类胶囊文案")

        // 非悦听分段胶囊：默认段名，选中后显示分类名，且写入字典
        XCTAssertTrue(compact(and).contains(compact("_manualLabels[groupId] ?? g.name")),
                      "Android 分段胶囊默认段名、选中后显示分类名")
        XCTAssertTrue(compact(and).contains(compact("_manualLabels[groupId] = selectedName")),
                      "Android 分段胶囊选中时须记录分类名")

        // 悦听分类胶囊：文案跟随 + 写入字典
        XCTAssertTrue(compact(and).contains(compact("_manualLabels['ytysxs-category'] ?? '分类'")),
                      "Android 悦听分类胶囊须显示所选分类名")
        XCTAssertTrue(compact(and).contains(compact("_manualLabels['ytysxs-category'] = selectedName")),
                      "Android 悦听分类选中时须记录分类名")

        // 推荐胶囊文案固定
        XCTAssertTrue(compact(and).contains(compact("_capsuleChild(\n                                  '推荐',")),
                      "Android 推荐胶囊须固定文案")
    }

    func testDefaultSourceIsBiliAndBiliCategoriesUsePubdate() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(ios.contains("private var browseSource = SourceRegistry.BILI"),
                      "iOS 发现页默认音源须为 B站")
        XCTAssertTrue(ios.contains("@State private var selectedCategoryId = \"hot\""),
                      "iOS 默认分类须为 B站热门推荐")

        let bili = try Self.source("tingshu/Services/BiliSearchApi.swift")
        XCTAssertTrue(bili.contains("order: String = BiliCategories.ORDER_TOTALRANK"),
                      "iOS B站搜索须支持 order 参数且默认 totalrank（搜索页不变）")
        XCTAssertTrue(bili.contains("order: order, wbiKey: wbi, wtsSeconds: wts"),
                      "iOS B站搜索须把 order 传入 URL")
        XCTAssertTrue(bili.contains("keywords: [\"有声小说\"], order: ORDER_PUBDATE"),
                      "iOS B站分类配置表须保留 pubdate 基线（hot 在 router 层由 v2.5.7 大IP池覆盖）")

        let router = try Self.source("tingshu/Services/SourceRouter.swift")
        // v2.5.8：hot 由单关键词改为多IP混排，排序改在 hotSearchResults 调用处断言。
        XCTAssertTrue(router.contains("order: BiliCategories.ORDER_CLICK"),
                      "iOS 发现页 hot 须走大IP播放量排序")
        XCTAssertTrue(router.contains("let order = cat?.order ?? BiliCategories.ORDER_TOTALRANK"),
                      "iOS 其余分类须透传该分类 order")

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("String _source = SourceRegistry.bili;"),
                      "Android 发现页默认音源须为 B站")
        XCTAssertTrue(and.contains("String _categoryId = 'hot';"),
                      "Android 默认分类须为 B站热门推荐")

        let reg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(reg.contains("DiscoverCategory('hot', '热门推荐', keyword: '有声小说', order: 'pubdate')"),
                      "Android B站分类配置表须保留 pubdate 基线（hot 在 router 层由 v2.5.7 大IP池覆盖）")
        XCTAssertFalse(reg.contains("order: 'click'"), "Android 分类配置表不得写 click（hot 在 router 特判）")
        XCTAssertFalse(reg.contains("order: 'totalrank'"), "Android B站不得再按综合排序")
    }

    func testYtysxsFlatMenuHasAllTenCategoriesOnBothPlatforms() throws {
        let catalog = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        let cats = DiscoverCatalog.categories(for: SourceRegistry.YTYSXS)
        XCTAssertEqual(cats.count, 10, "悦听仍为 10 个详细类（与 Build50 一致）")
        XCTAssertTrue(cats.contains { $0.name == "玄幻" }, "悦听详类须含玄幻")
        XCTAssertTrue(cats.contains { $0.name == "武侠" }, "悦听详类须含武侠")

        // 听友FM 小说段含「玄幻奇幻」，是用户举例的落点
        let tingyouCats = DiscoverCatalog.groups(for: SourceRegistry.TINGYOU)
            .first(where: { $0.id == "novel" })?.categories ?? []
        XCTAssertTrue(tingyouCats.contains { $0.name == "玄幻奇幻" },
                      "听友FM 小说段须含玄幻奇幻")
    }
}
