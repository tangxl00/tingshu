import XCTest
@testable import tingshu

/// v2.4.2 守卫：
/// 1. 「暂不更新」内存态（双端），不持久化，当次启动有效；
/// 2. 发现页缓存 TTL 24h + 前 3 页落盘 + 下拉刷新（双端）；
/// 3. 播放器章节懒加载分页（iOS）；缓冲区间显示 + 弱网预取 + 指数退避（双端）；
/// 4. 音源管理：悦听去小字，蜻蜓FM 标注「无VIP破解」。
final class Build242FeatureTests: XCTestCase {

    // MARK: - 1. 暂不更新内存态

    func testDismissUpdateIsInMemoryBothPlatforms() throws {
        let iosMine = try Self.source("tingshu/UI/Mine/MineScreen.swift")
        XCTAssertFalse(iosMine.contains("@AppStorage(\"updateDismissedVersion\")"),
                       "iOS 暂不更新不得持久化")
        XCTAssertTrue(iosMine.contains("@State private var dismissedVersion"),
                      "iOS 暂不更新须为内存态")
        XCTAssertFalse(iosMine.contains("已暂不更新 v\\(info.displayVersion)"),
                       "手动检查同版本不再弹提醒窗")

        let andMine = try Self.source("../../android_app/lib/ios_style/mine_screen.dart")
        XCTAssertFalse(andMine.contains("_dismissedKey = 'updateDismissedVersion'"),
                       "安卓暂不更新不得持久化")
        XCTAssertTrue(andMine.contains("String _dismissedVersion = ''"),
                      "安卓暂不更新须为内存态")
        XCTAssertFalse(andMine.contains("prefs.setString(_dismissedKey"))
    }

    // MARK: - 2. 发现页缓存 TTL + 多页 + 下拉刷新

    func testDiscoverCacheTTLAndPagesBothPlatforms() throws {
        let iosCache = try Self.source("tingshu/Services/DiscoverCache.swift")
        XCTAssertTrue(iosCache.contains("static let defaultTTLSeconds: TimeInterval = 24 * 60 * 60"))
        XCTAssertTrue(iosCache.contains("func loadSectionFresh"))
        XCTAssertTrue(iosCache.contains("private struct Envelope: Codable"))

        let iosVM = try Self.source("tingshu/UI/Discover/DiscoverViewModel.swift")
        XCTAssertTrue(iosVM.contains("loadSectionFresh(currentCacheKey, ttlSeconds:"))
        XCTAssertTrue(iosVM.contains("if currentPage <= 3"), "前 3 页落盘")

        let iosScreen = try Self.source("tingshu/UI/Discover/DiscoverScreen.swift")
        XCTAssertTrue(iosScreen.contains(".refreshable { await loadCurrent() }"))

        let andCache = try Self.source("../../android_app/lib/ios_style/discover_cache.dart")
        XCTAssertTrue(andCache.contains("static const Duration ttl = Duration(hours: 24)"))
        XCTAssertTrue(andCache.contains("Future<List<AppAlbum>> loadFresh"))
        let andScreen = try Self.source("../../android_app/lib/ios_style/discover_screen.dart")
        // v2.5.7：切源竞态修复把缓存键在请求发起时捕获为局部 cacheKey，避免旧请求写错源。
        XCTAssertTrue(andScreen.contains("DiscoverCache.instance.loadFresh(cacheKey)"))
        XCTAssertTrue(andScreen.contains("final cacheKey = _cacheKey"))
        XCTAssertTrue(andScreen.contains("RefreshIndicator("))
    }

    // MARK: - 3. 播放器优化

    func testPlayerLazyBufferedAndBackoffBothPlatforms() throws {
        let sheet = try Self.source("tingshu/UI/Components/SpeedSheet.swift")
        XCTAssertTrue(sheet.contains("ChapterRanges.enabled(chapters.count)"), "章节列表按章数分段")
        XCTAssertTrue(sheet.contains("ChapterRanges.bounds(total: chapters.count, group: group)"))

        let progress = try Self.source("tingshu/UI/Components/DotProgress.swift")
        XCTAssertTrue(progress.contains("var buffered: Double = 0"), "缓冲区间显示")
        let iosPM = try Self.source("tingshu/Playback/PlaybackManager.swift")
        XCTAssertTrue(iosPM.contains("var bufferedFraction: Double"))
        XCTAssertTrue(iosPM.contains("static func prefetchAheadCount(consecutiveFailures: Int)"))
        XCTAssertTrue(iosPM.contains("static func retryDelayMs(attempt: Int)"))
        XCTAssertTrue(iosPM.contains("aheadCount: Int = prefetchAheadCount"))

        let andPM = try Self.source("../../android_app/lib/ios_style/playback_manager.dart")
        XCTAssertTrue(andPM.contains("static int prefetchAheadCountFor(int consecutiveFailures)"))
        XCTAssertTrue(andPM.contains("static int retryDelayMs(int attempt)"))
        XCTAssertTrue(andPM.contains("aheadCount: prefetchAheadCountFor(failureHint)"))
        XCTAssertTrue(andPM.contains("_retryAttempt = 0; // v2.4.2"))
    }

    // MARK: - 4. 音源管理小字

    func testSourceManageNotesBothPlatforms() throws {
        let ios = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.YTYSXS, name: \"悦听\", note: nil)"),
                      "悦听小字须移除")
        XCTAssertTrue(ios.contains("Row(id: SourceRegistry.QINGTING, name: \"蜻蜓FM\", note: \"无VIP破解\")"))

        let and = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertTrue(and.contains("(id: SourceRegistry.ytysxs, name: '悦听', note: null)"))
        XCTAssertTrue(and.contains("note: '无VIP破解'"))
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
