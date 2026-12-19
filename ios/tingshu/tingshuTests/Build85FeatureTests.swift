import XCTest
@testable import tingshu

/// v2.1.8 守卫：修复蜻蜓FM 书籍章节只显示 30 章。
/// 根因：章节接口 webapi.qtfm.cn/.../programs 每页固定返回 30 条，
/// 旧 chapters() 只请求 page_index=1，431 集专辑仅显示前 30 章。
/// 修复：适配器层按 total 循环翻页拉全量，双端对等；UI/Router 无需改动。
/// 同时锁定 PlaybackManager.swift 为 LF 行尾——v2.1.7 曾因 CRLF 触发
/// Xcode 26 源码守卫测试批量失败，导致 v2.1.7 无法发版。
/// 版本号 2.1.8 / build 86 / Android build 35。
final class Build85FeatureTests: XCTestCase {

    // MARK: - iOS 章节全量分页

    func testIOSChaptersFetchesAllPages() throws {
        let src = try Self.iosSource("tingshu/Services/QingtingAdapter.swift")
        XCTAssertTrue(src.contains("static let chaptersPageSize = 30"),
                      "须声明站点每页 30 条的常量")
        XCTAssertTrue(src.contains("static let chaptersMaxPages = 100"),
                      "须有防御性最大页数上限，防止 total 异常时无限请求")
        XCTAssertTrue(src.contains("static func chaptersPage("),
                      "须保留单页原语 chaptersPage 供全量分页与测试使用")
        XCTAssertTrue(src.contains("page_index=\\(page)"),
                      "单页原语须按 page 参数请求")
        XCTAssertTrue(src.contains("while page <= chaptersMaxPages"),
                      "chapters() 须循环翻页，不能只取第 1 页")
        XCTAssertTrue(src.contains("if all.count >= total { break }"),
                      "须依据站点 total 判定拉全后终止")
        XCTAssertTrue(src.contains("all.append(contentsOf: batch)"),
                      "每页结果须累加进全量列表")
    }

    // MARK: - Android 章节全量分页（双端对等）

    func testAndroidChaptersFetchesAllPages() throws {
        let src = try Self.androidSource("lib/ios_style/qingting_api.dart")
        XCTAssertTrue(src.contains("static const int chaptersPageSize = 30"),
                      "Android 须声明站点每页 30 条的常量")
        XCTAssertTrue(src.contains("static const int chaptersMaxPages = 100"),
                      "Android 须有防御性最大页数上限")
        XCTAssertTrue(src.contains("Future<Map<String, dynamic>> chaptersPage("),
                      "Android 须保留单页原语 chaptersPage")
        XCTAssertTrue(src.contains("while (page <= chaptersMaxPages)"),
                      "Android chapters() 须循环翻页")
        XCTAssertTrue(src.contains("if (all.length >= total) break;"),
                      "Android 须依据站点 total 判定拉全后终止")
        XCTAssertTrue(src.contains("index: all.length"),
                      "章节 index 须跨页连续，不能每页从 0 重编")
    }

    // MARK: - CRLF 回归守卫（v2.1.7 CI 失败根因）

    func testPlaybackManagerUsesLFForGuardTests() throws {
        let data = try Data(contentsOf: Self.iosRoot.appendingPathComponent("tingshu/Playback/PlaybackManager.swift"))
        XCTAssertEqual(data.contains(0x0D), false,
                       "PlaybackManager.swift 必须为 LF 行尾：v2.1.7 因 CRLF 导致 Xcode 26 源码守卫测试批量失败")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let plist = try Self.iosSource("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.7</string>"))
        XCTAssertTrue(plist.contains("<string>116</string>"))
        let pubspec = try Self.androidSource("pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.7+65"))
    }

    // MARK: - Helper

    private static var iosRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // ios/tingshu
    }

    private static var androidRoot: URL {
        iosRoot
            .deletingLastPathComponent()   // ios
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("android_app")
    }

    private static func iosSource(_ rel: String) throws -> String {
        try String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)
    }

    private static func androidSource(_ rel: String) throws -> String {
        try String(contentsOf: androidRoot.appendingPathComponent(rel), encoding: .utf8)
    }
}
