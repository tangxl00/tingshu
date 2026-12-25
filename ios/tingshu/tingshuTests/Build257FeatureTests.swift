import XCTest
@testable import tingshu

/// v2.5.7 守卫：发现页一级分类胶囊标签互斥。
/// 同一音源下选择某胶囊的二级项时，清空其余胶囊标签（恢复默认段名），
/// 只保留当前选中项；音源胶囊文案固定、切音源仍清空全部（v2.5.6 行为不变）。
/// 双端同构；不锁版本号、不锁 README。
final class Build257FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testIosCapsuleLabelsAreMutuallyExclusive() throws {
        let ios = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")

        // 非悦听分段胶囊：写入前清空字典，再只写当前 group.id
        let segWrite = "manualLabels = [:]\n                                    // v2.5.6：记录该段所选分类名，胶囊文案随之显示\n                                    manualLabels[group.id] = cat.name"
        XCTAssertTrue(ios.contains(segWrite),
                      "iOS 分段胶囊须先清空字典再写当前项（互斥）")

        // 悦听分类胶囊：同样先清空再只写 ytysxs-category
        let ytWrite = "manualLabels = [:]\n                                manualLabels[\"ytysxs-category\"] = cat.name"
        XCTAssertTrue(ios.contains(ytWrite),
                      "iOS 悦听分类胶囊须先清空字典再写当前项（互斥）")

        // 写入点恰好 2 处互斥清空（悦听分类 + 分段），切源/回落另 2 处全清
        XCTAssertEqual(ios.components(separatedBy: "manualLabels = [:]").count - 1, 4,
                      "iOS manualLabels 全清共 4 处：回落 + 切源 + 悦听写入 + 分段写入")

        // 音源胶囊与推荐胶囊文案固定，不受互斥影响
        XCTAssertTrue(ios.contains("Text(browseSourceName)"), "iOS 音源胶囊固定文案")
        XCTAssertTrue(ios.contains("Text(\"推荐\")"), "iOS 推荐胶囊固定文案")
    }

    func testAndroidCapsuleLabelsAreMutuallyExclusive() throws {
        let and = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        func compact(_ text: String) -> String {
            text.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        }

        // 悦听分类 / 非悦听分段：均在 setState 内先 clear 再只写当前项
        let ytBlock = "_manualLabels.clear();\n                                    _manualLabels['ytysxs-category'] = selectedName;"
        XCTAssertTrue(compact(and).contains(compact(ytBlock)),
                      "Android 悦听分类须先 clear 再写当前项（互斥）")
        let segBlock = "_manualLabels.clear();\n                                      _manualLabels[groupId] = selectedName;"
        XCTAssertTrue(compact(and).contains(compact(segBlock)),
                      "Android 分段胶囊须先 clear 再写当前项（互斥）")

        // clear 共 3 处：切源 + 悦听写入 + 分段写入
        XCTAssertEqual(and.components(separatedBy: "_manualLabels.clear();").count - 1, 3,
                      "Android _manualLabels.clear() 共 3 处：切源 + 悦听写入 + 分段写入")

        // 推荐胶囊固定
        XCTAssertTrue(compact(and).contains(compact("_capsuleChild(\n                                  '推荐',")),
                      "Android 推荐胶囊固定文案")
    }
}
