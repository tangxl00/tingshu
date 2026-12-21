import XCTest
@testable import tingshu

/// v2.4.1 守卫：
/// 1. teller 喜马用户可见入口移除（发现下拉/搜索/音源管理/启动预热），存量路由保留；
/// 2. 悦听索引扩充到 254 本且双端一致、标题简体；
/// 3. 悦听详情落盘缓存 24h、playlist 并行（上限 3、保序）、失败短缓存 5min；
/// 4. 悦听索引远程更新（云函数端点 + 双端每日检查 + 失败回退随包）。
final class Build241FeatureTests: XCTestCase {

    // MARK: - 1. teller 喜马入口移除（存量路由保留）

    func testTellerXimalayaEntrancesRemovedBothPlatforms() throws {
        let iosReg = try Self.source("tingshu/Services/SourceRegistry.swift")
        XCTAssertTrue(iosReg.contains("static let discoverSources: [String] = [BILI, TINGYOU, YTYSXS, CHILDREN, QINGTING]"))
        XCTAssertFalse(iosReg.contains("TINGYOU_XIMALAYA, QINGTING]"))

        let store = try Self.source("tingshu/Data/DataStore.swift")
        XCTAssertFalse(store.contains("SourceRegistry.TINGYOU_XIMALAYA,"))

        let catalog = try Self.source("tingshu/Services/DiscoverCatalog.swift")
        XCTAssertFalse(catalog.contains("(SourceRegistry.TINGYOU_XIMALAYA, \"喜马拉雅\")"))

        let manage = try Self.source("tingshu/UI/Mine/SourceManageScreen.swift")
        XCTAssertFalse(manage.contains("Row(id: SourceRegistry.TINGYOU_XIMALAYA"))

        let preload = try Self.source("tingshu/Services/LaunchPreloader.swift")
        XCTAssertFalse(preload.contains("SourceRegistry.TINGYOU_XIMALAYA"))

        let andReg = try Self.source("../../android_app/lib/ios_style/source_registry.dart")
        XCTAssertFalse(andReg.contains("tingyouXimalaya,"))
        XCTAssertFalse(andReg.contains(", tingyouXimalaya,"))
        let andManage = try Self.source("../../android_app/lib/ios_style/source_manage_screen.dart")
        XCTAssertFalse(andManage.contains("id: SourceRegistry.tingyouXimalaya"))
        let andSplash = try Self.source("../../android_app/lib/ios_style/splash_screen.dart")
        XCTAssertFalse(andSplash.contains("SourceRegistry.tingyouXimalaya"))

        // 存量路由/适配器保留（供存量书架兼容）
        let router = try Self.source("tingshu/Services/SourceRouter.swift")
        XCTAssertTrue(router.contains("case SourceRegistry.TINGYOU_XIMALAYA:"))
    }

    // MARK: - 2. 悦听索引扩充 + 双端一致 + 简体

    func testYtysxsIndexExpandedAndSynced() throws {
        let ios = try Self.source("tingshu/Resources/ytysxs_index.txt")
        let android = try Self.source("../../android_app/assets/ytysxs_index.txt")
        XCTAssertEqual(ios, android, "双端悦听索引须逐字节一致")
        let lines = ios.split(separator: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 254, "悦听索引须扩到 254 本")
        XCTAssertTrue(lines.allSatisfy { $0.split(separator: "|", omittingEmptySubsequences: false).count >= 4 },
                      "每行须为 4 段 bookId|title|cover|category")
        // 标题简体：不得含常见繁体字
        XCTAssertFalse(ios.contains("有聲書"), "标题须为简体")
        XCTAssertFalse(ios.contains("小說"), "标题须为简体")
    }

    // MARK: - 3. 悦听加速与稳定性

    func testYtysxsDetailDiskCache() throws {
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("struct YtysxsDetail: Codable"))
        XCTAssertTrue(ios.contains("func loadDetail(bookId: Int64, ttl: TimeInterval)"))
        XCTAssertTrue(ios.contains("diskCache.loadDetail(bookId: albumId"))
        let android = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(android.contains("YtysxsDetail.fromJson"))
        XCTAssertTrue(android.contains("_loadDetailDisk(albumId)"))
    }

    func testYtysxsPlaylistParallelAndFailureCache() throws {
        let ios = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(ios.contains("static let playlistConcurrency = 3"))
        XCTAssertTrue(ios.contains("withThrowingTaskGroup"))
        XCTAssertTrue(ios.contains("static let failureCacheTTLSeconds: TimeInterval = 5 * 60"))
        XCTAssertTrue(ios.contains("recentFailure(albumId: albumId)"))
        let android = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(android.contains("static const int playlistConcurrency = 3"))
        XCTAssertTrue(android.contains("_fetchPlaylistsParallel"))
        XCTAssertTrue(android.contains("static const int failureCacheTTLSeconds = 5 * 60"))
        XCTAssertTrue(android.contains("_recentFailure(albumId)"))
    }

    // MARK: - 4. 索引远程更新

    func testYtysxsIndexRemoteUpdate() throws {
        let cloud = try Self.source("../../tingyou-update-proxy/index.js")
        XCTAssertTrue(cloud.contains("path === '/ytysxs-index'"))
        XCTAssertTrue(cloud.contains("YTYSXS_INDEX_PATH = 'stats/ytysxs_index.txt'"))

        let updater = try Self.source("tingshu/Services/YtysxsIndexUpdater.swift")
        XCTAssertTrue(updater.contains("/ytysxs-index"))
        XCTAssertTrue(updater.contains("let checkInterval: TimeInterval = 24 * 3600"))

        let adapter = try Self.source("tingshu/Services/YtysxsAdapter.swift")
        XCTAssertTrue(adapter.contains("diskCache.loadIndexOverride()"))

        let andUpdater = try Self.source("../../android_app/lib/ios_style/ytysxs_index_updater.dart")
        XCTAssertTrue(andUpdater.contains("/ytysxs-index"))
        XCTAssertTrue(andUpdater.contains("_checkIntervalSeconds = 24 * 3600"))
        let andSource = try Self.source("../../android_app/lib/ios_style/ytysxs_source.dart")
        XCTAssertTrue(andSource.contains("_loadIndexOverride()"))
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
