import Foundation
import SwiftData

/// 播放历史落库出口（Bug 2）：PlaybackManager 只依赖此协议，AppContainer 注入 AlbumRepository，
/// 单测可注入假实现验证调用路径。
protocol PlaybackHistoryRecording: Sendable {
    /// 起播 / 切章 / 每 ~5s / 暂停时上报；按 (src, albumId) upsert，同一本书只保留一条。
    func recordHistory(album: Album, chapter: Chapter, positionMs: Int64, durationMs: Int64) async
    func recordHistory(album: Album, chapter: Chapter, positionMs: Int64, durationMs: Int64,
                       sessionStartedAt: ContinuousClock.Instant) async
}

extension PlaybackHistoryRecording {
    func recordHistory(album: Album, chapter: Chapter, positionMs: Int64, durationMs: Int64,
                       sessionStartedAt: ContinuousClock.Instant) async {
        await recordHistory(album: album, chapter: chapter, positionMs: positionMs, durationMs: durationMs)
    }
}

// build 19 返修：补上协议遵循声明——方法签名已匹配但类型未声明遵循，
// AppContainer 里 `playbackManager.historyRecorder = albumRepository` 编译不过（CI run 39360876825 唯一错误）。
// actor 隔离天然满足协议的 async 与 Sendable 要求。
struct RemovedFavorite: Sendable {
    let album: Album
    let createdAt: Int64
    let lastChapterIdx: Int?
}

