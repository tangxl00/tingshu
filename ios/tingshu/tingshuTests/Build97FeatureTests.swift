import XCTest
@testable import tingshu

/// v2.2.8 守卫（双端同步）：修复「授权码提示已保存却仍报过期」与「建议反馈点击热区」。
///
/// 根因：反馈框提交时只做三段式正则提取（少/多一个字符仍匹配），无验签，
/// 把无效 token 存进去 → 播放时网关 401 → 用户只看到「授权码已过期」。
/// 修复：提交时结构校验 + 网关第一跳验签；401 TOKEN_INVALID 与 LOGIN_REQUIRED 分流；
/// 无效不保存；iOS 反馈入口 Spacer 加 contentShape 让整行可点。
/// 版本 2.2.8 / iOS build 97 / Android build 46。
final class Build97FeatureTests: XCTestCase {

    // MARK: - iOS：提交时验签

    func testIOSGatewayVerifyMethod() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("func verify(token: String) async -> TokenVerifyResult"),
                      "网关须提供即时验签方法")
        XCTAssertTrue(gw.contains("static func isWellFormed(_ jwt: String) -> Bool"),
                      "须有 JWT 结构校验拦截截断 token")
    }

    func testIOSTwoKindsOf401Distinguished() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("LOGIN_REQUIRED") && gw.contains("authNotSent"),
                      "须区分 LOGIN_REQUIRED（未送达）与 TOKEN_INVALID（字符错误）")
        XCTAssertTrue(gw.contains("case authNotSent"),
                      "TokenVerifyResult 须含 authNotSent 分支")
    }

    func testIOSSubmitRejectsInvalidToken() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        // v2.3.4：提交改为 isExact 本地强校验通过即保存，验签不再阻断。
        // v2.2.8 的「提交先验签再保存」门禁已移除（验签依赖固定章节会误拒正确码）。
        XCTAssertTrue(mine.contains("guard GatewayTokenStore.isExact(jwt) else"),
                      "提交须先过 isExact 本地强校验")
        XCTAssertFalse(mine.contains("await WuyuGateway().verify(token: jwt)"),
                       "提交不得再以验签为门禁（v2.3.4）")
        // 成功路径文案必须保留（兼容 Build95 守卫）
        XCTAssertTrue(mine.contains("授权码已保存，重启 App 后生效"),
                      "成功路径提示须保留")
    }

    func testIOSFeedbackRowContentShape() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        // 精确定位入口 Label（"建议反馈" 在文件注释/alert 标题里也出现，不能取第一个）
        guard let idx = mine.range(of: "Label(\"建议反馈\"") else {
            return XCTFail("建议反馈入口 Label 缺失")
        }
        let snippet = String(mine[idx.lowerBound...].prefix(600))
        XCTAssertTrue(snippet.contains("contentShape(Rectangle())"),
                      "反馈入口整行须可点，Spacer 空白区不能漏点")
    }

    // MARK: - Android：提交时验签（对称）

    func testAndroidGatewayVerifyMethod() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("Future<TokenVerifyResult> verify(String token)"),
                      "Android 网关须提供即时验签方法")
        XCTAssertTrue(gw.contains("static bool isWellFormed(String jwt)"),
                      "Android 须有 JWT 结构校验")
        XCTAssertTrue(gw.contains("TokenVerifyResult.authNotSent"),
                      "Android 须区分两种 401")
    }

    func testAndroidSubmitRejectsInvalidToken() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        // v2.3.4：提交改为 isExact 本地强校验通过即保存，验签不再阻断。
        XCTAssertTrue(mine.contains("if (!GatewayTokenStore.isExact(jwt))"),
                      "提交须先过 isExact 本地强校验")
        XCTAssertFalse(mine.contains("WuyuGateway().verify(jwt)"),
                       "Android 提交不得再以验签为门禁（v2.3.4）")
        XCTAssertFalse(mine.contains("TokenVerifyResult.valid"),
                       "不得再以验签 valid 作为保存条件")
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
