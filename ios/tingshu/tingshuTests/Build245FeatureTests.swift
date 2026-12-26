import XCTest

/// v2.4.7 守卫：
/// 1. iOS「GitHub 备用直链」须打开 IPA asset 直链（ipaUrl），不再跳 release 网页；
/// 2. 播放器「设置」按钮文案改为「片头」（双端），面板功能不变；
/// 3. 双端开屏动画每次启动从六种形式随机选一（呼吸/音波/涟漪/唱片/音符/流光），
///    音波柱与 tick/兜底语义保留双端同构；
/// 4. 版本 2.4.7 / 116 / 2.4.7+65。
final class Build245FeatureTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    // MARK: - 1. 备用直链跳真实 IPA

    func testGithubAlternativeLinkOpensIPAAsset() throws {
        let mine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(mine.contains("Text(\"GitHub 备用直链\")"), "按钮文案保留")
        XCTAssertTrue(mine.contains("let link = info.ipaUrl ?? info.htmlUrl"),
                      "须优先打开 IPA asset 直链，仅资产缺失时回退 release 页")
        XCTAssertTrue(mine.contains("UIApplication.shared.open(u)"))
    }

    func testPlayerSettingsMovedToPlayerBar() throws {
        let ios = try Self.source("tingshu/UI/Player/PlayerScreen.swift")
        XCTAssertTrue(ios.contains("case .settings"))
        XCTAssertTrue(ios.contains("player_settings"))
        XCTAssertTrue(ios.contains("PlayerSettingsSheet("))
        XCTAssertTrue(ios.contains("onIntroChange: { sec in pm.setIntroSkip(sec) }"))
        XCTAssertTrue(ios.contains("onOutroChange: { sec in pm.setOutroSkip(sec) }"))
        let and = try Self.source("../../android_app/lib/ios_style/player_screen.dart")
        XCTAssertTrue(and.contains("showPlayerSettings(context)"))
        let settings = try Self.source("../../android_app/lib/ios_style/player_settings.dart")
        XCTAssertTrue(settings.contains("片头跳过"))
        XCTAssertTrue(settings.contains("片尾跳过"))
        for mine in [try Self.source("tingshu/UI/Mine/MineScreen.swift"), try Self.source("../../android_app/lib/ios_style/mine_screen.dart")] {
            XCTAssertFalse(mine.contains("播放器设置"))
            XCTAssertTrue(mine.contains("听书历史"))
            XCTAssertFalse(mine.contains("备份与同步"))
        }
        for player in [ios, and] {
            XCTAssertTrue(player.contains("换源"))
            XCTAssertTrue(player.contains("播放器设置"))
            XCTAssertTrue(player.contains("player_next_chapter"))
            for removed in ["书签", "睡前", "队列", "还需", "_showSettings("] {
                XCTAssertFalse(player.contains(removed), removed)
            }
        }
    }

    // MARK: - 3. 开屏六形式随机（双端同构）

    func testSplashRandomSixFormsBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Launch/SplashView.swift")
        // 每次启动随机选一，六种形式齐备
        XCTAssertTrue(ios.contains("@State private var variant = Int.random(in: 0..<6)"),
                      "iOS 开屏须六种形式随机")
        for form in ["呼吸 Logo", "音波律动", "涟漪扩散", "旋转唱片", "音符浮动", "流光渐变"] {
            XCTAssertTrue(ios.contains(form), "iOS 开屏须含形式：\(form)")
        }
        XCTAssertTrue(ios.contains("switch variant"), "按 variant 分支渲染")
        XCTAssertTrue(ios.contains("private static let barCount = 5"), "5 根音波柱")
        XCTAssertTrue(ios.contains("sin(progress * 18"), "正弦起伏由 progress 驱动")
        XCTAssertTrue(ios.contains("Capsule()"), "音波柱用 Capsule")
        XCTAssertTrue(ios.contains("Circle()"), "呼吸/涟漪/唱片用圆")
        XCTAssertTrue(ios.contains("rotationEffect(.degrees(progress * 1440))"), "唱片旋转")
        XCTAssertTrue(ios.contains("LinearGradient"), "流光渐变")
        XCTAssertTrue(ios.contains("private static let minTicks = 16"), "0.8s 最小展示保留")
        XCTAssertTrue(ios.contains("private static let totalTicks = 60"), "3s 兜底保留")
        XCTAssertTrue(ios.contains("accessibilityIdentifier(\"splash_logo\")"))

        let and = try Self.source("../../android_app/lib/ios_style/splash_screen.dart")
        XCTAssertTrue(and.contains("final int _variant = math.Random().nextInt(6)"),
                      "Android 开屏须六种形式随机")
        for form in ["呼吸 Logo", "音波律动", "涟漪扩散", "旋转唱片", "音符浮动", "流光渐变"] {
            XCTAssertTrue(and.contains(form), "Android 开屏须含形式：\(form)")
        }
        XCTAssertTrue(and.contains("switch (_variant)"), "按 variant 分支渲染")
        XCTAssertTrue(and.contains("static const _barCount = 5"), "5 根音波柱")
        XCTAssertTrue(and.contains("math.sin(progress * 18"), "正弦起伏由 progress 驱动")
        XCTAssertTrue(and.contains("BorderRadius.circular(3)"), "音波柱圆角")
        XCTAssertTrue(and.contains("Transform.rotate"), "唱片旋转")
        XCTAssertTrue(and.contains("LinearGradient"), "流光渐变")
        XCTAssertTrue(and.contains("static const _minTicks = 16"), "0.8s 最小展示保留")
        XCTAssertTrue(and.contains("static const _totalTicks = 60"), "3s 兜底保留")
    }

    // MARK: - 4. 版本号

    func testVersionLanding245() throws {
        let yml = try Self.source("project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.7.4"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 137"))
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.7.4</string>"))
        XCTAssertTrue(plist.contains("<string>137</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.7.4+86"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.7.4'"))
    }
}
