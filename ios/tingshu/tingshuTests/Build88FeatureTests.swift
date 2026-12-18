import XCTest
@testable import tingshu

/// v2.1.10 守卫：发现页 bad URL 英文原文透出且不重试的修复（双端对称）。
/// - iOS：DiscoverViewModel.describe 映射 .badURL 为中文；isTransientLoadFailure 纳入 .badURL
/// - Android：discover_screen 的 _retryable 识别 bad url；_load catch 做中文映射
/// - 版本号 2.1.10 / build 88 / Android build 37
final class Build88FeatureTests: XCTestCase {

    // MARK: - iOS 源码守卫

    func testIOSMapsBadURLToChinese() throws {
        let src = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(src.contains("urlError.code == .badURL"),
                      "describe 须识别 URLError.badURL")
        XCTAssertTrue(src.contains("return \"网络异常，请重试或切换网络\""),
                      "badURL 须映射为中文提示，不再透出英文 bad URL")
    }

    func testIOSRetriesBadURL() throws {
        let src = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        let transient = src.components(separatedBy: "private static func isTransientLoadFailure").last ?? ""
        let head = String(transient.prefix(500))
        XCTAssertTrue(head.contains("urlError.code == .badURL { return true }"),
                      "badURL 须纳入应用层瞬时故障重试")
    }

    func testIOSDoesNotWidenTransportRetrySet() throws {
        let src = try Self.source("tingshu/Network/APIClient.swift")
        let set = src.components(separatedBy: "static let connectionErrorCodes").last ?? ""
        let head = String(set.prefix(400))
        XCTAssertFalse(head.contains(".badURL"),
                       "传输层重试集合不得加入 badURL（RetryAndPinningTests 有断言禁止）")
    }

    // MARK: - Android 源码守卫（双端对称）

    func testAndroidRetryableCoversBadURL() throws {
        let src = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(src.contains("text.contains('bad url')"),
                      "安卓自动重试须覆盖 bad URL")
        XCTAssertTrue(src.contains("text.contains('badurl')"),
                      "安卓自动重试须覆盖 badurl 变体")
    }

    func testAndroidMapsBadURLToChinese() throws {
        let src = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        XCTAssertTrue(src.contains("'网络异常，请重试或切换网络'"),
                      "安卓 bad URL 须映射为中文提示")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.5</string>"))
        XCTAssertTrue(plist.contains("<string>114</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.5+63"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
}
