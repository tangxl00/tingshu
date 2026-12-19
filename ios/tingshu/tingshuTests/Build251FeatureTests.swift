import XCTest
@testable import tingshu

/// 优化清单守卫：我的页 7 项 + 补充 P1 四项 + P2 两项，双端对称落点。
/// 只校验结构存在，不锁版本号、不锁 README。
final class Build251FeatureTests: XCTestCase {

    func testCacheClearFeedbackQuantifiedOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(ios.contains("已释放"), "iOS 缓存清理反馈须量化")
        XCTAssertTrue(ios.contains("cacheLastClearedAt"), "iOS 须记录上次清理时间")

        let and = try Self.source("../../android_app/lib/ios_style/cache_cleaner.dart")
        XCTAssertTrue(and.contains("saveLastClear"), "Android 须保存清理记录")
        let andMine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(andMine.contains("已释放"), "Android 缓存清理反馈须量化")
    }

    func testRecentPlaybackEntryOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(ios.contains("最近收听"), "iOS 我的页须有最近收听入口")
        XCTAssertTrue(ios.contains("openRecentHistory"), "iOS 最近收听须可续播")

        let and = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(and.contains("最近收听"), "Android 我的页须有最近收听入口")
    }

    func testListeningTrendDetailOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(ios.contains("ListeningTrendScreen"), "iOS 数据卡须进趋势详情")
        let iosStore = try Self.source("tingshu/Data/DataStore.swift")
        XCTAssertTrue(iosStore.contains("lastNDays"), "iOS 须有按天数据源")

        let and = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(and.contains("ListeningTrendScreen"), "Android 数据卡须进趋势详情")
        let andStore = try Self.source("../../android_app/lib/ios_style/storage.dart")
        XCTAssertTrue(andStore.contains("lastNDays"), "Android 须有按天数据源")
    }

    func testUpdateTipHasNoStaleVersion() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertFalse(ios.contains("v2.4.7 起"), "更新提示不得含过时版本号")
    }

    func testFeedbackImageOnBothPlatforms() throws {
        let iosService = try Self.source("tingshu/Services/FeedbackService.swift")
        XCTAssertTrue(iosService.contains("sendPhoto"), "iOS 反馈须支持图片")
        let iosMine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(iosMine.contains("PhotosPicker"), "iOS 反馈 UI 须支持选图")

        let andService = try Self.source("../../android_app/lib/services/feedback_service.dart")
        XCTAssertTrue(andService.contains("sendPhoto"), "Android 反馈须支持图片")
        let andMine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(andMine.contains("ImagePicker"), "Android 反馈 UI 须支持选图")
        let pubspec = try Self.source("../../android_app/pubspec.yaml")
        XCTAssertTrue(pubspec.contains("image_picker"), "Android 须声明 image_picker 依赖")
    }

    func testDisclaimerMovedIntoAboutScreen() throws {
        let ios = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertTrue(ios.contains("AboutScreen"), "iOS 关于子页须存在")
        guard let mineStart = ios.range(of: "struct MineScreen: View"),
              let aboutStruct = ios.range(of: "struct AboutScreen: View") else {
            return XCTFail("MineScreen/AboutScreen 缺失")
        }
        let mineBody = String(ios[mineStart.lowerBound..<aboutStruct.lowerBound])
        XCTAssertFalse(mineBody.contains("NavigationLink(\"免责声明\")"), "免责声明不得留在我的页一级")
        XCTAssertTrue(mineBody.contains("NavigationLink(\"关于\")"), "关于子页入口须存在")

        let and = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertTrue(and.contains("AboutScreen"), "Android 关于子页须存在")
    }

    func testVolumeBalanceOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Data/DataStore.swift")
        XCTAssertTrue(ios.contains("class VolumeBalanceStore"), "iOS 须有音量均衡存储")
        let iosPlayback = try Self.source("tingshu/Playback/PlaybackManager.swift")
        XCTAssertTrue(iosPlayback.contains("volumeBalanceFactor"), "iOS 播放须应用音量补偿")
        let iosSource = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(iosSource.contains("音量均衡"), "iOS 音源管理须有音量均衡 UI")

        let and = try Self.source("../../android_app/lib/ios_style/storage.dart")
        XCTAssertTrue(and.contains("volumeFactor"), "Android 须有音量均衡存储")
        let andPlayback = try Self.source("../../android_app/lib/ios_style/playback_manager.dart")
        XCTAssertTrue(andPlayback.contains("volumeFactor"), "Android 播放须应用音量补偿")
        let andSource = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(andSource.contains("音量均衡"), "Android 音源管理须有音量均衡 UI")
    }

    func testBookmarkOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Data/DataStore.swift")
        XCTAssertTrue(ios.contains("class BookmarkStore"), "iOS 须有书签存储")
        let iosPlayer = try Self.source("tingshu/UI/Player/PlayerScreen.swift")
        XCTAssertTrue(iosPlayer.contains("toggleBookmark"), "iOS 播放器须有书签按钮")

        let and = try Self.source("../../android_app/lib/ios_style/storage.dart")
        XCTAssertTrue(and.contains("toggleBookmark"), "Android 须有书签存储")
        let andPlayer = try Self.source("../../android_app/lib/ios_style/player_screen.dart")
        XCTAssertTrue(andPlayer.contains("_toggleBookmark"), "Android 播放器须有书签按钮")
    }

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
}
