import XCTest
@testable import tingshu

/// v2.4.9 守卫：移除失效镜像 ghfast.top（双端 DownloadMirrors 同源）。
/// 首选必须是实测可用的 gh-proxy.com；ghfast.top 只允许作为「已移除」反向断言出现。
final class Build249FeatureTests: XCTestCase {
    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testGhfastRemovedFromBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/AppUpdate.swift")
        let android = try Self.source("../../android_app/lib/services/app_update.dart")
        XCTAssertFalse(ios.contains("https://ghfast.top/"),
                       "iOS 镜像列表不得包含失效的 ghfast.top")
        XCTAssertFalse(android.contains("https://ghfast.top/"),
                       "Android 镜像列表不得包含失效的 ghfast.top")
    }

    func testFirstMirrorIsGhProxyBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/AppUpdate.swift")
        let android = try Self.source("../../android_app/lib/services/app_update.dart")
        XCTAssertTrue(ios.contains("\"https://gh-proxy.com/\""))
        XCTAssertTrue(android.contains("'https://gh-proxy.com/'"))
        // 首选必须是 gh-proxy.com（prefixes 数组首项）。
        // 与 Android 守卫一致：按完整声明（含 `= [`）定位数组字面量，
        // 避免 iOS 的 `[String]` 泛型标注让 `]` 提前截断。
        let iosPrefixes = ios.components(separatedBy: "static let prefixes: [String] = [").last ?? ""
        let andPrefixes = android.components(separatedBy: "static const List<String> prefixes = <String>[").last ?? ""
        let iosFirst = iosPrefixes.components(separatedBy: "]").first ?? ""
        let andFirst = andPrefixes.components(separatedBy: "]").first ?? ""
        XCTAssertTrue(iosFirst.contains("https://gh-proxy.com/"))
        XCTAssertTrue(andFirst.contains("https://gh-proxy.com/"))
    }

    func testMirrorCandidatesHaveDirectFallback() throws {
        let raw = "https://github.com/tangxl00/tingshu/releases/download/v2.4.9/app.apk"
        let c = DownloadMirrors.candidates(for: raw)
        XCTAssertEqual(c.count, 3, "2 个镜像 + 1 个原直链")
        XCTAssertEqual(c.last, raw, "最后必须是原直链兜底")
    }

    func testVersionLanding249() throws {
        let yml = try Self.source("../../ios/tingshu/project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.5.1"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 120"))
        let plist = try Self.source("../../ios/tingshu/tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.5.1</string>"))
        XCTAssertTrue(plist.contains("<string>120</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.5.1+69"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.5.1'"))
    }
}
