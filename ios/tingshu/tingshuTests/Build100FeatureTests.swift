import XCTest
@testable import tingshu

/// v2.3.1 守卫（双端同步）：
/// 修复 Android 音源管理页写死按 gatedSources 过滤——授权码解锁后
/// 喜马拉雅/蜻蜓FM 仍被永久剔除，与 iOS 行为不一致。
/// 1) Android 音源管理页须走 SourceRegistry.visible() 按启动授权快照过滤；
/// 2) 不得再写死 !gatedSources.contains(r.id)；
/// 3) iOS 音源管理页继续走 visible()（回归确认，不变）；
/// 4) 两端 visible()/visibleDiscoverSources 语义保持；
/// 5) 版本 2.3.1 / iOS build 100 / Android build 49。
final class Build100FeatureTests: XCTestCase {

    // MARK: - Android：音源管理页须按授权快照过滤（核心修复）

    func testAndroidManageUsesVisibleSnapshot() throws {
        let manage = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(manage.contains("SourceRegistry.visible([r.id]).contains(r.id)"),
                      "音源管理页须走 visible() 按启动授权快照过滤，解锁后显示喜马/蜻蜓")
        XCTAssertFalse(manage.contains("!SourceRegistry.gatedSources.contains(r.id)"),
                       "不得写死剔除 gatedSources——会导致授权码解锁后仍不显示")
        // 探测仍覆盖全量搜索源（含 gated 源），与显示逻辑解耦，不受影响。
        XCTAssertTrue(manage.contains("SourceRegistry.searchSources"),
                      "音源探测仍须覆盖全量搜索源")
    }

    func testAndroidVisibleSnapshotSemantics() throws {
        let reg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertTrue(reg.contains("static List<String> get visibleDiscoverSources => _authUnlocked"),
                      "发现页可见清单须按 authUnlocked 快照")
        XCTAssertTrue(reg.contains("static List<String> visible(List<String> sources) => _authUnlocked"),
                      "搜索可见清单须按 authUnlocked 快照")
        XCTAssertTrue(reg.contains("snapshotAuthAtLaunch(bool unlocked)"),
                      "须可由启动快照覆盖解锁状态")
    }

    // MARK: - iOS：音源管理页回归确认（本就正确，防回退）

    func testIOSManageStillUsesVisible() throws {
        let manage = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(manage.contains("SourceRegistry.visible(model.rows.map(\\.id))"),
                      "iOS 音源管理页须继续走 visible() 按授权快照过滤")
    }

    // MARK: - 版本落点

    func testVersionLanding231() throws {
        let yml = try Self.source("ios/tingshu/project.yml")
        XCTAssertTrue(yml.contains("MARKETING_VERSION: 2.3.1"))
        XCTAssertTrue(yml.contains("CURRENT_PROJECT_VERSION: 100"))
        let plist = try Self.source("ios/tingshu/tingshu/Info.plist")
        XCTAssertTrue(plist.contains("<string>2.3.1</string>"))
        XCTAssertTrue(plist.contains("<string>100</string>"))
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("version: 2.3.1+49"))
        let meta = try Self.source("../../android_app/lib/core/app_meta.dart")
        XCTAssertTrue(meta.contains("version = '2.3.1'"))
    }

    func testReadme231() throws {
        let readme = try Self.source("../../README.md")
        XCTAssertTrue(readme.contains("当前版本：**v2.3.1**（iOS 2.3.1 build 100 / Android 2.3.1+49）。"))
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