actor AlbumRepository: PlaybackHistoryRecording {
    private let apiClient: APIClient
    private let modelContext: ModelContext?
    private let library: ListeningLibrary
    private var cache: [String: Album] = [:]
    private let cacheLock = NSLock()

    init(apiClient: APIClient, modelContext: ModelContext? = nil, library: ListeningLibrary = .shared) {
        self.apiClient = apiClient
        self.modelContext = modelContext
        self.library = library
    }

    // MARK: - 播放历史 / 收藏落库（Bug 2）

    /// mainContext 必须在主线程使用：所有 SwiftData 写入统一经 MainActor.run 执行。
    /// 落库失败静默降级（历史/收藏是体验增强，不阻断播放）。
    func recordHistory(album: Album, chapter: Chapter, positionMs: Int64, durationMs: Int64) async {
        await recordHistory(album: album, chapter: chapter, positionMs: positionMs,
                            durationMs: durationMs, sessionStartedAt: .now)
    }

    func recordHistory(album: Album, chapter: Chapter, positionMs: Int64, durationMs: Int64,
                       sessionStartedAt: ContinuousClock.Instant) async {
        guard let ctx = modelContext else { return }
        let library = self.library
        let src = album.source
        let albumId = album.albumId
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let pos = max(0, positionMs)
        let dur = max(0, durationMs)
        await MainActor.run {
            // 在实际写入时再判断，覆盖清空前已入队以及清空后同一章的暂停、定时回写。
            let resumeOnly = library.historyClearedAt.map { sessionStartedAt <= $0 } ?? false
            let fd = FetchDescriptor<HistoryModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == albumId })
            if let h = (try? ctx.fetch(fd))?.first {
                if resumeOnly && h.hiddenFromHistory != true { return }
                h.hiddenFromHistory = resumeOnly
                h.albumTitle = album.title
                h.coverUrl = album.coverUrl
                h.chapterIdx = chapter.index
                h.chapterTitle = chapter.title
                h.positionMs = pos
                h.durationMs = dur
                h.detailPath = album.detailPath
                h.updatedAt = now
            } else {
                if resumeOnly {
                    let shelf = FetchDescriptor<FavoriteModel>(
                        predicate: #Predicate { $0.src == src && $0.albumId == albumId })
                    guard (try? ctx.fetch(shelf).first) != nil else { return }
                }
                let row = HistoryModel(src: src, albumId: albumId, albumTitle: album.title,
                                       coverUrl: album.coverUrl, chapterIdx: chapter.index,
                                       chapterTitle: chapter.title, positionMs: pos, durationMs: dur,
                                       detailPath: album.detailPath, updatedAt: now)
                row.hiddenFromHistory = resumeOnly
                ctx.insert(row)
            }
            do { try ctx.save() } catch {
                // build 19 P1-1：落库失败不允许静默——打印错误便于排查（历史为体验增强，仍不阻断播放）
                print("recordHistory save failed [\(src)|\(albumId)]: \(error)")
            }
        }
    }

    /// 收藏状态查询（书架 @Query 之外的自查入口；PlayerScreen 收藏按钮初始化用）
    func isFavorite(src: String, albumId: Int64) async -> Bool {
        guard let ctx = modelContext else { return false }
        return await MainActor.run {
            let fd = FetchDescriptor<FavoriteModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == albumId })
            return ((try? ctx.fetch(fd))?.first) != nil
        }
    }

    /// 写入收藏（同一本书已收藏则幂等跳过）
    func addFavorite(album: Album) async {
        guard let ctx = modelContext else { return }
        let src = album.source
        let albumId = album.albumId
        await MainActor.run {
            let fd = FetchDescriptor<FavoriteModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == albumId })
            guard ((try? ctx.fetch(fd))?.first) == nil else { return }
            ctx.insert(FavoriteModel(src: src, albumId: albumId, title: album.title,
                                      author: album.author, teller: album.teller,
                                      coverUrl: album.coverUrl, chapterCount: album.chapterCount,
                                      status: album.status, lastChapterIdx: nil,
                                      detailPath: album.detailPath))
            do { try ctx.save() } catch {
                // build 19 P1-1：收藏写库失败不允许静默
                print("addFavorite save failed [\(src)|\(albumId)]: \(error)")
            }
        }
    }

    /// 删除收藏（detailPath 为可选，保留以兼容既有调用方）
    func removeFavorite(src: String, albumId: Int64, detailPath: String? = nil) async {
        guard let ctx = modelContext else { return }
        await MainActor.run {
            let fd = FetchDescriptor<FavoriteModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == albumId })
            for m in (try? ctx.fetch(fd)) ?? [] { ctx.delete(m) }
            do { try ctx.save() } catch {
                // build 19 P1-1：删收藏失败不允许静默
                print("removeFavorite save failed [\(src)|\(albumId)]: \(error)")
            }
        }
    }

    // MARK: - 书架删除统一出口

    /// 删除单条播放历史（书架滑删）= 本地删库。
    func deleteHistory(src: String, albumId: Int64, detailPath: String? = nil) async {
        guard let ctx = modelContext else { return }
        await MainActor.run {
            let fd = FetchDescriptor<HistoryModel>(
                predicate: #Predicate { $0.src == src && $0.albumId == albumId })
            for m in (try? ctx.fetch(fd)) ?? [] { ctx.delete(m) }
            do { try ctx.save() } catch {
                // 落库失败不允许静默（同仓库既有约定）
                print("deleteHistory save failed [\(src)|\(albumId)]: \(error)")
            }
        }
    }

    /// 书架和历史共用一份进度。先完整读取收藏，避免查询失败时误删所有进度。
    @discardableResult
    func clearAllHistories() async throws -> Int {
        guard let ctx = modelContext else { return 0 }
        let library = self.library
        return try await MainActor.run {
            let shelf = Set(try ctx.fetch(FetchDescriptor<FavoriteModel>()).map { $0.toAlbum().listeningKey })
            let rows = try ctx.fetch(FetchDescriptor<HistoryModel>())
            var count = 0
            for row in rows {
                if row.hiddenFromHistory != true { count += 1 }
                if shelf.contains(row.toAlbum().listeningKey) { row.hiddenFromHistory = true }
                else { ctx.delete(row) }
            }
            do { try ctx.save() }
            catch { ctx.rollback(); throw error }
            library.clearHistory(keeping: shelf)
            return count
        }
    }

    /// 只处理所选收藏，一次提交。撤销时恢复原收藏时间与最近章节。
    func deleteFavorites(keys: Set<String>) async throws -> [RemovedFavorite] {
        guard !keys.isEmpty, let ctx = modelContext else { return [] }
        return try await MainActor.run {
            let records = try ctx.fetch(FetchDescriptor<FavoriteModel>()).filter {
                keys.contains($0.toAlbum().listeningKey)
            }
            let previous = records.map {
                RemovedFavorite(album: $0.toAlbum(), createdAt: $0.createdAt, lastChapterIdx: $0.lastChapterIdx)
            }
            for record in records { ctx.delete(record) }
            do { try ctx.save() }
            catch { ctx.rollback(); throw error }
            return previous
        }
    }

    func restoreFavorites(_ records: [RemovedFavorite]) async throws {
        guard !records.isEmpty, let ctx = modelContext else { return }
        try await MainActor.run {
            var keys = Set(try ctx.fetch(FetchDescriptor<FavoriteModel>()).map { $0.toAlbum().listeningKey })
            for record in records where keys.insert(record.album.listeningKey).inserted {
                let book = record.album
                ctx.insert(FavoriteModel(src: book.source, albumId: book.albumId, title: book.title,
                                         author: book.author, teller: book.teller, coverUrl: book.coverUrl,
                                         chapterCount: book.chapterCount, status: book.status,
                                         lastChapterIdx: record.lastChapterIdx, detailPath: book.detailPath,
                                         createdAt: record.createdAt))
            }
            do { try ctx.save() }
            catch { ctx.rollback(); throw error }
        }
    }

    /// 删除单条收藏= 复用 removeFavorite 本地删库出口。
    func deleteFavorite(src: String, albumId: Int64, detailPath: String? = nil) async {
        await removeFavorite(src: src, albumId: albumId, detailPath: detailPath)
    }

    func rank(section: String, page: Int) async throws -> PagedResult<Album> {
        let resp: RankResponse = try await apiClient.get("rank", queries: ["section": section, "page": String(page)])
        let albums = resp.items.map { $0.toDomain() }
        return PagedResult(items: albums, hasMore: resp.hasMore ?? false)
    }

    func category(page: Int, catId: Int? = nil, typeId: Int? = nil, status: Int? = nil, sort: String? = nil) async throws -> PagedResult<Album> {
        var q: [String: String] = ["page": String(page)]
        if let c = catId { q["category"] = String(c); q["cat_id"] = String(c) }
        if let t = typeId { q["type"] = String(t); q["type_id"] = String(t) }
        if let s = status { q["status"] = String(s) }
        if let so = sort { q["sort"] = so }
        let resp: CategoryResponse = try await apiClient.get("category", queries: q)
        let albums = resp.data.map { $0.toDomain() }
        return PagedResult(items: albums, hasMore: (resp.page ?? 0) < (resp.pages ?? 0))
    }

    func filters() async throws -> Filters {
        let resp: FiltersResponse = try await apiClient.get("filters")
        return resp.toDomain()
    }

    func albumDetail(id: Int64) async throws -> Album {
        let resp: AlbumDto = try await apiClient.get("album/\(id)")
        return resp.toDomain()
    }

    func chapters(albumId: Int64) async throws -> [Chapter] {
        let resp: ChaptersResponse = try await apiClient.get("chapters/\(albumId)")
        return resp.chapters.map { $0.toDomain() }
    }

    func search(keyword: String, page: Int) async throws -> PagedResult<Album> {
        let req = SearchRequest(keyword: keyword, page: page)
        let resp: SearchResponse = try await apiClient.post("search", body: req)
        let albums = resp.results.map { $0.toDomain() }
        return PagedResult(items: albums, hasMore: resp.hasMore ?? false)
    }

    func playUrl(albumId: Int64, chapterIdx: Int) async throws -> String {
        let resp: PlayResponse = try await apiClient.postForm("play", fields: [
            "album_id": String(albumId),
            "chapter_idx": String(chapterIdx)
        ])
        guard let url = resp.playUrl, !url.isEmpty else {
            throw URLError(.badServerResponse)
        }
        return url
    }

    func cachedAlbum(src: String, albumId: Int64) -> Album? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cache["\(src)|\(albumId)"]
    }

    func putCache(album: Album) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cache["\(album.source)|\(album.albumId)"] = album
        if cache.count > 8 {
            cache.removeValue(forKey: cache.keys.first!)
        }
    }
}
