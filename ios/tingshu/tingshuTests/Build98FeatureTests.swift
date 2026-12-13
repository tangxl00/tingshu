import XCTest
@testable import tingshu

/// v2.2.9 守卫（双端同步）：新增独立「授权码」入口。
///
/// 用户诉求：不再只能在「建议反馈」里粘贴长 JWT；新入口直接输入/粘贴，
/// 实时显示识别长度、三段结构、uid 尾号，保存前仍做结构校验 + 网关第一跳验签。
/// 建议反馈与深链入口保持兼容。版本 2.2.9 / iOS build 98 / Android build 47。
final class Build98FeatureTests: XCTestCase {

    // MARK: - iOS：独立入口

    func testIOSDedicatedGatewayTokenEntry() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("NavigationLink(\"授权码\")"),
                      "「我的」页须有独立授权码入口")
        XCTAssertTrue(mine.contains("struct GatewayTokenScreen: View"),
                      "须有独立授权码编辑页")
    }

    func testIOSGatewayTokenLiveValidation() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("GatewayTokenStore.extractJWT(from: draft)"),
                      "新入口须从输入内容提取 JWT")
        XCTAssertTrue(mine.contains("GatewayTokenStore.isWellFormed(jwt)"),
                      "新入口须实时做结构校验")
        XCTAssertTrue(mine.contains("已识别 \\(jwt.count) 字符"),
                      "新入口须实时显示识别字符数")
        XCTAssertTrue(mine.contains("await WuyuGateway().verify(token: jwt)"),
                      "新入口保存前须网关验签")
        XCTAssertTrue(mine.contains("授权码已保存，重启 App 后生效"),
                      "新入口成功文案须保留")
        XCTAssertTrue(mine.contains("Button(\"清除授权码\"")
                      || mine.contains("清除授权码"),
                      "新入口须支持清除已保存授权码")
    }

    func testIOSAuthErrorPointsToDedicatedEntry() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("请在「我的 → 授权码」粘贴授权码"),
                      "未配置提示须指向新入口")
        XCTAssertTrue(gw.contains("请在「我的 → 授权码」重新粘贴"),
                      "过期提示须指向新入口")
    }

    // MARK: - Android：独立入口（对称）

    func testAndroidDedicatedGatewayTokenEntry() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("const Text('授权码')"),
                      "Android「我的」页须有独立授权码入口")
        XCTAssertTrue(mine.contains("class GatewayTokenScreen extends StatefulWidget"),
                      "Android 须有独立授权码编辑页")
    }

    func testAndroidGatewayTokenLiveValidation() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("GatewayTokenStore.extractJWT(_controller.text)"),
                      "Android 新入口须从输入框提取 JWT")
        XCTAssertTrue(mine.contains("GatewayTokenStore.isWellFormed(_jwt)"),
                      "Android 新入口须实时做结构校验")
        XCTAssertTrue(mine.contains("已识别 ${_jwt.length} 字符"),
                      "Android 新入口须实时显示字符数")
        XCTAssertTrue(mine.contains("WuyuGateway().verify(jwt)"),
                      "Android 新入口保存前须网关验签")
        XCTAssertTrue(mine.contains("TokenVerifyResult.valid"),
                      "Android 须只在验签通过时保存")
        XCTAssertTrue(mine.contains("授权码已清除"),
                      "Android 新入口须支持清除已保存授权码")
    }

    func testAndroidAuthErrorPointsToDedicatedEntry() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("请在「我的 → 授权码」粘贴授权码"),
                      "Android 未配置提示须指向新入口")
        XCTAssertTrue(gw.contains("请在「我的 → 授权码」重新粘贴"),
                      "Android 过期提示须指向新入口")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.2.9</string>"))
        XCTAssertTrue(plist.contains("<string>98</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.2.9+47"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.2.9'"))
        let readme = try Self.source("../../README.md")
        XCTAssertTrue(readme.contains("当前版本：**v2.2.9**（iOS 2.2.9 build 98 / Android 2.2.9+47）。"))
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
