import XCTest
@testable import tingshu

/// v2.2.5 守卫：启动/回前台不主动弹窗，仅红点引导；用户主动点「检查更新」才弹面板。
/// - iOS ContentView：移除 launchUpdateInfo/launchUpdateDialog，只触发检测写红点
/// - Android app.dart：移除 launchUpdateResult 广播与 showDialog，保留 availableVersion 红点
/// - 「暂不更新」记忆仍在「我的」主动检查面板内生效，红点语义不变
/// - 当前版本 2.2.5 / build 94 / Android 2.2.5+43
final class Build92FeatureTests: XCTestCase {

    // MARK: - v2.2.5：启动/回前台不主动弹窗，只保留红点引导

    func testIOSDoesNotPromptUpdateOnLaunch() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertFalse(src.contains(".alert(\"发现新版本\""),
                       "启动不得用系统 alert 主动弹窗")
        XCTAssertFalse(src.contains("launchUpdateDialog"),
                       "启动不得渲染更新覆盖层——须用户主动进「我的」检查更新")
        XCTAssertFalse(src.contains("launchUpdateInfo"),
                       "不得持有启动弹窗状态")
        XCTAssertTrue(src.contains("_ = await AppUpdate.autoCheckOnLaunch()"),
                      "冷启动仍须触发检测（写红点标记）")
        XCTAssertTrue(src.contains("_ = await AppUpdate.autoCheckOnForeground()"),
                      "回前台仍须触发检测（写红点标记）")
        XCTAssertTrue(src.contains("hasUpdateBadge"),
                      "须保留「我的」Tab 红点引导")
    }

    func testIOSMineScreenStillHasManualCheckAndDialog() throws {
        let src = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(src.contains("检查更新"),
                      "「我的」页须保留检查更新入口")
        XCTAssertTrue(src.contains("updateDialog"),
                      "主动点检查更新后才渲染更新面板")
    }

    func testAndroidDoesNotPromptUpdateOnLaunch() throws {
        let src = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertFalse(src.contains("launchUpdateResult"),
                       "不得写启动弹窗广播——启动不主动弹窗")
        XCTAssertFalse(src.contains("showDialog<void>"),
                       "启动不得主动 showDialog")
        XCTAssertFalse(src.contains("const Text('立即更新')"),
                       "启动弹窗按钮已移除")
        XCTAssertTrue(src.contains("unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch())"),
                      "冷启动仍须触发检测（写红点标记）")
        XCTAssertTrue(src.contains("unawaited(AutoUpdateChecker.instance.autoCheckOnForeground())"),
                      "回前台仍须触发检测（写红点标记）")
        XCTAssertTrue(src.contains("_hasUpdateBadge"),
                      "须保留「我的」Tab 红点引导")
    }

    // MARK: - 版本落点

    func testVersionBumpTo223() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.4.5"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 114"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.5</string>"))
        XCTAssertTrue(plist.contains("<string>114</string>"))
        let pubspec = try Self.repoSource("android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.5+63"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    private static func repoSource(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
}
