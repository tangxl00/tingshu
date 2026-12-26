import XCTest
@testable import tingshu

/// v2.4.8 守卫：发现页单行导航（音源+分段同行、删「音源：」、全段箭头、切段弹二级菜单）
/// 与「我的」页数据卡 + 常用/关于两组 + 版本副标题精简 + 反馈副标题中性化，双端同步。
final class Build248FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    // MARK: - 发现页导航

    func testDiscoverSingleRowNavigationBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        // 音源标签无「音源：」前缀
        XCTAssertTrue(ios.contains("Text(browseSourceName)"))
        XCTAssertFalse(ios.contains("Text(\"音源："))
        // 一级分段用 Menu（所有段带箭头），切段即选分类并弹二级菜单
        // v2.5.0：改为 enumerated 四色胶囊，旧的 ForEach(groups) { group in 已移除
        XCTAssertTrue(ios.contains("ForEach(Array(groups.enumerated()), id: \\.element.id) { index, group in"))
        XCTAssertTrue(ios.contains("Menu {"))
        XCTAssertTrue(ios.contains("Image(systemName: \"chevron.down\")"))
        XCTAssertTrue(ios.contains("selectedCategoryId = cat.id"))
        // 二级 chip 第二行删除（原 ForEach(categories) { cat in 导航区不再存在）
        XCTAssertFalse(ios.contains("ForEach(categories) { cat in"))

        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(and.contains("SourceRegistry.displayName(_source),"))
        XCTAssertFalse(and.contains("Text('音源："))
        XCTAssertTrue(and.contains("groups.asMap().entries.expand"))
        XCTAssertTrue(and.contains("PopupMenuButton<String>("))
        XCTAssertTrue(and.contains("Icons.expand_more"))
        XCTAssertTrue(and.contains("_categoryId = categoryId"))
        XCTAssertFalse(and.contains("categories.map((c) {"))
    }

    // MARK: - 我的页数据卡 + 分组

    func testMineDataCardAndGroupsBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(ios.contains("Section(\"常用\")"))
        XCTAssertTrue(ios.contains("Section(\"关于\")"))
        XCTAssertFalse(ios.contains("Section(\"外观\")"))
        XCTAssertFalse(ios.contains("Section(\"音源\")"))
        XCTAssertFalse(ios.contains("Section(\"缓存\")"))
        XCTAssertFalse(ios.contains("Section(\"版本\")"))
        XCTAssertFalse(ios.contains("Section(\"反馈\")"))
        XCTAssertFalse(ios.contains("Section(\"免责声明\")"))
        // 三列数据卡：听书数据 Section 内 frame(maxWidth: .infinity) 出现三次
        // （全文件还有更新卡片的同类 frame，故须限定 Section 范围）。
        guard let dataStart = ios.range(of: "Section(\"听书数据\")"),
              let dataEnd = ios.range(of: "Section(\"常用\")") else {
            return XCTFail("听书数据/常用 Section 缺失")
        }
        let dataSection = String(ios[dataStart.lowerBound..<dataEnd.lowerBound])
        // 三列数据卡已拆成 DataCardContent 子视图（降低 SwiftUI 类型检查负担）
        XCTAssertTrue(dataSection.contains("DataCardContent"), "数据卡须使用 DataCardContent")
        XCTAssertTrue(ios.contains("struct DataCardContent"), "DataCardContent 视图须存在")
        // 版本副标题精简
        XCTAssertTrue(ios.contains("Text(\"当前 v\\(UpdateInfo.currentVersion)\")"))
        XCTAssertFalse(ios.contains("当前 v\\(UpdateInfo.currentVersion) · 中转加速"))
        // 反馈副标题中性化，且不引入统计面板入口
        XCTAssertTrue(ios.contains("Text(\"想法与问题，欢迎反馈\")"))
        XCTAssertFalse(ios.contains("统计面板"))

        let and = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(and.contains("Text('常用',"))
        XCTAssertTrue(and.contains("Text('关于',"))
        XCTAssertFalse(and.contains("Text('外观',"))
        XCTAssertFalse(and.contains("Text('音源',"))
        XCTAssertFalse(and.contains("Text('缓存',"))
        XCTAssertFalse(and.contains("Text('版本',"))
        XCTAssertFalse(and.contains("Text('反馈',"))
        XCTAssertFalse(and.contains("Text('免责声明',"))
        XCTAssertTrue(and.contains("const Text('想法与问题，欢迎反馈')"))
        XCTAssertFalse(and.contains("通过 Telegram 发送给开发者"))
        XCTAssertTrue(and.contains("'当前 v${AppMeta.version}'"))
        XCTAssertFalse(and.contains("'当前 v${AppMeta.version} · 中转加速"))
        XCTAssertFalse(and.contains("统计面板"))
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let yml = try Self.source("../../ios/tingshu/project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.7.3"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 136"))
        let plist = try Self.source("../../ios/tingshu/tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.7.3</string>"))
        XCTAssertTrue(plist.contains("<string>136</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.7.3+85"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.7.3'"))
    }
}
