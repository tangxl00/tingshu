import XCTest
@testable import tingshu

/// 授权码守卫（双端同步）。
/// v2.3.4 曾把提交/深链改为「验签通过才落库」，但验签依赖固定章节
/// section=29506622，该章节失效返回 403 → verify 判 unknown → 拒绝保存，
/// 连正确码都存不进去（播放报「尚未设置授权码」）。
/// v2.3.4 修正为：isExact 本地强校验通过即保存，验签不阻断；
/// 坏码仍由网关 401 TOKEN_INVALID 自动清除兜底。
/// 1) 提交 isExact 通过即保存，不再依赖验签（防 v2.3.4 回归）；
/// 2) 深链同样 isExact 通过即保存，无验签门禁；
/// 3) 网关明确判定 token 无效时清除本地坏码 + 文案指向「复制时字符损坏」；
/// 4) 版本落点由当版守卫核验。
final class Build102FeatureTests: XCTestCase {

    // MARK: - Android：提交 isExact 通过即保存（验签不阻断）

    func testAndroidSubmitSavesWithoutVerifyGate() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("if (!GatewayTokenStore.isExact(jwt))"),
                      "提交仍须先过本地 isExact 强校验")
        XCTAssertTrue(mine.contains("await GatewayTokenStore.save(jwt)"),
                      "isExact 通过即保存")
        // v2.3.4 回归：验签门禁。不得再用 verify 结果决定是否落库。
        XCTAssertFalse(mine.contains("if (result == TokenVerifyResult.valid)"),
                       "不得再以验签 valid 作为保存门禁")
        XCTAssertFalse(mine.contains("暂时无法连接验证服务器，请检查网络后重新提交（未保存）"),
                       "不得再出现验签失败拒绝保存的文案")
        XCTAssertTrue(mine.contains("本地强校验通过即保存，验签不阻断"),
                      "须注明验签不阻断")
    }

    // MARK: - iOS：提交 isExact 通过即保存（验签不阻断）

    func testIOSSubmitSavesWithoutVerifyGate() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("guard GatewayTokenStore.isExact(jwt) else"),
                      "提交仍须先过本地 isExact 强校验")
        XCTAssertTrue(mine.contains("GatewayTokenStore.save(jwt)"),
                      "isExact 通过即保存")
        XCTAssertFalse(mine.contains("case .unknown:"),
                       "不得再有验签结果分支门禁")
        XCTAssertFalse(mine.contains("（未保存）"),
                       "不得再出现验签失败拒绝保存的文案")
        XCTAssertTrue(mine.contains("本地强校验通过即保存，验签不阻断"),
                      "须注明验签不阻断")
    }

    // MARK: - Android：深链 isExact 即保存（无验签门禁）

    func testAndroidDeeplinkSavesWithoutVerify() throws {
        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("if (GatewayTokenStore.isExact(deepLinkToken))"),
                      "深链 token 须过 isExact 本地强校验")
        XCTAssertFalse(app.contains("await WuyuGateway().verify(deepLinkToken)"),
                       "深链不得再依赖验签")
    }

    // MARK: - iOS：深链 isExact 即保存（无验签门禁）

    func testIOSDeeplinkSavesWithoutVerify() throws {
        let content = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(content.contains("GatewayTokenStore.isExact(jwt)"),
                      "深链 token 须过 isExact 本地强校验")
        XCTAssertFalse(content.contains("await WuyuGateway().verify(token: jwt)"),
                       "深链不得再依赖验签")
    }

    // MARK: - Android：坏码清除标记

    func testAndroidInvalidateTokenFlag() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("final bool invalidateToken"),
                      "须有 invalidateToken 标记区分坏码/未送达")
        XCTAssertTrue(gw.contains("if (e.invalidateToken)"),
                      "resolve 须按标记清除坏码")
        XCTAssertTrue(gw.contains("await GatewayTokenStore.clear()"),
                      "坏码须被清除")
        XCTAssertTrue(gw.contains("可能复制时字符有误或损坏"),
                      "文案须指向复制损坏")
    }

    // MARK: - iOS：坏码清除标记

    func testIOSInvalidateTokenFlag() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("var invalidatesToken: Bool"),
                      "须有 invalidatesToken 标记区分坏码/未送达")
        XCTAssertTrue(gw.contains("if err.invalidatesToken"),
                      "resolve 须按标记清除坏码")
        XCTAssertTrue(gw.contains("GatewayTokenStore.clear()"),
                      "坏码须被清除")
        XCTAssertTrue(gw.contains("可能复制时字符有误或损坏"),
                      "文案须指向复制损坏")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.5"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 114"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.5</string>"))
        XCTAssertTrue(plist.contains("<string>114</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.5+63"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.4.5'"))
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
