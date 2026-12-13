import XCTest
@testable import tingshu

/// v2.3.3 守卫（双端同步）：
/// 根治「长度结构全对、但单字符损坏的授权码」问题。实测证据：签名段第 3 字符
/// 由 r 误写成 z 的错码（cmzfsTgj）能通过 isExact/isWellFormed 全部本地校验，
/// 但网关返回 401 TOKEN_INVALID；改回 r（cmrfsTgj）立刻 302 成功。
/// 1) 提交验签 unknown（网络不可达）时不再兜底保存——未经网关确认的码一律不落库；
/// 2) 深链 settoken token 必须验签通过（valid）才保存；
/// 3) 网关明确判定 token 无效时清除本地坏码 + 文案指向「复制时字符损坏」；
/// 4) 版本 2.3.3 / iOS build 102 / Android build 51。
final class Build102FeatureTests: XCTestCase {

    // MARK: - Android：提交验签 unknown 不兜底保存

    func testAndroidSubmitUnknownDoesNotSave() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("只有网关验签通过（302/200）才落库"),
                      "须注明验签通过才落库")
        // 旧的错误写法：unknown && isWellFormed 时直接 save——不得回退
        XCTAssertFalse(mine.contains("result == TokenVerifyResult.unknown &&\n                            GatewayTokenStore.isWellFormed(jwt)"),
                       "unknown 时不得再用 isWellFormed 兜底保存错码")
        XCTAssertTrue(mine.contains("暂时无法连接验证服务器，请检查网络后重新提交（未保存）"),
                      "unknown 须明确提示未保存")
    }

    // MARK: - iOS：提交验签 unknown 不兜底保存

    func testIOSSubmitUnknownDoesNotSave() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("只有网关验签通过（302/200）才落库"),
                      "须注明验签通过才落库")
        // case .unknown 分支内不得再调用 isWellFormed 兜底 save
        guard let unknownRange = mine.range(of: "case .unknown:") else {
            XCTFail("MineScreen 缺少 case .unknown 分支")
            return
        }
        let after = String(mine[unknownRange.lowerBound...])
        XCTAssertFalse(after.contains("isWellFormed(jwt)"),
                       "unknown 分支内不得再用 isWellFormed 兜底保存")
        XCTAssertTrue(mine.contains("无法连接验证服务器，请检查网络后重新提交（未保存）"),
                      "unknown 须明确提示未保存")
    }

    // MARK: - Android：深链验签

    func testAndroidDeeplinkRequiresVerify() throws {
        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("final result = await WuyuGateway().verify(deepLinkToken)"),
                      "深链 token 须经网关验签")
        XCTAssertTrue(app.contains("if (result == TokenVerifyResult.valid)"),
                      "深链仅 valid 才保存")
    }

    // MARK: - iOS：深链验签

    func testIOSDeeplinkRequiresVerify() throws {
        let content = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(content.contains("let result = await WuyuGateway().verify(token: jwt)"),
                      "深链 token 须经网关验签")
        XCTAssertTrue(content.contains("if case .valid = result"),
                      "深链仅 valid 才保存")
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
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.3.3"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 102"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.3</string>"))
        XCTAssertTrue(plist.contains("<string>102</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.3+51"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.3'"))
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
