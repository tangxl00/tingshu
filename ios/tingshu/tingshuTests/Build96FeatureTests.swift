import XCTest
@testable import tingshu

/// v2.2.7 守卫：修复「授权码配了但 VIP 仍播不了，且只看到误导性提示」。
///
/// 根因两条：
/// 1. PlaybackRepository 用 `try?` 吞掉网关的「无授权码/授权码过期」，
///    与「站点真收费」一起回落成 PaidError，用户无从判断；
/// 2. PlaybackManager loader 只特判蜻蜓 PaidError，喜马 PaidError 掉进
///    通用 catch 被 AVPlayer 改写成 AVFoundationErrorDomain -11800
///    （真机截图「Operation could not be completed」）。
///
/// 修复：两端网关鉴权错误透传 UI；loader 同时特判喜马 PaidError 与 GatewayError。
/// 版本 2.2.7 / iOS build 96 / Android build 45。
final class Build96FeatureTests: XCTestCase {

    // MARK: - iOS：错误透传

    func testIOSGatewayAuthErrorNotSwallowed() throws {
        let repo = try Self.source("tingshu/Services/PlaybackRepository.swift")
        XCTAssertTrue(repo.contains("catch let gw as GatewayError"),
                      "网关错误须显式捕获，不得再用 try? 吞掉")
        // 两个音源分支都要透传，且都保留 resolveFailed→付费提示的旧行为
        let occurrences = repo.components(separatedBy: "catch let gw as GatewayError").count - 1
        XCTAssertGreaterThanOrEqual(occurrences, 2,
                                    "蜻蜓与喜马两条付费分支都要透传 GatewayError")
        XCTAssertTrue(repo.contains("case .resolveFailed:"),
                      "解析失败仍回落付费提示，保持站点真收费的旧行为")
    }

    func testIOSLoaderCatchesXimalayaPaidError() throws {
        let pm = try Self.source("tingshu/Playback/PlaybackManager.swift")
        XCTAssertTrue(pm.contains("catch let paid as XimalayaAdapter.PaidError"),
                      "loader 须特判喜马 PaidError，否则 -11800 覆盖人话提示")
        XCTAssertTrue(pm.contains("catch let gw as GatewayError"),
                      "loader 须特判 GatewayError，授权错误不能交给 AVPlayer")
    }

    func testIOSDescribePlaybackErrorShowsGatewayMessage() throws {
        let pm = try Self.source("tingshu/Playback/PlaybackManager.swift")
        guard let start = pm.range(of: "static func describePlaybackError") else {
            return XCTFail("describePlaybackError 缺失")
        }
        let snippet = String(pm[start.lowerBound...].prefix(400))
        XCTAssertTrue(snippet.contains("if let gw = error as? GatewayError"),
                      "错误文案须优先显示网关人话提示")
        XCTAssertTrue(snippet.contains("gw.localizedDescription"),
                      "须原样透传网关授权提示")
    }

    // MARK: - Android：错误透传

    func testAndroidGatewayAuthErrorRethrown() throws {
        let router = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(router.contains("on GatewayException catch"),
                      "Android 须捕获网关异常")
        XCTAssertTrue(router.contains("if (e.isAuthError) rethrow"),
                      "鉴权类错误须透传 UI，不得静默回落付费提示")
    }

    func testAndroidGatewayExceptionHasAuthFlag() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("final bool isAuthError"),
                      "GatewayException 须带鉴权错误标记")
        XCTAssertTrue(gw.contains("isAuthError: true"),
                      "noToken/authExpired 须标记为鉴权错误")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.8</string>"))
        XCTAssertTrue(plist.contains("<string>107</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.8+56"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.8'"))
    }

    // MARK: - 工具

    private static func source(_ rel: String) throws -> String {
        let testDir = (#filePath as NSString).deletingLastPathComponent
        let projectDir = (testDir as NSString).deletingLastPathComponent
        let path = projectDir + "/" + rel
        guard FileManager.default.fileExists(atPath: path) else {
            XCTFail("\(rel) 不存在：\(path)")
            throw NSError(domain: "TestSourceMissing", code: 1)
        }
        return try String(contentsOfFile: path, encoding: .utf8)
    }
}
