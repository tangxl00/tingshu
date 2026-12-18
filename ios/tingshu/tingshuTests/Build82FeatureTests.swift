import XCTest
@testable import tingshu

/// v2.1.4 守卫：蜻蜓FM 发现页分类拉取失败（NSURLErrorDomain -1011）修复。
/// 根因：m.qtfm.cn/categories/{id}/ SSR 页被华为云 WAF 拦截，HTTP 200 但返回
/// Access Verification，无 window.__initStores → 双端解析失败。
/// 修复：双端改走站点前端同源的官方 JSON 接口
/// webapi.qtfm.cn/api/mobile/categories/new/{id}?sex=female。
/// 版本号 2.1.4 / build 82 / Android build 31。
final class Build82FeatureTests: XCTestCase {

    // MARK: - 需求：双端分类接口统一切到官方 JSON

    func testIOSQingtingCategoryUsesJSONAPI() throws {
        let src = try Self.source("tingshu/Services/QingtingAdapter.swift")
        XCTAssertTrue(src.contains("webapi.qtfm.cn/api/mobile/categories/new/"),
                      "iOS 分类须走官方 JSON 接口")
        XCTAssertTrue(src.contains("?sex=female"), "JSON 接口须带站点前端默认 sex 参数")
        XCTAssertTrue(src.contains("obj[\"recommend\"] as? [[String: Any]]"),
                      "须解析顶层 recommend 数组")
        XCTAssertFalse(src.contains("m.qtfm.cn/categories/"),
                       "不得再抓被 WAF 拦截的 SSR 分类页")
        XCTAssertFalse(src.contains("extractInitStores(html)"),
                       "分类链路不得依赖 window.__initStores")
    }

    func testAndroidQingtingCategoryUsesJSONAPI() throws {
        let src = try Self.source("../../android_app/lib/ios_style/qingting_api.dart")
        XCTAssertTrue(src.contains("/api/mobile/categories/new/$categoryId?sex=female"),
                      "Android 分类须走官方 JSON 接口")
        XCTAssertTrue(src.contains("decoded['recommend'] as List?"),
                      "须解析顶层 recommend 数组")
        XCTAssertFalse(src.contains("m.qtfm.cn/categories/"),
                       "不得再抓被 WAF 拦截的 SSR 分类页")
        XCTAssertFalse(src.contains("extractInitStores(res.data"),
                       "分类链路不得依赖 window.__initStores")
    }

    /// 双端字段映射必须对齐：recommend[*].data.data[*]，link.content 为频道 ID。
    func testQingtingCategoryFieldMappingBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/QingtingAdapter.swift")
        let android = try Self.source("../../android_app/lib/ios_style/qingting_api.dart")
        for needle in ["module[\"data\"] as? [String: Any]", "md[\"data\"] as? [[String: Any]]",
                       "link[\"content\"] as? String"] {
            XCTAssertTrue(ios.contains(needle), "iOS 缺字段映射 \(needle)")
        }
        for needle in ["(mod as Map?)?['data'] as Map?", "(md?['data'] as List?)", "link?['content']"] {
            XCTAssertTrue(android.contains(needle), "Android 缺字段映射 \(needle)")
        }
        // 收费章节仍须拦截，不因换接口而绕过付费墙。
        XCTAssertTrue(ios.contains("static func isPaid(_ program: Program)"))
        XCTAssertTrue(android.contains("static bool isPaid(Map<String, dynamic> program)"))
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.6</string>"))
        XCTAssertTrue(plist.contains("<string>115</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.6+64"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
