import XCTest
@testable import tingshu

/// v2.3.4 守卫（双端同步）：
/// 修复「授权码已过期」误报——网关 403（签名/时间错误）与 401 的两种子类型
/// 被一律翻译成「授权码已过期」，导致用户反复重贴本来就正确的授权码仍失败。
/// 1) 两端 403 不再映射 authExpired，独立 signatureInvalid 文案；
/// 2) 两端 401 按响应体区分 LOGIN_REQUIRED（未送达）/ TOKEN_INVALID（字符错）；
/// 3) 两端 resolve 前用 isExact 拦截存量错版码（旧版 331），回显诊断；
/// 4) 两端音源探测失败重试一次（含喜马拉雅），抖动不误报「不可用」；
/// 5) 版本 2.3.4 / iOS build 101 / Android build 52。
final class Build101FeatureTests: XCTestCase {

    // MARK: - iOS：网关错误细分

    func testIOS403NotAuthExpired() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("case signatureInvalid"),
                      "须有独立 signatureInvalid 分支承接 403")
        XCTAssertTrue(gw.contains("http.statusCode == 403"),
                      "403 必须单独判定，不得落入 authExpired 或 resolveFailed")
        // 旧的错误写法：401 一律 authExpired、403 未处理——不得回退
        XCTAssertFalse(gw.contains("if http.statusCode == 401 { throw GatewayError.authExpired }"),
                       "不得再把所有 401 一律报「授权码已过期」")
    }

    func testIOS401SplitByResponseBody() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("body.contains(\"LOGIN_REQUIRED\")"),
                      "须按响应体区分 LOGIN_REQUIRED（未送达）")
        XCTAssertTrue(gw.contains("GatewayError.authNotSent"),
                      "LOGIN_REQUIRED 映射到 authNotSent")
        XCTAssertTrue(gw.contains("GatewayError.authInvalid"),
                      "TOKEN_INVALID 映射到 authInvalid")
    }

    func testIOSResolveRejectsIncompleteToken() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("guard GatewayTokenStore.isExact(token) else"),
                      "resolve 前须用 isExact 拦截存量错版码")
        XCTAssertTrue(gw.contains("GatewayError.authIncomplete"),
                      "不完整授权码须回显诊断而非报「已过期」")
    }

    func testIOSProbeRetriesUnavailable() throws {
        let mgr = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(mgr.contains("func retryUnavailable(router: SourceRouter)"),
                      "音源探测须对不可用源重试一次")
        XCTAssertTrue(mgr.contains("await model.retryUnavailable"),
                      "首轮探测后须触发重试")
    }

    // MARK: - Android：网关错误细分（对称）

    func testAndroid403NotAuthExpired() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("GatewayException.signatureInvalid"),
                      "Android 须有独立 signatureInvalid 承接 403")
        XCTAssertTrue(gw.contains("if (status == 403)"),
                      "403 必须单独判定")
        XCTAssertFalse(gw.contains("if (status == 401 || status == 403)"),
                       "不得再把 401/403 一律报「授权码已过期」")
    }

    func testAndroid401SplitByResponseBody() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("body.contains('LOGIN_REQUIRED')"),
                      "须按响应体区分 LOGIN_REQUIRED")
        XCTAssertTrue(gw.contains("GatewayException.authNotSent") &&
                      gw.contains("GatewayException.authInvalid"),
                      "两种 401 映射到 authNotSent / authInvalid")
    }

    func testAndroidResolveRejectsIncompleteToken() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("if (!GatewayTokenStore.isExact(token))"),
                      "Android resolve 前须用 isExact 拦截存量错版码")
        XCTAssertTrue(gw.contains("GatewayException.authIncomplete"),
                      "不完整授权码须回显诊断")
    }

    func testAndroidProbeRetriesUnavailable() throws {
        let mgr = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(mgr.contains("for (var attempt = 0; attempt < 2 && !ok; attempt++)"),
                      "Android 音源探测须失败重试一次")
    }

    // MARK: - 版本落点

    func testVersionLanding232() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.3.6"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 105"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.6</string>"))
        XCTAssertTrue(plist.contains("<string>105</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.6+54"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.6'"))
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
