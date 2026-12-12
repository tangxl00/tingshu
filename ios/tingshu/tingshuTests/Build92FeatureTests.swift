import XCTest
@testable import tingshu

/// v2.2.3 守卫：启动/回前台自动检测弹窗对齐「读书」三按钮形式（双端对称）。
/// - iOS ContentView：系统 .alert 升级为自定义覆盖层 launchUpdateDialog
/// - 三按钮：立即更新（镜像优先）/ GitHub 备用直链 / 暂不更新
/// - Android app.dart：AlertDialog 由「稍后/立即更新」升级为三按钮
/// - 「暂不更新」记忆（updateDismissedVersion）语义不变，红点仍保留
/// - 版本号 2.2.3 / build 92 / Android build 41
final class Build92FeatureTests: XCTestCase {

    // MARK: - iOS 启动弹窗三按钮

    func testIOSLaunchUpdateDialogIsReadingStyleThreeButtons() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        // 系统旧 alert 已移除，改为自定义覆盖层
        XCTAssertFalse(src.contains(".alert(\"发现新版本\""),
                       "启动弹窗不得再用系统两按钮 alert")
        XCTAssertTrue(src.contains("launchUpdateInfo"),
                      "须持有启动检测结果驱动弹窗")
        XCTAssertTrue(src.contains("launchUpdateDialog(info)"),
                      "须渲染读书式三按钮覆盖层")
        XCTAssertTrue(src.contains("Text(info.versionLine)"),
                      "弹窗须显示版本对比行（当前 → 最新 · 日期）")
        XCTAssertTrue(src.contains("Text(info.changelog.isEmpty"),
                      "弹窗须展示更新说明")
        // 三按钮
        XCTAssertTrue(src.contains("\"立即更新 · v\\(info.displayVersion)\""),
                      "须有立即更新主按钮")
        XCTAssertTrue(src.contains("Text(\"GitHub 备用直链\")"),
                      "须有 GitHub 备用直链按钮")
        XCTAssertTrue(src.contains("Text(\"暂不更新\")"),
                      "须有暂不更新按钮")
        // 下载源（镜像 + 原直链）
        XCTAssertTrue(src.contains("info.ipaCandidates"),
                      "须提供下载源候选")
        XCTAssertTrue(src.contains("launchOpenDownload(info)"),
                      "立即更新须走镜像优先下载")
    }

    func testIOSLaunchUpdateRespectsDismissedVersion() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(src.contains("@AppStorage(\"updateDismissedVersion\")"),
                      "须持久化暂不更新版本")
        XCTAssertTrue(src.contains("dismissedVersion != info.displayVersion"),
                      "冷启动与前台检测均须尊重暂不更新记忆")
        XCTAssertTrue(src.contains("dismissedVersion = info.displayVersion"),
                      "点暂不更新须写入版本")
    }

    // MARK: - Android 启动弹窗三按钮

    func testAndroidLaunchUpdateDialogIsReadingStyleThreeButtons() throws {
        let src = try Self.source("../../android_app/lib/ios_style/app.dart")
        // 旧「稍后」按钮已移除
        XCTAssertFalse(src.contains("const Text('稍后')"),
                       "启动弹窗不得再用旧「稍后」两按钮")
        XCTAssertTrue(src.contains("const Text('立即更新')"),
                      "须有立即更新按钮")
        XCTAssertTrue(src.contains("const Text('GitHub 备用直链')"),
                      "须有 GitHub 备用直链按钮")
        XCTAssertTrue(src.contains("const Text('暂不更新')"),
                      "须有暂不更新按钮")
        XCTAssertTrue(src.contains("versionLine"),
                      "弹窗须显示版本对比行")
        XCTAssertTrue(src.contains("result.changelog"),
                      "弹窗须展示更新说明")
        // 暂不更新写入记忆
        XCTAssertTrue(src.contains("prefs.setString('updateDismissedVersion'"),
                      "点暂不更新须写入版本记忆")
        // 立即更新仍走应用内安装
        XCTAssertTrue(src.contains("unawaited(_installFromLaunch(result))"),
                      "立即更新须走应用内下载安装")
    }

    // MARK: - 版本落点

    func testVersionBumpTo223() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.2.3"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 92"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.2.3</string>"))
        XCTAssertTrue(plist.contains("<string>92</string>"))
        let pubspec = try Self.repoSource("android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.2.3+41"))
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
