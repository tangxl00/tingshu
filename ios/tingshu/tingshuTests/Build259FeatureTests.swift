import XCTest
@testable import tingshu

/// v2.5.8：应用图标三选一（现有 / M 深底 / M 浅底）双端守卫
/// 不锁版本号、不锁 README。
final class Build259FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    private static func root() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testIOSAlternateIconsDeclared() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("CFBundleAlternateIcons"), "Info.plist 必须声明备选图标")
        XCTAssertTrue(plist.contains("<key>Dark</key>"), "M 深底备选")
        XCTAssertTrue(plist.contains("<key>Light</key>"), "M 浅底备选")
        XCTAssertTrue(plist.contains("AlternateDark"), "深底 asset catalog 名")
        XCTAssertTrue(plist.contains("AlternateLight"), "浅底 asset catalog 名")

        // xcodegen 会用 project.yml 的 info.properties 覆盖 Info.plist；
        // 必须在此也声明，否则 CI 生成工程后 CFBundleAlternateIcons 丢失、真机切换失效。
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("CFBundleAlternateIcons:"),
                      "project.yml info.properties 必须声明备选图标（xcodegen 会覆盖 plist）")
        XCTAssertTrue(yml.contains("CFBundleIconName: AlternateDark"), "yml 深底 asset catalog 名")
        XCTAssertTrue(yml.contains("CFBundleIconName: AlternateLight"), "yml 浅底 asset catalog 名")
    }

    func testIOSIconAssetCatalogsExist() {
        let fm = FileManager.default
        for set in ["AlternateDark", "AlternateLight"] {
            let dir = Self.root().appendingPathComponent(
                "tingshu/Resources/Assets.xcassets/\(set).appiconset")
            XCTAssertTrue(fm.fileExists(atPath: dir.path), "\(set) 图标集必须存在")
            let contents = try! String(contentsOf: dir.appendingPathComponent("Contents.json"), encoding: .utf8)
            XCTAssertTrue(contents.contains("icon-1024.png"), "\(set) 必须含 1024 营销图")
        }
    }

    func testIOSStoreAndUIPresent() throws {
        let store = try Self.source("tingshu/Data/AppIconStore.swift")
        XCTAssertTrue(store.contains("setAlternateIconName"), "必须调用系统切换 API")
        XCTAssertTrue(store.contains("ICON_CURRENT"), "三态枚举")
        XCTAssertTrue(store.contains("ICON_DARK"))
        XCTAssertTrue(store.contains("ICON_LIGHT"))
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("AppIconPickerScreen"), "我的页必须有入口")
        XCTAssertTrue(mine.contains("NavigationLink(\"应用图标\")"), "入口文案")
    }

    func testAndroidAliasesAndChannel() throws {
        let manifest = try Self.source("../../android_app/android/app/src/main/AndroidManifest.xml")
        XCTAssertTrue(manifest.contains("MainActivityCurrent"), "现有图标 alias")
        XCTAssertTrue(manifest.contains("MainActivityDark"), "深底 alias")
        XCTAssertTrue(manifest.contains("MainActivityLight"), "浅底 alias")
        XCTAssertTrue(manifest.contains("android:enabled=\"true\""), "默认启用现有")
        let kt = try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/MainActivity.kt")
        XCTAssertTrue(kt.contains("tingyou/app_icon"), "MethodChannel")
        XCTAssertTrue(kt.contains("setComponentEnabledSetting"), "alias 切换 API")
        XCTAssertTrue(kt.contains("DONT_KILL_APP"), "切换不杀进程")
        XCTAssertTrue(kt.contains("ComponentName(packageName, packageName + alias)"),
                      "alias 必须拼成完整类名，不能漏点")
    }

    func testAndroidDartServiceAndUI() throws {
        let svc = try Self.source("../../android_app/lib/services/app_icon_service.dart")
        XCTAssertTrue(svc.contains("tingyou/app_icon"), "Dart channel 对齐原生")
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("AppIconPickerScreen"), "我的页入口")
        XCTAssertTrue(mine.contains("const Text('应用图标')"), "入口文案")
    }

    func testBothPlatformsHaveThreeIconResources() {
        let fm = FileManager.default
        for dpi in ["mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"] {
            let dir = Self.root().appendingPathComponent(
                "../../android_app/android/app/src/main/res/mipmap-\(dpi)")
            for name in ["ic_launcher.png", "ic_launcher_dark.png", "ic_launcher_light.png"] {
                XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent(name).path),
                              "\(dpi)/\(name) 必须存在")
            }
        }
    }
}
