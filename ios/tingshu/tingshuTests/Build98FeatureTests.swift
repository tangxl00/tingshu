import XCTest
@testable import tingshu

/// v2.3.0 守卫（双端同步）：
/// 1) 撤销 v2.2.9 独立授权码入口，授权码回归「建议反馈」粘贴；
/// 2) 严格长度校验（332 字符 + 三段 36/251/43），拒绝 331 错版；
/// 3) 更新红点改用 iOS 17 原生 .badge（旧 overlay 写法被 UITabBar 裁剪）。
/// 版本 2.3.4 / iOS build 101 / Android build 52。
final class Build98FeatureTests: XCTestCase {

    // MARK: - iOS：撤销独立入口，回归建议反馈

    func testIOSDedicatedEntryRemoved() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertFalse(mine.contains("NavigationLink(\"授权码\")"),
                       "不再保留独立授权码入口")
        XCTAssertFalse(mine.contains("struct GatewayTokenScreen: View"),
                       "不再保留独立授权码编辑页")
        XCTAssertTrue(mine.contains("Section(\"反馈\")"),
                      "授权码须回归「建议反馈」入口")
    }

    func testIOSAuthErrorPointsToFeedback() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("请在「我的 → 建议反馈」粘贴授权码"),
                      "未配置提示须指向建议反馈")
        XCTAssertTrue(gw.contains("请在「我的 → 建议反馈」重新粘贴"),
                      "过期提示须指向建议反馈")
        XCTAssertFalse(gw.contains("请在「我的 → 授权码」"),
                       "不得再指向已删除的独立入口")
    }

    // MARK: - iOS：严格长度校验

    func testIOSStrictTokenCheck() throws {
        let gw = try Self.source("tingshu/Services/WuyuGateway.swift")
        XCTAssertTrue(gw.contains("static func isExact(_ jwt: String) -> Bool"),
                      "须有严格长度校验函数")
        XCTAssertTrue(gw.contains("jwt.count == 332"),
                      "严格校验须断言 332 字符")
        XCTAssertTrue(gw.contains("parts[0].count == 36 && parts[1].count == 251 && parts[2].count == 43"),
                      "严格校验须断言三段 36/251/43")
        XCTAssertTrue(gw.contains("static func diagnostic(_ jwt: String) -> String"),
                      "须有诊断文案函数回显实际字符数/三段长度")
    }

    func testIOSFeedbackLiveDiagnosticAndGuard() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("GatewayTokenStore.isExact(jwt)"),
                      "提交前须用严格校验拦截")
        XCTAssertTrue(mine.contains("GatewayTokenStore.diagnostic(jwt)"),
                      "拦截提示须回显诊断信息")
        XCTAssertTrue(mine.contains("private var tokenDiagnostic: String?"),
                      "反馈框须实时显示诊断")
    }

    // MARK: - iOS：更新红点用原生 badge

    func testIOSUpdateBadgeUsesNativeBadge() throws {
        let cv = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(cv.contains(".badge(hasUpdateBadge ? 1 : 0)"),
                      "更新红点须用 iOS 17 原生 .badge")
        XCTAssertFalse(cv.contains(".offset(x: 5, y: -4)"),
                       "不得保留被裁剪的 overlay 红点写法")
    }

    // MARK: - Android：撤销独立入口 + 严格校验（对称）

    func testAndroidDedicatedEntryRemoved() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertFalse(mine.contains("class GatewayTokenScreen extends StatefulWidget"),
                       "Android 不再保留独立授权码编辑页")
        XCTAssertTrue(mine.contains("const Text('建议反馈')"),
                      "授权码须回归建议反馈入口")
    }

    func testAndroidStrictTokenCheck() throws {
        let gw = try Self.source("../../android_app/lib/services/wuyu_gateway.dart")
        XCTAssertTrue(gw.contains("static bool isExact(String jwt)"),
                      "Android 须有严格长度校验")
        XCTAssertTrue(gw.contains("jwt.length != 332"),
                      "严格校验须断言 332 字符")
        XCTAssertTrue(gw.contains("parts[0].length == 36 && parts[1].length == 251 && parts[2].length == 43"),
                      "严格校验须断言三段 36/251/43")
        XCTAssertTrue(gw.contains("请在「我的 → 建议反馈」粘贴授权码"),
                      "Android 提示须指向建议反馈")
    }

    func testAndroidFeedbackLiveDiagnosticAndGuard() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("GatewayTokenStore.isExact(jwt)"),
                      "Android 提交前须严格校验拦截")
        XCTAssertTrue(mine.contains("GatewayTokenStore.diagnostic(jwt)"),
                      "Android 拦截提示须回显诊断")
        XCTAssertTrue(mine.contains("onChanged: (_) => setDialogState(() {})"),
                      "Android 反馈框须实时刷新诊断")
    }

    // MARK: - 版本落点

    func testVersionLanding() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.7</string>"))
        XCTAssertTrue(plist.contains("<string>106</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.7+55"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.7'"))
        // v2.3.4 起 README 不再参与版本同步（用户要求），故不再断言 README 版本文案。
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
