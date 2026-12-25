import XCTest
@testable import tingshu

/// 播放器控制行 5 键 + 锁屏 3 键（上章/播放/下章）：双端对称落点守卫。
/// 只校验结构，不锁版本号、不锁 README。
final class Build109FeatureTests: XCTestCase {

    func testPlayerSeekButtonsBetweenChapterControlsOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Player/PlayerScreen.swift")
        XCTAssertTrue(ios.contains("player_previous_chapter"), "iOS 须有上一章按钮锚点")
        XCTAssertTrue(ios.contains("player_seek_back_15"), "iOS 须有后退 15 秒按钮锚点")
        XCTAssertTrue(ios.contains("seekRelative(-Int64(step * 1000))"), "iOS 后退按钮须使用设置的秒数")
        XCTAssertTrue(ios.contains("player_seek_forward_15"), "iOS 须有前进 15 秒按钮锚点")
        XCTAssertTrue(ios.contains("seekRelative(Int64(step * 1000))"), "iOS 前进按钮须使用设置的秒数")
        XCTAssertTrue(ios.contains("player_next_chapter"), "iOS 须有下一章按钮锚点")
        XCTAssertTrue(ios.contains("private var step = 15"))
        let back = ios.range(of: "player_seek_back_15")!
        let fwd = ios.range(of: "player_seek_forward_15")!
        let prev = ios.range(of: "player_previous_chapter")!
        let next = ios.range(of: "player_next_chapter")!
        XCTAssertTrue(prev.lowerBound < back.lowerBound && back.lowerBound < fwd.lowerBound && fwd.lowerBound < next.lowerBound,
                      "iOS 15 秒按钮须位于上/下章之间")

        let and = try Self.source("../../android_app/lib/ios_style/player_screen.dart")
        let store = try Self.source("../../android_app/lib/ios_style/storage.dart")
        XCTAssertTrue(store.contains("getInt('seek_step') ?? 15"))
        XCTAssertTrue(and.contains("player_seek_back_15"), "Android 须有后退 15 秒按钮锚点")
        XCTAssertTrue(and.contains("pm.seekRelative(-step * 1000)"), "Android 后退按钮须使用设置的秒数")
        XCTAssertTrue(and.contains("player_seek_forward_15"), "Android 须有前进 15 秒按钮锚点")
        XCTAssertTrue(and.contains("pm.seekRelative(step * 1000)"), "Android 前进按钮须使用设置的秒数")
        XCTAssertTrue(and.contains("Icons.skip_previous"), "Android 须保留上一章")
        XCTAssertTrue(and.contains("Icons.skip_next"), "Android 须保留下一章")
    }

    func testLockScreenChapterCommandsEnabledOnIOS() throws {
        let pm = try Self.source("tingshu/Playback/PlaybackManager.swift")
        XCTAssertTrue(pm.contains("previousTrackCommand.isEnabled = true"), "iOS 锁屏上一章命令须显式启用")
        XCTAssertTrue(pm.contains("nextTrackCommand.isEnabled = true"), "iOS 锁屏下一章命令须显式启用")
        XCTAssertTrue(pm.contains("skipForwardCommand.isEnabled = false"), "iOS 锁屏不得暴露前进 15 秒按钮")
        XCTAssertTrue(pm.contains("skipBackwardCommand.isEnabled = false"), "iOS 锁屏不得暴露后退 15 秒按钮")
        XCTAssertFalse(pm.contains("skipForwardCommand.isEnabled = true"), "旧 15 秒按钮开关必须移除")
        XCTAssertFalse(pm.contains("skipBackwardCommand.isEnabled = true"), "旧 15 秒按钮开关必须移除")
        XCTAssertFalse(pm.contains("skipForwardCommand.preferredIntervals"), "15 秒间隔声明必须移除")
        XCTAssertFalse(pm.contains("skipBackwardCommand.preferredIntervals"), "15 秒间隔声明必须移除")
    }

    func testLockScreenControlsOnAndroid() throws {
        let h = try Self.source("../../android_app/lib/ios_style/audio_handler.dart")
        XCTAssertTrue(h.contains("MediaControl.skipToPrevious"), "Android 锁屏须有上一章")
        XCTAssertTrue(h.contains("MediaControl.play"), "Android 锁屏须有播放暂停")
        XCTAssertTrue(h.contains("MediaControl.skipToNext"), "Android 锁屏须有下一章")
        XCTAssertFalse(h.contains("MediaControl.rewind"), "Android 锁屏不得暴露后退 15 秒")
        XCTAssertFalse(h.contains("MediaControl.fastForward"), "Android 锁屏不得暴露前进 15 秒")
        XCTAssertTrue(h.contains("MediaAction.skipToPrevious"), "Android 系统控件须声明上一章")
        XCTAssertTrue(h.contains("MediaAction.skipToNext"), "Android 系统控件须声明下一章")
        XCTAssertFalse(h.contains("MediaAction.seekForward"), "Android 系统控件不得声明前进 15 秒")
        XCTAssertFalse(h.contains("MediaAction.seekBackward"), "Android 系统控件不得声明后退 15 秒")
        XCTAssertFalse(h.contains("seekRelative(15000)"), "Android 锁屏不得保留 15 秒前进实现")
        XCTAssertFalse(h.contains("seekRelative(-15000)"), "Android 锁屏不得保留 15 秒后退实现")
        XCTAssertTrue(h.contains("androidCompactActionIndices: const [0, 1, 2]"), "紧凑控件须为 3 键")
    }

    private static func source(_ rel: String) throws -> String {
        let fileURL = URL(fileURLWithPath: #filePath)
        let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }
}
