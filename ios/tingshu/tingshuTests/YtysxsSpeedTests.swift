import XCTest
@testable import tingshu

/// 悦听加速守卫（双端同构）：防止 5 项加速措施被后续改动回退。
/// 1. 章节列表 24h 磁盘缓存 + forceRefresh；
/// 2. 详情解析后后台预取；
/// 3. 专用 8s 超时 / 1 次连接重试；
/// 4. 详情失败索引占位；
/// 5. gzip 传输（iOS 由 URLSession 默认处理，Android 显式解压）。
final class YtysxsSpeedTests: XCTestCase {

    private static func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testChapterDiskCacheOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("final class YtysxsDiskCache"), "iOS 须有章节磁盘缓存")
        XCTAssertTrue(ios.contains("diskCacheTTLSeconds: TimeInterval = 24 * 3600"))
        XCTAssertTrue(ios.contains("func chapters(albumId: Int64, forceRefresh: Bool = false)"))
        XCTAssertTrue(ios.contains("diskCache.save(bookId: albumId, tracks: tracks)"))

        let and = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(and.contains("static const int diskCacheTTLSeconds = 24 * 3600"))
        XCTAssertTrue(and.contains("static const String cacheDirName = 'ytysxs_cache'"))
        XCTAssertTrue(and.contains("Future<void> _saveDisk(int bookId, List<YtysxsTrack> tracks)"))
        XCTAssertTrue(and.contains("chapters(int albumId, {bool forceRefresh = false})"))

        let iosCleaner = try Self.source("tingshu/Services/CacheCleaner.swift")
        XCTAssertTrue(iosCleaner.contains("YtysxsCache"), "iOS 清缓存须覆盖悦听章节缓存")
        let andCleaner = try Self.source("../../android_app/lib/ios_style/cache_cleaner.dart")
        XCTAssertTrue(andCleaner.contains("ytysxs_cache"), "Android 清缓存须覆盖悦听章节缓存")
    }

    func testPrefetchAfterDetailOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("schedulePrefetch(albumId: albumId)"), "详情后须触发预取")
        XCTAssertTrue(ios.contains("prefetchStarted: Set<Int64>"), "预取须去重")
        XCTAssertTrue(ios.contains("Task { [weak self] in"), "预取不得阻塞详情上屏")

        let and = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(and.contains("_schedulePrefetch(albumId);"))
        XCTAssertTrue(and.contains("final Set<int> _prefetchStarted"))
        XCTAssertTrue(and.contains("unawaited("))
    }

    func testTunedTransportBudgetOnBothPlatforms() throws {
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("static let requestTimeout: TimeInterval = 8"))
        XCTAssertTrue(ios.contains("connectionMaxRetries: 1"))
        XCTAssertTrue(ios.contains("retry: Self.transportRetry"), "须用悦听专用重试预算")
        XCTAssertTrue(ios.contains("timeout: Self.requestTimeout"), "须覆盖全局 15s 超时")

        let client = try Self.source("tingshu/Network/APIClient.swift")
        XCTAssertTrue(client.contains("timeout: TimeInterval? = nil"), "fetchHTML 须支持单次超时覆盖")
        XCTAssertTrue(client.contains("if let timeout { req.timeoutInterval = timeout }"))

        let and = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(and.contains("connectTimeout: const Duration(seconds: 8)"))
        XCTAssertTrue(and.contains("static const int maxAttempts = 2"))
        XCTAssertTrue(and.contains("Duration(milliseconds: 500)"))
    }

    func testIndexFallbackForDetailFailureOnBothPlatforms() throws {
        let iosRouter = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(iosRouter.contains("await ytysxsAdapter.indexRow(bookId: albumId)"))
        XCTAssertTrue(iosRouter.contains("Self.albumFromYtysxs(row, available: false)"))
        let iosAdapter = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(iosAdapter.contains("func indexRow(bookId: Int64) -> IndexRow?"))

        let andRouter = try Self.source("../../android_app/lib/ios_style/source_router.dart")
        XCTAssertTrue(andRouter.contains("await _ytysxs.indexRow(album.albumId)"))
        XCTAssertTrue(andRouter.contains("available: false"))
        let andAdapter = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(andAdapter.contains("Future<YtysxsIndexRow?> indexRow(int bookId)"))
    }

    func testGzipAndPullToRefreshOnBothPlatforms() throws {
        let and = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(and.contains("'Accept-Encoding': 'gzip, deflate'"))
        XCTAssertTrue(and.contains("gzip.decode(bytes)"), "Android 须手动解压 gzip")
        // iOS：URLSession 默认发送 Accept-Encoding 并自动解压，不得覆盖该头
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("URLSession 默认带 Accept-Encoding 并自动解压 gzip"))

        let iosAlbum = try Self.source("tingshu/UI/Album/AlbumScreen.swift")
        XCTAssertTrue(iosAlbum.contains(".refreshable {"), "iOS 须支持下拉强制刷新")
        XCTAssertTrue(iosAlbum.contains("loadChapters(forceRefresh: true)"))
        let andAlbum = try Self.source("../../android_app/lib/ios_style/album_screen.dart")
        XCTAssertTrue(andAlbum.contains("RefreshIndicator("))
        XCTAssertTrue(andAlbum.contains("_load(forceRefresh: true)"))
    }

    /// 站点 AudioIgniter 的 REST 端点实测 401，查询式 URL 才是可用出口；防止后续误改。
    func testQueryStylePlaylistURLKept() throws {
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("audioigniter_playlist_id=(\\d+)"))
        let and = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(and.contains("audioigniter_playlist_id="))
        XCTAssertFalse(and.contains("wp-json/audioigniter/v1/playlist"))
    }
}
