import XCTest
import SwiftData
@testable import tingshu

/// Bug 2 验收：播放历史按 (src, albumId) upsert、收藏写/删/复查（内存容器）。
final class HistoryAndFavoriteTests: XCTestCase {

    private var container: ModelContainer!
    private var repo: AlbumRepository!

    override func setUp() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        container = try ModelContainer(
            for: FavoriteModel.self, HistoryModel.self,
            ImportedBookModel.self, ImportedChapterModel.self,
            configurations: config)
        repo = await MainActor.run {
            AlbumRepository(apiClient: APIClient(), modelContext: self.container.mainContext)
        }
    }

    // MARK: - 历史 upsert

    /// 同一本书多次上报只保留一条记录，字段更新为最新。
    func testRecordHistoryUpsertsSameBook() async throws {
        let album = makeAlbum(id: 100, title: "医手遮天")
        let ch1 = Chapter(chapterId: 1, index: 0, title: "第01集", durationSec: 1800)
        let ch2 = Chapter(chapterId: 2, index: 1, title: "第02集", durationSec: 1750)

        await repo.recordHistory(album: album, chapter: ch1, positionMs: 1_000, durationMs: 1_800_000)
        await repo.recordHistory(album: album, chapter: ch2, positionMs: 2_000, durationMs: 1_750_000)

        let (count, latest) = try await fetchHistory(albumId: 100)
        XCTAssertEqual(count, 1, "同一本书应只保留一条历史记录")
        XCTAssertEqual(latest?.chapterTitle, "第02集", "应更新为最新章节")
        XCTAssertEqual(latest?.positionMs, 2_000, "应更新为最新进度")
        XCTAssertEqual(latest?.albumTitle, "医手遮天")
    }

    /// 不同书的记录互不影响。
    func testRecordHistoryDifferentBooksInsertSeparately() async throws {
        let a = makeAlbum(id: 201, title: "书A")
        let b = makeAlbum(id: 202, title: "书B")
        let ch = Chapter(chapterId: 1, index: 0, title: "第01集", durationSec: 1800)

        await repo.recordHistory(album: a, chapter: ch, positionMs: 100, durationMs: 1)
        await repo.recordHistory(album: b, chapter: ch, positionMs: 200, durationMs: 1)

        let (countA, _) = try await fetchHistory(albumId: 201)
        let (countB, _) = try await fetchHistory(albumId: 202)
        XCTAssertEqual(countA, 1)
        XCTAssertEqual(countB, 1)
        let total = try await historyTotal()
        XCTAssertEqual(total, 2, "两本书应有两条独立记录")
    }

    @MainActor
    func testClearHistoryRetainsShelfResumeAndFinishedChaptersAfterReload() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = ListeningLibrary(defaults: defaults)
        let ctx = container.mainContext
        let repository = AlbumRepository(apiClient: APIClient(), modelContext: ctx, library: library)
        let favorite = FavoriteModel(src: "tingyou", albumId: 42, title: "同名书", lastChapterIdx: 5)
        ctx.insert(favorite)
        ctx.insert(FavoriteModel(src: "bili", albumId: 80, title: "仅有已听标记"))
        for src in ["tingyou", "bili"] {
            // 旧版记录没有可见性字段。不同音源的相同书号不可混淆。
            ctx.insert(HistoryModel(src: src, albumId: 42, albumTitle: "同名书", chapterIdx: 5,
                                    chapterTitle: "第五章", positionMs: 45678, durationMs: 200000,
                                    detailPath: "/books/42", updatedAt: 1000))
            library.finish(4, in: "\(src):42")
        }
        library.finish(7, in: "bili:80")
        library.toggle(ListeningMark(chapter: 5, title: "第五章", position: 3000), in: "tingyou:42")
        try ctx.save()
        let visible = FetchDescriptor<HistoryModel>(predicate: HistoryModel.visibleHistory)
        XCTAssertEqual(try ctx.fetchCount(visible), 2)
        let cleared = try await repository.clearAllHistories()
        let repeated = try await repository.clearAllHistories()
        XCTAssertEqual(cleared, 2)
        XCTAssertEqual(repeated, 0)

        let newContext = ModelContext(container)
        XCTAssertEqual(try newContext.fetchCount(visible), 0)
        XCTAssertEqual(try newContext.fetchCount(FetchDescriptor<FavoriteModel>()), 2)
        let rows = try newContext.fetch(FetchDescriptor<HistoryModel>())
        XCTAssertEqual(rows.count, 1)
        let saved = try XCTUnwrap(rows.first)
        XCTAssertEqual(HistorySnapshot(saved), HistorySnapshot(src: "tingyou", albumId: 42,
            chapterIdx: 5, chapterTitle: "第五章", positionMs: 45678, durationMs: 200000,
            updatedAt: 1000, detailPath: "/books/42"))
        let plan = OpenResumePlanner.plan(album: favorite.toAlbum(),
            chapters: [Chapter(chapterId: 5, index: 5, title: "第五章", durationSec: 200)],
            snapshot: HistorySnapshot(saved), anchor: nil, isPlaying: false)
        XCTAssertEqual(plan?.startPosMs, 45678)
        XCTAssertEqual(favorite.lastChapterIdx, 5)
        let reloaded = ListeningLibrary(defaults: defaults)
        XCTAssertEqual(reloaded.completed("tingyou:42"), [4])
        XCTAssertEqual(reloaded.completed("bili:80"), [7])
        XCTAssertTrue(reloaded.completed("bili:42").isEmpty)
        XCTAssertEqual(reloaded.bookmarks("tingyou:42").first?.position, 3000)
    }

    @MainActor
    func testClearedPlaybackSessionUpdatesOnlyShelfResumeUntilNextPlayOrChapter() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ctx = container.mainContext
        let repository = AlbumRepository(apiClient: APIClient(), modelContext: ctx,
                                         library: ListeningLibrary(defaults: defaults))
        let pm = PlaybackManager(playbackRepository: nil, skipStore: SkipSettingsStore(defaults: defaults))
        pm.historyRecorder = repository
        func drain() async throws {
            for _ in 0..<400 {
                if pm.isHistoryWriteIdle { return }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            XCTFail("历史写入尚未完成")
        }
        let book = makeAlbum(id: 101, title: "书架")
        let other = makeAlbum(id: 102, title: "未收藏")
        let chapters = [Chapter(chapterId: 1, index: 1, title: "上", durationSec: 120),
                        Chapter(chapterId: 2, index: 2, title: "下", durationSec: 120)]
        let visible = FetchDescriptor<HistoryModel>(predicate: HistoryModel.visibleHistory)
        await repository.addFavorite(album: book)
        pm.prepareQueue(album: book, chapters: chapters, startIdx: 1, startPosMs: 1234)
        try await drain()
        try await repository.clearAllHistories()
        pm.pause()
        try await drain()
        pm.enqueueHistoryForTesting(album: book, chapter: chapters[0], positionMs: 5555, durationMs: 120000)
        try await drain()
        pm.enqueueHistoryForTesting(album: other, chapter: chapters[0], positionMs: 9000, durationMs: 120000)
        try await drain()
        XCTAssertEqual(try ctx.fetchCount(visible), 0)
        let saved = try ctx.fetch(FetchDescriptor<HistoryModel>())
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.positionMs, 5555)
        pm.play()
        pm.pause()
        try await drain()
        XCTAssertEqual(try ctx.fetch(visible).map(\.albumId), [101])
        try await repository.clearAllHistories()
        pm.nextChapter()
        try await drain()
        XCTAssertEqual(try ctx.fetch(visible).map(\.chapterIdx), [2])
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<HistoryModel>()), 1)
    }

    @MainActor
    func testBackupKeepsClearedProgressHiddenEvenWhenTimestampsMatch() async throws {
        let ctx = container.mainContext
        let legacy = Data(#"""
        {"version":1,"favorites":[],"histories":[{"source":"bili","albumId":42,"albumTitle":"书","chapterIdx":1,"chapterTitle":"序","positionMs":456,"durationMs":100000,"updatedAt":1000}],"books":[]}
        """#.utf8)
        let archive = try JSONDecoder().decode(LibraryArchive.self, from: legacy)
        try archive.merge(ctx)
        let visible = FetchDescriptor<HistoryModel>(predicate: HistoryModel.visibleHistory)
        let row = try XCTUnwrap(try ctx.fetch(visible).first)
        row.hiddenFromHistory = true
        try ctx.save()
        let data = try JSONEncoder().encode(LibraryArchive.snapshot(ctx))
        let backup = try JSONDecoder().decode(LibraryArchive.self, from: data)
        XCTAssertEqual(backup.histories.first?.hiddenFromHistory, true)
        let progress = LibraryArchive(version: 1, favorites: [], histories: backup.histories, books: [])
        row.hiddenFromHistory = false
        try ctx.save()
        try progress.merge(ctx)
        try archive.merge(ctx)
        XCTAssertEqual(try ctx.fetchCount(visible), 0)
        XCTAssertEqual(row.positionMs, 456)
        ctx.delete(row)
        try ctx.save()
        try progress.merge(ctx)
        XCTAssertEqual(try ctx.fetchCount(visible), 0)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<HistoryModel>()).first?.positionMs, 456)
    }

    // MARK: - 收藏写/删/复查

    func testFavoriteAddRemoveAndRequery() async throws {
        let album = makeAlbum(id: 301, title: "收藏测试书")

        var isFav = await repo.isFavorite(src: "tingyou", albumId: 301)
        XCTAssertFalse(isFav, "初始应未收藏")

        await repo.addFavorite(album: album)
        isFav = await repo.isFavorite(src: "tingyou", albumId: 301)
        XCTAssertTrue(isFav, "写入后复查应为已收藏")

        await repo.removeFavorite(src: "tingyou", albumId: 301)
        isFav = await repo.isFavorite(src: "tingyou", albumId: 301)
        XCTAssertFalse(isFav, "删除后复查应为未收藏")
    }

    @MainActor
    func testShelfDeleteAndUndoKeepOriginalTimeAndHistory() async throws {
        let first = makeAlbum(id: 411, title: "第一本")
        let second = makeAlbum(id: 412, title: "同名")
        let third = makeAlbum(id: 413, title: "同名")
        for book in [first, second, third] { await repo.addFavorite(album: book) }
        await repo.recordHistory(album: first, chapter: Chapter(chapterId: 7, index: 1, title: "第一章", durationSec: 83),
                                 positionMs: 4200, durationMs: 83000)
        let ctx = container.mainContext
        let before = try ctx.fetch(FetchDescriptor<FavoriteModel>())
        let times = Dictionary(uniqueKeysWithValues: before.map { ($0.albumId, $0.createdAt) })
        let removed = try await repo.deleteFavorites(keys: [first.listeningKey, second.listeningKey])
        XCTAssertEqual(removed.count, 2)
        let left = try ctx.fetch(FetchDescriptor<FavoriteModel>())
        XCTAssertEqual(left.map(\.albumId), [third.albumId])
        let history = try ctx.fetch(FetchDescriptor<HistoryModel>())
        XCTAssertEqual(history.first?.positionMs, 4200)
        try await repo.restoreFavorites(removed)
        try await repo.restoreFavorites(removed)
        let restored = try ctx.fetch(FetchDescriptor<FavoriteModel>())
        XCTAssertEqual(restored.count, 3)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: restored.map { ($0.albumId, $0.createdAt) }), times)
    }

    func testAddFavoriteIsIdempotent() async throws {
        let album = makeAlbum(id: 302, title: "幂等收藏书")
        await repo.addFavorite(album: album)
        await repo.addFavorite(album: album)
        let count = try await favoriteTotal()
        XCTAssertEqual(count, 1, "重复收藏应幂等跳过，不产生第二条记录")
    }

    /// build 19 P1-1 回归：同一音源收藏两本不同的书，两条都必须落库。
    /// 原缺陷：src / albumId 各挂一个 @Attribute(.unique)（逐属性独立唯一），
    /// 同源第二本书触发约束冲突、save 抛错被 try? 吞掉而静默丢失。
    func testFavoriteSameSourceDifferentBooksBothPersist() async throws {
        let a = makeAlbum(id: 501, title: "同源书A")
        let b = makeAlbum(id: 502, title: "同源书B")
        await repo.addFavorite(album: a)
        await repo.addFavorite(album: b)
        let favA = await repo.isFavorite(src: "tingyou", albumId: 501)
        let favB = await repo.isFavorite(src: "tingyou", albumId: 502)
        XCTAssertTrue(favA, "同源第一本收藏应存在")
        XCTAssertTrue(favB, "同源第二本书必须能收藏（原逐属性 unique 冲突导致静默丢失）")
        let total = try await favoriteTotal()
        XCTAssertEqual(total, 2, "两本书应各有一条收藏记录")
    }

    /// build 19 P1-2 回归：快速切章时历史最终必须是新章节，且写入严格串行。
    /// 原缺陷：recordHistory 直接 spawn 无序 Task，旧章节写任务可能后到后写。
    func testHistoryWriteSerializedLatestChapterWins() async throws {
        let fake = ProbeHistoryRecorder()
        fake.delayNanos = 50_000_000 // 每次写 50ms，放大交错窗口
        let pm = PlaybackManager(playbackRepository: nil)
        pm.historyRecorder = fake
        let album = makeAlbum(id: 401, title: "竞态测试书")
        let chapters = [
            Chapter(chapterId: 1, index: 0, title: "第01集", durationSec: 1800),
            Chapter(chapterId: 2, index: 1, title: "第02集", durationSec: 1750),
        ]
        // build 53 · 专项（C1）形态调整：原用例走 playQueue → play() 完整
        // 播放机器，自 b45 起在 CI 上 0.000s 进程崩溃（非断言失败，进程被
        // 杀、断言不执行）。静态审计历史队列路径（enqueueHistory /
        // drainHistoryQueue / historyLock 单任务排水）无 trap 类代码，崩溃面
        // 收敛在 AVFoundation 生命周期半边。按放行条件拆形：本用例改经
        // enqueueHistoryForTesting 直接驱动**生产同一份**队列实现（同锁、
        // 同单任务排水器），模拟「旧章 pause 写入 + 新章 loadCurrentChapter
        // 写入」两次入队接连发生——串行语义守卫不再与 AVPlayer 生命周期
        // 绑死，可独立稳定复现。
        pm.enqueueHistoryForTesting(album: album, chapter: chapters[0],
                                    positionMs: 1_000, durationMs: 1_800_000)
        pm.enqueueHistoryForTesting(album: album, chapter: chapters[1],
                                    positionMs: 2_000, durationMs: 1_750_000)
        // 等排水收敛（10s 上限）
        let deadline = Date().addingTimeInterval(10)
        while !pm.isHistoryWriteIdle && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(pm.isHistoryWriteIdle, "历史排水应在时限内收敛")
        XCTAssertEqual(fake.maxConcurrent, 1, "历史写入必须严格串行（同时至多一个在途）")
        XCTAssertEqual(fake.writes.last?.chapterTitle, "第02集",
                       "最终历史必须是新章节，旧章节写入不得后到后写")
    }

    // MARK: - 辅助

    /// P1-2 测试假件：记录写入、模拟慢写、追踪并发度。
    final class ProbeHistoryRecorder: PlaybackHistoryRecording, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var writes: [(chapterTitle: String, positionMs: Int64)] = []
        private var active = 0
        private(set) var maxConcurrent = 0
        var delayNanos: UInt64 = 0

        func recordHistory(album: Album, chapter: Chapter, positionMs: Int64, durationMs: Int64) async {
            lock.lock()
            active += 1
            maxConcurrent = max(maxConcurrent, active)
            lock.unlock()
            if delayNanos > 0 { try? await Task.sleep(nanoseconds: delayNanos) }
            lock.lock()
            writes.append((chapter.title, positionMs))
            active -= 1
            lock.unlock()
        }
    }

    private func makeAlbum(id: Int64, title: String) -> Album {
        Album(albumId: id, title: title, author: nil, teller: nil, coverUrl: nil,
              intro: nil, category: nil, categoryId: nil, type: nil, typeId: nil,
              status: nil, chapterCount: nil, updatedAt: nil, playCount: nil,
              available: nil, source: "tingyou", detailPath: nil)
    }

    private func fetchHistory(albumId: Int64) async throws -> (Int, HistoryModel?) {
        try await MainActor.run {
            let src = "tingyou"
            let fd = FetchDescriptor<HistoryModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == albumId })
            let list = try self.container.mainContext.fetch(fd)
            return (list.count, list.first)
        }
    }

    private func historyTotal() async throws -> Int {
        try await MainActor.run {
            try self.container.mainContext.fetchCount(FetchDescriptor<HistoryModel>())
        }
    }

    private func favoriteTotal() async throws -> Int {
        try await MainActor.run {
            try self.container.mainContext.fetchCount(FetchDescriptor<FavoriteModel>())
        }
    }
}
