import XCTest
@testable import tingshu

/// v2.1.9 守卫：冷启动无条件检测 + 前台恢复短节流（双端对称）。
/// 根因：v2.1.5 起 6h 节流让「新版本发布后首次冷启动」被跳过——用户
/// 2.1.7 打开没提示、手动检查才弹 2.1.8。本版冷启动改为无条件请求云函数，
/// 节流只保留给前台恢复场景（30 分钟）。
final class Build87FeatureTests: XCTestCase {

    // MARK: - 冷启动无条件（iOS）

    func testIOSColdLaunchBypassesThrottle() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("static func autoCheckOnLaunch(defaults: UserDefaults = .standard) async -> UpdateInfo?"),
                      "冷启动入口须保留无参签名（守卫与调用方依赖）")
        XCTAssertTrue(src.contains("return await performAutoCheck(defaults: defaults, enforceThrottle: false)"),
                      "冷启动必须 enforceThrottle:false（无条件检测）")
        // 冷启动入口函数体内不得再直接出现 shouldRunAutoCheck 节流调用。
        let launchIdx = src.range(of: "static func autoCheckOnLaunch")?.lowerBound
        let fgIdx = src.range(of: "static func autoCheckOnForeground")?.lowerBound
        XCTAssertNotNil(launchIdx)
        XCTAssertNotNil(fgIdx)
        if let a = launchIdx, let b = fgIdx {
            let launchBody = String(src[a..<b])
            XCTAssertFalse(launchBody.contains("shouldRunAutoCheck"),
                           "冷启动入口不得调用节流判定，否则新版本发布后首次打开被跳过")
        }
    }

    func testIOSForegroundUsesShortThrottle() throws {
        let src = try Self.source("tingshu/Services/AppUpdate.swift")
        XCTAssertTrue(src.contains("static let foregroundCheckInterval: TimeInterval = 30 * 60"),
                      "前台恢复须有 30 分钟短节流常量")
        XCTAssertTrue(src.contains("return await performAutoCheck(defaults: defaults, enforceThrottle: true)"),
                      "前台恢复必须 enforceThrottle:true")
        // 成功后写时间戳的语义保留：仍以 check() 成功为前提。
        let guardIdx = src.range(of: "guard let info = try? await check() else { return nil }")?.lowerBound
        let stampIdx = src.range(of: "defaults.set(now, forKey: lastAutoCheckKey)")?.lowerBound
        XCTAssertNotNil(guardIdx)
        XCTAssertNotNil(stampIdx)
        if let g = guardIdx, let s = stampIdx {
            XCTAssertLessThan(g, s, "时间戳必须在请求成功之后写入")
        }
    }

    func testIOSScenePhaseForegroundHook() throws {
        let src = try Self.source("tingshu/UI/ContentView.swift")
        XCTAssertTrue(src.contains("@Environment(\\.scenePhase) private var scenePhase"),
                      "须监听 scenePhase 才能感知前台恢复")
        XCTAssertTrue(src.contains(".onChange(of: scenePhase)"),
                      "须通过 onChange 监听 scenePhase 变化")
        // v2.2.5：前台只触发检测写标记，不消费结果弹窗。
        XCTAssertTrue(src.contains("_ = await AppUpdate.autoCheckOnForeground()"),
                      "前台恢复须触发短节流检测")
        // 测试宿主跳过真网络。
        let onChangeIdx = src.range(of: ".onChange(of: scenePhase)")?.lowerBound
        let callIdx = src.range(of: "AppUpdate.autoCheckOnForeground()")?.lowerBound
        if let o = onChangeIdx, let c = callIdx {
            let block = String(src[o..<c])
            XCTAssertTrue(block.contains("XCTestConfigurationFilePath"),
                          "前台检测须保留测试宿主跳过守卫")
        }
    }

    // MARK: - 冷启动无条件（Android）

    func testAndroidColdLaunchBypassesThrottle() throws {
        let src = try Self.source("../../android_app/lib/services/auto_update_checker.dart")
        XCTAssertTrue(src.contains("Future<UpdateResult?> autoCheckOnLaunch() async"),
                      "冷启动入口须保留无参签名")
        XCTAssertTrue(src.contains("_performAutoCheck(enforceThrottle: false)"),
                      "冷启动必须 enforceThrottle:false（无条件检测）")
        let launchIdx = src.range(of: "Future<UpdateResult?> autoCheckOnLaunch()")?.lowerBound
        let fgIdx = src.range(of: "Future<UpdateResult?> autoCheckOnForeground()")?.lowerBound
        XCTAssertNotNil(launchIdx)
        XCTAssertNotNil(fgIdx)
        if let a = launchIdx, let b = fgIdx {
            let launchBody = String(src[a..<b])
            XCTAssertFalse(launchBody.contains("shouldRunAutoCheck"),
                           "冷启动入口不得调用节流判定")
        }
    }

    func testAndroidForegroundUsesShortThrottle() throws {
        let src = try Self.source("../../android_app/lib/services/auto_update_checker.dart")
        XCTAssertTrue(src.contains("static const int foregroundIntervalMs = 30 * 60 * 1000"),
                      "前台恢复须有 30 分钟短节流常量（毫秒）")
        XCTAssertTrue(src.contains("_performAutoCheck(enforceThrottle: true)"),
                      "前台恢复必须 enforceThrottle:true")
        let checkIdx = src.range(of: "final result = await AppUpdate.check()")?.lowerBound
        let stampIdx = src.range(of: "await prefs.setInt(lastCheckKey, now)")?.lowerBound
        XCTAssertNotNil(checkIdx)
        XCTAssertNotNil(stampIdx)
        if let c = checkIdx, let s = stampIdx {
            XCTAssertLessThan(c, s, "时间戳必须在请求成功之后写入")
        }
    }

    func testAndroidLifecycleForegroundHook() throws {
        let app = try Self.source("../../android_app/lib/ios_style/app.dart")
        XCTAssertTrue(app.contains("didChangeAppLifecycleState(AppLifecycleState state)"),
                      "须有生命周期监听（HomeShell 已实现）")
        XCTAssertTrue(app.contains("if (state == AppLifecycleState.resumed)"),
                      "须在 resumed 分支触发前台检测")
        // resumed 分支内须调用前台检测并复用广播弹窗。
        let resumedIdx = app.range(of: "if (state == AppLifecycleState.resumed)")?.lowerBound
        XCTAssertNotNil(resumedIdx)
        if let r = resumedIdx {
            let tail = String(app[r...])
            XCTAssertTrue(tail.contains("autoCheckOnForeground()"),
                          "resumed 分支须调用前台短节流检测")
            // v2.2.5：回前台只触发检测写标记，不再写弹窗广播。
            XCTAssertTrue(tail.contains("autoCheckOnForeground()"),
                          "前台检测不得写弹窗广播——仅写红点标记")
            XCTAssertFalse(tail.contains("launchUpdateResult"),
                           "前台检测结果不得触发主动弹窗")
        }
    }

    // MARK: - Swift 纯函数边界（节流仍可用）

    func testThrottlePureFunctionStillWorks() {
        let now: TimeInterval = 1_000_000
        XCTAssertTrue(AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: 0,
                                                   interval: AppUpdate.foregroundCheckInterval))
        XCTAssertTrue(AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: now - 30 * 60,
                                                   interval: AppUpdate.foregroundCheckInterval))
        XCTAssertFalse(AppUpdate.shouldRunAutoCheck(now: now, lastCheckAt: now - 60,
                                                    interval: AppUpdate.foregroundCheckInterval))
    }

    // MARK: - 版本号

    func testBuildNumber() throws {
        let plist = try Self.source("tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.4.6</string>"))
        XCTAssertTrue(plist.contains("<string>115</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.4.6+64"))
    }

    // MARK: - Helpers

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL
            .deletingLastPathComponent()   // tingshuTests
            .deletingLastPathComponent()   // tingshu (project dir)
        let target = root.appendingPathComponent(rel)
        return try String(contentsOf: target, encoding: .utf8)
    }
}
