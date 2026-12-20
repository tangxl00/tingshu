import XCTest
@testable import tingshu

private struct Boom: Error {}

/// 增强 5.1 验收：发现页缓存写入与「优先读缓存」路径（协议注入假数据源）。
final class DiscoverCacheTests: XCTestCase {

    // MARK: - 假件

    /// 假数据源：可配置延迟，用于观测「缓存先行渲染 → 后台刷新替换」的中间态。
    /// build 21：协议新增 discoverCategory（发现页多源），假件同步补齐（rank 路径不受影响）。
    final class FakeDiscoverSource: DiscoverDataLoading, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var loadCount = 0
        var delayNanos: UInt64 = 0
        var result = PagedResult<Album>(items: [], hasMore: false)

        func loadRank(section: String, page: Int) async throws -> PagedResult<Album> {
            if delayNanos > 0 { try await Task.sleep(nanoseconds: delayNanos) }
            lock.lock(); defer { lock.unlock() }
            loadCount += 1
            return result
        }

        func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
            if delayNanos > 0 { try await Task.sleep(nanoseconds: delayNanos) }
            return (result.items, result.hasMore)
        }
    }

    /// 假缓存：内存字典实现。
    final class FakeCache: DiscoverCacheStore, @unchecked Sendable {
        private let lock = NSLock()
        var storage: [String: [Album]] = [:]
        private(set) var removeAllCount = 0

        func saveSection(_ section: String, albums: [Album]) throws {
            lock.lock(); defer { lock.unlock() }
            storage[section] = albums
        }
        func loadSection(_ section: String) -> [Album]? {
            lock.lock(); defer { lock.unlock() }
            return storage[section]
        }
        func removeAll() {
            lock.lock(); defer { lock.unlock() }
            storage.removeAll(keepingCapacity: false)
            removeAllCount += 1
        }
    }

    struct FailingSource: DiscoverDataLoading {
        func loadRank(section: String, page: Int) async throws -> PagedResult<Album> { throw Boom() }
        func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) { throw Boom() }
    }

    /// build 24：按页号可配置失败的假件（loadMore 失败反馈 / 重试恢复测试用）。
    final class FlakyDiscoverSource: DiscoverDataLoading, @unchecked Sendable {
        var failPages: Set<Int> = []
        var result = PagedResult<Album>(items: [], hasMore: false)

        func loadRank(section: String, page: Int) async throws -> PagedResult<Album> {
            if failPages.contains(page) { throw Boom() }
            return result
        }
        func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
            if failPages.contains(page) { throw Boom() }
            return (result.items, result.hasMore)
        }
    }

    // MARK: - 用例

    /// 启动先渲染缓存数据，网络返回后被静默刷新替换。
    func testLoadRankRendersCacheFirstThenRefreshes() async {
        let cachedAlbum = makeAlbum(id: 1, title: "缓存书")
        let freshAlbum = makeAlbum(id: 2, title: "新数据书")
        let source = FakeDiscoverSource()
        source.result = PagedResult(items: [freshAlbum], hasMore: false)
        source.delayNanos = 80_000_000 // 80ms，留出观测中间态的窗口
        let cache = FakeCache()
        cache.storage["tingyou|recommend"] = [cachedAlbum]

        let vm = DiscoverViewModel()
        vm.attach(loader: source, cache: cache)

        let task = Task { await vm.loadRank(section: "recommend") }

        // build 20 必修 6：自旋等待改 expectation——慢机不再因固定迭代上限提前跳出误判。
        // 等待「列表第一次非空」这件事本身，超时兜底 5s；非空即断言此刻内容是缓存数据。
        let cacheRendered = expectation(description: "网络返回前列表应先渲染缓存数据")
        let observer = Task {
            while vm.albums.isEmpty { await Task.yield() }
            cacheRendered.fulfill()
        }
        await fulfillment(of: [cacheRendered], timeout: 5)
        observer.cancel()
        XCTAssertEqual(vm.albums.map(\.title), ["缓存书"], "等待网络期间应先显示缓存数据")

        _ = await task.value

        // 终态：被新数据替换，并写回缓存
        XCTAssertEqual(vm.albums.map(\.title), ["新数据书"])
        XCTAssertEqual(cache.storage["tingyou|recommend"]?.map(\.title), ["新数据书"], "新数据应写回缓存")
        XCTAssertEqual(source.loadCount, 1)
    }

    /// 无缓存时正常走网络并写入缓存。
    func testLoadRankWritesCacheOnSuccess() async {
        let album = makeAlbum(id: 3, title: "网络书")
        let source = FakeDiscoverSource()
        source.result = PagedResult(items: [album], hasMore: false)
        let cache = FakeCache()

        let vm = DiscoverViewModel()
        vm.attach(loader: source, cache: cache)
        await vm.loadRank(section: "hot")

        XCTAssertEqual(vm.albums.map(\.title), ["网络书"])
        XCTAssertEqual(cache.storage["tingyou|hot"]?.map(\.title), ["网络书"])
    }

    /// 网络失败时保留缓存内容不清屏。
    func testLoadRankKeepsCachedDataWhenRefreshFails() async {
        let failing = FailingSource()
        let cache = FakeCache()
        cache.storage["tingyou|recommend"] = [makeAlbum(id: 9, title: "缓存书")]

        let vm = DiscoverViewModel()
        vm.attach(loader: failing, cache: cache)
        await vm.loadRank(section: "recommend")

        XCTAssertEqual(vm.albums.map(\.title), ["缓存书"], "刷新失败不应清掉缓存渲染的内容")
    }

    /// 磁盘缓存（临时目录）：写入-读回循环 + 未命中返回 nil。
    func testDiskCacheRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiscoverCacheTests-\(UUID().uuidString)", isDirectory: true)
        let disk = DiskDiscoverCache(directory: dir)
        XCTAssertNil(disk.loadSection("recommend"), "未写入前应返回 nil")

        let albums = [makeAlbum(id: 1, title: "A"), makeAlbum(id: 2, title: "B")]
        try disk.saveSection("recommend", albums: albums)

        let loaded = disk.loadSection("recommend")
        XCTAssertEqual(loaded?.map(\.title), ["A", "B"], "写入后应能读回相同数据")
        XCTAssertEqual(loaded?.first?.source, "tingyou")

        disk.removeAll()
        XCTAssertNil(disk.loadSection("recommend"), "清空后应返回 nil")
        try? FileManager.default.removeItem(at: dir)
    }

    /// 磁盘缓存大小控制：超限触发淘汰路径且不崩溃。
    func testDiskCacheEvictsWhenOverCap() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiscoverCacheTests-\(UUID().uuidString)", isDirectory: true)
        // 上限 1 字节 → 任何写入都会触发淘汰路径
        let disk = DiskDiscoverCache(directory: dir, maxTotalBytes: 1)
        try disk.saveSection("recommend", albums: [makeAlbum(id: 1, title: "A")])
        // 总量已超限：读取不崩溃即可（最新文件可能已被淘汰）
        _ = disk.loadSection("recommend")
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - build 24（存量 P2：loadMore 失败反馈 / 缓存孤儿清理）

    /// loadMore 失败：置轻量反馈态、已加载列表不清空、hasMore 保留（可重试）。
    func testLoadMoreFailureSetsFeedbackAndKeepsLoadedList() async {
        let source = FlakyDiscoverSource()
        source.result = PagedResult(items: [makeAlbum(id: 1, title: "第1页书")], hasMore: true)

        let vm = DiscoverViewModel()
        vm.attach(loader: source, cache: nil)
        await vm.load(target: .tingyouRank(section: "recommend"))
        XCTAssertEqual(vm.albums.count, 1)
        XCTAssertTrue(vm.hasMore)

        source.failPages = [2]
        await vm.loadMore()

        XCTAssertTrue(vm.loadMoreFailed, "loadMore 失败应置用户可见反馈态")
        XCTAssertEqual(vm.albums.map(\.title), ["第1页书"], "loadMore 失败不应清空已加载列表")
        XCTAssertTrue(vm.hasMore, "hasMore 保留才有重试入口")
        XCTAssertNil(vm.loadError, "loadMore 失败不应整页报错（与 loadError 分离）")
    }

    /// loadMore 失败后重试：页码已回退（重试打同一页），成功后反馈态清除。
    func testLoadMoreRetryRecoversAfterFailure() async {
        let source = FlakyDiscoverSource()
        source.result = PagedResult(items: [makeAlbum(id: 1, title: "第1页书")], hasMore: true)

        let vm = DiscoverViewModel()
        vm.attach(loader: source, cache: nil)
        await vm.load(target: .tingyouRank(section: "recommend"))

        source.failPages = [2]
        await vm.loadMore()
        XCTAssertTrue(vm.loadMoreFailed)

        // 页码 3 仍失败：若失败时未回退页码，重试会打第 3 页而再次失败
        source.failPages = [3]
        source.result = PagedResult(items: [makeAlbum(id: 2, title: "第2页书")], hasMore: false)
        await vm.loadMore()

        XCTAssertFalse(vm.loadMoreFailed, "重试成功后反馈态应清除")
        XCTAssertEqual(vm.albums.map(\.title), ["第1页书", "第2页书"], "重试成功应追加到已加载列表")
        XCTAssertFalse(vm.hasMore)
    }

    /// 磁盘缓存孤儿清理：init 传入合法键前缀后，旧多源键文件被删，
    /// 合法键文件与非 rank-*.json 形态文件保留。
    func testDiskCachePrunesOrphanKeysOnInit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiscoverCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fm = FileManager.default

        // 预置三种文件：合法键 / build 21 多源孤儿键 / 非 rank 形态
        let validFile = dir.appendingPathComponent("rank-tingyou|recommend.json")
        let orphanFile = dir.appendingPathComponent("rank-ting15|玄幻.json")
        let metaFile = dir.appendingPathComponent(".metadata")
        try Data("[]".utf8).write(to: validFile)
        try Data("[]".utf8).write(to: orphanFile)
        try Data("{}".utf8).write(to: metaFile)

        _ = DiskDiscoverCache(directory: dir, validKeyPrefixes: ["tingyou|"])

        XCTAssertTrue(fm.fileExists(atPath: validFile.path), "命中合法前缀的缓存文件应保留")
        XCTAssertFalse(fm.fileExists(atPath: orphanFile.path), "旧多源键孤儿文件应被清理")
        XCTAssertTrue(fm.fileExists(atPath: metaFile.path), "非 rank-*.json 形态的文件不应被清理")
        try? fm.removeItem(at: dir)
    }

    /// v2.5.4：切换目标时立即显示目标缓存，不等网络返回、不残留旧源列表。
    func testSwitchTargetAppliesFreshCacheBeforeNetwork() async {
        let cached = makeAlbum(id: 10, title: "B站缓存")
        let source = FakeDiscoverSource()
        source.delayNanos = 120_000_000
        source.result = PagedResult(items: [makeAlbum(id: 11, title: "B站网络")], hasMore: false)
        let cache = FakeCache()
        cache.storage["bilibili|cat"] = [cached]
        let vm = DiscoverViewModel()
        vm.attach(loader: source, cache: cache)
        await vm.load(target: .category(src: "tingyou", categoryId: "recommend"))

        let task = Task { await vm.load(target: .category(src: "bilibili", categoryId: "cat")) }
        let rendered = expectation(description: "切源立即显示目标缓存")
        let observer = Task {
            while vm.albums.first?.title != "B站缓存" { await Task.yield() }
            rendered.fulfill()
        }
        await fulfillment(of: [rendered], timeout: 5)
        observer.cancel()
        _ = await task.value
        XCTAssertEqual(vm.albums.map(\.title), ["B站网络"])
    }

    /// v2.5.4：预热写入缓存，后续切源可直接命中。
    func testPrewarmFillsCache() async {
        let album = makeAlbum(id: 12, title: "预热书")
        let source = FakeDiscoverSource()
        source.result = PagedResult(items: [album], hasMore: false)
        let cache = FakeCache()
        let vm = DiscoverViewModel()
        vm.attach(loader: source, cache: cache)
        await vm.prewarm(targets: [.category(src: "qtfm", categoryId: "hot")])
        XCTAssertEqual(cache.storage["qtfm|hot"]?.map(\.title), ["预热书"])
    }

    // MARK: - 辅助

    private func makeAlbum(id: Int64, title: String) -> Album {
        Album(albumId: id, title: title, author: nil, teller: nil, coverUrl: nil,
              intro: nil, category: nil, categoryId: nil, type: nil, typeId: nil,
              status: nil, chapterCount: nil, updatedAt: nil, playCount: nil,
              available: nil, source: "tingyou", detailPath: nil)
    }
}
