import XCTest
@testable import tingshu

/// v2.2.2 守卫：检查更新对齐「读书」形式（双端对称）。
/// - 数据源：中转优先 + GitHub 兜底，取较高版本（两端 check 遍历全部源取 max）
/// - 「暂不更新」记忆：同版本不再主动弹窗（dismissedVersion）
/// - Android：应用内直接下载并安装 APK（tingyou/apk_installer Channel + FileProvider）
/// - 版本号 2.2.2 / build 91 / Android build 40
final class Build90FeatureTests: XCTestCase {

    // MARK: - 数据源双保险：取较高版本

    func testIOSUpdateChecksAllSourcesAndTakesMax() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("guard let best else { throw lastError }"),
                      "iOS check 须遍历全部源后取最高版本，而非首个成功即返回")
        XCTAssertTrue(src.contains("for i in 0..<n"),
                      "版本比较须保留逐段数值比较")
    }

    func testAndroidUpdateChecksAllSourcesAndTakesMax() throws {
        let src = try Self.source("../../android_app/lib/services/app_update.dart")
        XCTAssertTrue(src.contains("return best ?? UpdateResult("),
                      "安卓 check 须遍历全部源后取最高版本")
        XCTAssertTrue(src.contains("_compareVersion(cv, bv) > 0"),
                      "安卓须以版本号比较取较高者")
    }

    // MARK: - 「暂不更新」记忆

    func testIOSDismissedVersionGuard() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        // v2.4.2：「暂不更新」仅当次有效——不得持久化到 UserDefaults。
        XCTAssertFalse(mine.contains("@AppStorage(\"updateDismissedVersion\")"),
                      "iOS 暂不更新不得持久化")
        XCTAssertTrue(mine.contains("@State private var dismissedVersion"),
                      "iOS 暂不更新须为内存态（当次启动有效）")
        XCTAssertTrue(mine.contains("dismissedVersion != info.displayVersion"),
                      "同版本已暂缓时不再自动弹窗")
        let root = try Self.source("tingshu/UI/ContentView.swift")
        // v2.2.5：启动/前台不再弹窗，暂不更新记忆只在「我的」主动检查面板内生效。
        XCTAssertFalse(root.contains("launchUpdateInfo"),
                       "启动不得弹窗，故无启动弹窗状态")
        XCTAssertTrue(root.contains("_ = await AppUpdate.autoCheckOnLaunch()"),
                      "冷启动仍须触发检测写红点")
    }

    func testAndroidDismissedVersionGuard() throws {
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        // v2.4.2：「暂不更新」仅当次有效——不得持久化到 SharedPreferences。
        XCTAssertFalse(mine.contains("_dismissedKey = 'updateDismissedVersion'"),
                      "安卓暂不更新不得持久化")
        XCTAssertTrue(mine.contains("String _dismissedVersion = ''"),
                      "安卓暂不更新须为内存态")
        XCTAssertTrue(mine.contains("'暂不更新'"), "安卓须有暂不更新按钮")
        let root = try Self.source("../../android_app/lib/ios_style/app.dart")
        // v2.2.5：安卓启动不再弹窗，暂不更新记忆只在「我的」主动检查面板内生效。
        XCTAssertFalse(root.contains("launchUpdateResult"),
                       "启动不得弹窗，故无弹窗广播")
        XCTAssertTrue(root.contains("unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch())"),
                      "冷启动仍须触发检测写红点")
    }

    // MARK: - 三按钮（对齐读书：立即更新 / 备用直链 / 暂不更新）

    func testIOSTriButtonDialog() throws {
        let src = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(src.contains("Text(\"GitHub 备用直链\")"), "须有 GitHub 备用直链按钮")
        XCTAssertTrue(src.contains("Text(\"暂不更新\")"), "须有暂不更新按钮")
    }

    func testAndroidTriButtonPanel() throws {
        let src = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(src.contains("const Text('GitHub 备用直链')"), "须有 GitHub 备用直链按钮")
        XCTAssertTrue(src.contains("'立即更新 · ${info.latestVersion ?? ''}'"), "须有立即更新主按钮")
    }

    // MARK: - Android 应用内直接下载并安装 APK

    func testAndroidNativeApkInstallerChannel() throws {
        let kt = try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/MainActivity.kt")
        XCTAssertTrue(kt.contains("\"tingyou/apk_installer\""), "须注册 apk_installer Channel")
        XCTAssertTrue(kt.contains("\"download\" ->"), "须实现 download")
        XCTAssertTrue(kt.contains("\"install\" ->"), "须实现 install")
        XCTAssertTrue(kt.contains("FileProvider.getUriForFile"), "安装须经 FileProvider 授权")
        XCTAssertTrue(kt.contains("ACTION_MANAGE_UNKNOWN_APP_SOURCES"), "须引导未知来源授权")
        let manifest = try Self.source("../../android_app/android/app/src/main/AndroidManifest.xml")
        XCTAssertTrue(manifest.contains("android.permission.REQUEST_INSTALL_PACKAGES"), "须声明安装权限")
        XCTAssertTrue(manifest.contains("androidx.core.content.FileProvider"), "须声明 FileProvider")
    }

    func testAndroidDartApkInstallerService() throws {
        let svc = try Self.source("../../android_app/lib/services/apk_installer.dart")
        XCTAssertTrue(svc.contains("MethodChannel('tingyou/apk_installer')"), "Dart 服务须绑定同一 Channel")
        XCTAssertTrue(svc.contains("Future<({String path, int size})> download"), "须封装 download")
        XCTAssertTrue(svc.contains("Future<ApkInstallResult> install"), "须封装 install")
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        // v2.4.7：原生下载/安装 Channel 代码保留供存量，但主按钮改跳浏览器
        XCTAssertFalse(mine.contains("ApkInstaller.download("), "主按钮不再走原生下载")
        XCTAssertFalse(mine.contains("ApkInstaller.install("), "主按钮不再走原生安装")
        XCTAssertTrue(mine.contains("Browser.open(url)"), "主按钮须跳浏览器打开 APK 直链")
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.7</string>"))
        XCTAssertTrue(plist.contains("<string>116</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.7+65"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
}
