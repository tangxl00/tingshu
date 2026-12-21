import XCTest
@testable import tingshu

/// v2.5.9：应用图标 10 款（经典 + 9 备选）双端守卫
/// 不锁版本号、不锁 README。
final class Build259FeatureTests: XCTestCase {

    private static let alternateKeys = [
        "Modern", "OrangeDark", "Pink", "Cyan", "PurpleDark",
        "CyanDark", "Colorful", "ColorfulDark", "Modern2",
    ]

    private static let alternateAssets = [
        "AlternateModern", "AlternateOrangeDark", "AlternatePink", "AlternateCyan",
        "AlternatePurpleDark", "AlternateCyanDark", "AlternateColorful",
        "AlternateColorfulDark", "AlternateModern2",
    ]

    private static let androidMipmaps = [
        "ic_launcher.png", "ic_launcher_modern.png", "ic_launcher_orange_dark.png",
        "ic_launcher_pink.png", "ic_launcher_cyan.png", "ic_launcher_purple_dark.png",
        "ic_launcher_cyan_dark.png", "ic_launcher_colorful.png",
        "ic_launcher_colorful_dark.png", "ic_launcher_modern2.png",
    ]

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

    func testIOSAlternateIconsNestedInCFBundleIcons() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<key>CFBundleIcons</key>"),
                      "备选图标必须嵌在 CFBundleIcons 内，否则系统读不到")
        XCTAssertTrue(plist.contains("<key>CFBundlePrimaryIcon</key>"), "主图标声明")
        XCTAssertTrue(plist.contains("<key>CFBundleAlternateIcons</key>"), "Info.plist 备选图标")
        for key in Self.alternateKeys {
            XCTAssertTrue(plist.contains("<key>\(key)</key>"), "plist 缺少 \(key)")
        }
        for asset in Self.alternateAssets {
            XCTAssertTrue(plist.contains(asset), "plist 缺少 \(asset)")
        }

        // xcodegen 会用 project.yml 的 info.properties 覆盖 Info.plist；必须同样嵌套。
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("CFBundleIcons:"),
                      "project.yml 必须声明 CFBundleIcons（xcodegen 会覆盖 plist）")
        XCTAssertTrue(yml.contains("CFBundlePrimaryIcon:"), "yml 主图标声明")
        XCTAssertTrue(yml.contains("CFBundleAlternateIcons:"), "yml 备选图标")
        for asset in Self.alternateAssets {
            XCTAssertTrue(yml.contains("CFBundleIconName: \(asset)"), "yml 缺少 \(asset)")
        }

        // 关键：必须在 build settings 声明备选图标集，actool 才会把 appiconset
        // 编译进 bundle。只写 plist 声明而缺此项，切换会"成功"但显示灰白网格占位图。
        let buildSetting = "ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES:"
        XCTAssertTrue(yml.contains(buildSetting), "yml 必须声明备选图标构建设置，否则资源不进 bundle")
        let settingLine = String(yml.split(separator: "\n")
            .first { $0.contains(buildSetting) } ?? "")
        for asset in Self.alternateAssets {
            XCTAssertTrue(settingLine.contains(asset), "构建设置缺少 \(asset)")
        }
    }

    func testIOSIconAssetCatalogsAndThumbsExist() {
        let fm = FileManager.default
        for set in Self.alternateAssets {
            let dir = Self.root().appendingPathComponent(
                "tingshu/Resources/Assets.xcassets/\(set).appiconset")
            XCTAssertTrue(fm.fileExists(atPath: dir.path), "\(set) 图标集必须存在")
            let contents = try! String(contentsOf: dir.appendingPathComponent("Contents.json"), encoding: .utf8)
            XCTAssertTrue(contents.contains("icon-1024.png"), "\(set) 必须含 1024 营销图")
        }
        let thumbNames = ["IconThumbClassic"] + Self.alternateAssets.map {
            "IconThumb" + String($0.dropFirst("Alternate".count))
        }
        for thumb in thumbNames {
            let dir = Self.root().appendingPathComponent(
                "tingshu/Resources/Assets.xcassets/\(thumb).imageset")
            XCTAssertTrue(fm.fileExists(atPath: dir.path), "\(thumb) 缩略图必须存在")
        }
    }

    func testIOSStoreAndUIPresent() throws {
        let store = try Self.source("tingshu/Data/AppIconStore.swift")
        XCTAssertTrue(store.contains("setAlternateIconName"), "必须调用系统切换 API")
        XCTAssertTrue(store.contains("static let options"), "10 款清单（静态数组）")
        XCTAssertFalse(store.contains("ICON_CURRENT"), "旧三态枚举必须移除")
        XCTAssertFalse(store.contains("ICON_DARK"))
        XCTAssertFalse(store.contains("ICON_LIGHT"))
        for key in Self.alternateKeys {
            XCTAssertTrue(store.contains("alternateKey: \"\(key)\""), "store 缺少 \(key)")
        }
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("ForEach(AppIconStore.options)"), "选择页必须用 10 款清单")
        XCTAssertTrue(mine.contains("NavigationLink(\"应用图标\")"), "入口文案")
    }

    func testAndroidAliasesAndChannel() throws {
        let manifest = try Self.source("../../android_app/android/app/src/main/AndroidManifest.xml")
        for alias in ["MainActivityCurrent", "MainActivityModern", "MainActivityOrangeDark",
                      "MainActivityPink", "MainActivityCyan", "MainActivityPurpleDark",
                      "MainActivityCyanDark", "MainActivityColorful",
                      "MainActivityColorfulDark", "MainActivityModern2"] {
            XCTAssertTrue(manifest.contains(alias), "manifest 缺少 \(alias)")
        }
        XCTAssertTrue(manifest.contains("android:enabled=\"true\""), "默认启用经典")
        let kt = try Self.source("../../android_app/android/app/src/main/kotlin/dev/pages/tingyou/MainActivity.kt")
        XCTAssertTrue(kt.contains("tingyou/app_icon"), "MethodChannel")
        XCTAssertTrue(kt.contains("setComponentEnabledSetting"), "alias 切换 API")
        XCTAssertTrue(kt.contains("DONT_KILL_APP"), "切换不杀进程")
        XCTAssertTrue(kt.contains("ComponentName(packageName, packageName + alias)"),
                      "alias 必须拼成完整类名，不能漏点")
        XCTAssertFalse(kt.contains("ICON_MODE_"), "旧三态常量必须移除")
    }

    func testAndroidDartServiceAndUI() throws {
        let svc = try Self.source("../../android_app/lib/services/app_icon_service.dart")
        XCTAssertTrue(svc.contains("tingyou/app_icon"), "Dart channel 对齐原生")
        XCTAssertTrue(svc.contains("modeCount = 10"), "10 款模式")
        XCTAssertTrue(svc.contains("assets/app_icons/classic.png"), "缩略图资源")
        let mine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(mine.contains("AppIconService.options"), "选择页必须用 10 款清单")
        XCTAssertTrue(mine.contains("const Text('应用图标')"), "入口文案")
    }

    func testBothPlatformsHaveTenIconResources() {
        let fm = FileManager.default
        for dpi in ["mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"] {
            let dir = Self.root().appendingPathComponent(
                "../../android_app/android/app/src/main/res/mipmap-\(dpi)")
            for name in Self.androidMipmaps {
                XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent(name).path),
                              "\(dpi)/\(name) 必须存在")
            }
        }
        let assets = Self.root().appendingPathComponent("../../android_app/assets/app_icons")
        for slug in ["classic", "modern", "orange_dark", "pink", "cyan", "purple_dark",
                     "cyan_dark", "colorful", "colorful_dark", "modern2"] {
            XCTAssertTrue(fm.fileExists(atPath: assets.appendingPathComponent("\(slug).png").path),
                          "assets/app_icons/\(slug).png 必须存在")
        }
    }
}
