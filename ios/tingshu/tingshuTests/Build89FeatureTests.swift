import XCTest
@testable import tingshu

/// v2.2.0 守卫：听友FM 主域迁移 tingyou.fm -> tingyoufm.com（双端对称）。
/// - 根因：站点主域迁移后旧域下线，双端写死旧域导致音源整体不可用；
///   iOS 白名单 fail-closed 会拦截未登记新域；Android play 接口缺 timezone 头返回 404。
/// - 守卫三件事：端点一致、白名单覆盖新 API/音频域、Android 必需请求头齐全。
final class Build89FeatureTests: XCTestCase {

    // MARK: - iOS 源码守卫

    func testIOSUsesNewApiDomain() throws {
        let src = try Self.source("tingshu/Network/APIClient.swift")
        XCTAssertTrue(src.contains("https://tingyoufm.com/listening-api/"),
                      "iOS API 主域须切至 tingyoufm.com")
    }

    func testIOSAllowlistCoversNewApiAndAudioDomains() throws {
        let src = try Self.source("tingshu/Network/CertificatePinning.swift")
        let list = src.components(separatedBy: "static let suffixDomains").last ?? ""
        let head = String(list.prefix(700))
        XCTAssertTrue(head.contains("\"tingyoufm.com\""),
                      "白名单须放行新 API 主域 tingyoufm.com")
        XCTAssertTrue(head.contains("\"fdhtbz.cn\""),
                      "白名单须放行新音频直链域 fdhtbz.cn（fmfm.fdhtbz.cn）")
    }

    // MARK: - Android 源码守卫（双端对称）

    func testAndroidUsesNewApiDomain() throws {
        let src = try Self.source("../../android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(src.contains("https://tingyoufm.com/listening-api/"),
                      "Android API 主域须切至 tingyoufm.com")
    }

    func testAndroidSendsTimezoneHeader() throws {
        let src = try Self.source("../../android_app/lib/ios_style/tingyou_api.dart")
        XCTAssertTrue(src.contains("'x-listening-timezone': 'Asia/Shanghai'"),
                      "Android 须带 x-listening-timezone 头，否则新域 play 返回 404")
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
