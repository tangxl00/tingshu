import XCTest
@testable import tingshu

/// v2.3.4 守卫（双端同步）：修复 v2.3.3 引入的「授权码存不进去」回归。
/// 根因：v2.3.3 把提交/深链改为「网关验签通过才落库」，验签依赖固定章节
/// section=29506622；该章节失效后返回 403 → verify 判 unknown → 拒绝保存，
/// 连完全正确的授权码都存不进去，播放时报「尚未设置授权码」。
/// 修正：isExact 本地强校验通过即保存，验签不阻断；坏码仍由播放时
/// 401 TOKEN_INVALID 自动清除兜底。
final class Build103FeatureTests: XCTestCase {

    // MARK: - Android：提交不依赖验签门禁

    func testAndroidSubmitNoVerifyGate() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("if (!GatewayTokenStore.isExact(jwt))"),
                      "提交须先过本地 isExact 强校验")
        XCTAssertTrue(mine.contains("await GatewayTokenStore.save(jwt)"),
                      "isExact 通过即保存")
        XCTAssertFalse(mine.contains("final result = await WuyuGateway().verify(jwt)"),
                       "提交不得再调用验签作为门禁（v2.3.3 回归）")
        XCTAssertFalse(mine.contains("TokenVerifyResult.valid"),
                       "不得再以验签 valid 作为保存条件")
    }

    // MARK: - iOS：提交不依赖验签门禁

    func testIOSSubmitNoVerifyGate() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("guard GatewayTokenStore.isExact(jwt) else"),
                      "提交须先过本地 isExact 强校验")
        XCTAssertTrue(mine.contains("GatewayTokenStore.save(jwt)"),
                      "isExact 通过即保存")
        XCTAssertFalse(mine.contains("await WuyuGateway().verify(token: jwt)"),
                       "提交不得再调用验签作为门禁（v2.3.3 回归）")
        XCTAssertFalse(mine.contains("case .unknown:"),
                       "不得再有验签结果分支")
    }

    // MARK: - Android：深链无验签门禁

    func testAndroidDeeplinkNoVerifyGate() throws {
        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("if (GatewayTokenStore.isExact(deepLinkToken))"),
                      "深链须过 isExact 本地强校验")
        XCTAssertFalse(app.contains("WuyuGateway().verify(deepLinkToken)"),
                       "深链不得再依赖验签")
    }

    // MARK: - iOS：深链无验签门禁

    func testIOSDeeplinkNoVerifyGate() throws {
        let content = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(content.contains("GatewayTokenStore.isExact(jwt)"),
                      "深链须过 isExact 本地强校验")
        XCTAssertFalse(content.contains("WuyuGateway().verify(token: jwt)"),
                       "深链不得再依赖验签")
    }

    // MARK: - 坏码自动清除兜底仍在（v2.3.3 遗产，保留）

    func testBadTokenAutoClearStillPresent() throws {
        let android = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(android.contains("if (e.invalidateToken)"),
                      "Android 仍须按标记清除坏码")
        let ios = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(ios.contains("if err.invalidatesToken"),
                      "iOS 仍须按标记清除坏码")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.7"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 116"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.7</string>"))
        XCTAssertTrue(plist.contains("<string>116</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.7+65"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.7'"))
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
