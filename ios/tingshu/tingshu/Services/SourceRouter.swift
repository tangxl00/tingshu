import Foundation

/// 多音源路由（安卓 SourceRouter.kt 对等，P0-3）：
/// search / albumDetail / chapters / playUrl 四链路全部按 src 路由到真实适配器——
/// tingyou → JSON API；bili → BiliAdapter/BiliSearchApi。
/// build 37 · 反馈 1：ting15（听十五）/ mekui（书音FM）下架（同 build 36 删 ting08
/// 模式）——路由 case 与适配器装配摘除，解析器文件保留供离线测试。
/// build 38 · 反馈 1：ting59（59听书网）下架（第 4 次，同一模式）——路由 case、
/// 适配器装配与 Ting59Adapter 整体删除（约定触发：多轮实测站点侧持续失效）。
/// build 45 · 反馈 3：悦听有声书（ytysxs）下架（第 5 次同类下架，用户点名）——
/// 路由 case、适配器装配、YtysxsAdapter 整体删除；存量 ytysxs 书走 default
/// 分支抛 unsupportedURL（UI 层字符串兼容标注「源已下架」）。
/// v2.0.2 · 悦听（ytysxs）重新接入：search/detail/chapters/discoverCategory 走
/// YtysxsAdapter（本地索引 + 公开 JSON），playUrl 委托 PlaybackRepository 的 YTYSXS case。
actor SourceRouter {
    private let apiClient: APIClient
    private let albumRepository: AlbumRepository
    private let biliAdapter: BiliAdapter
    private let ytysxsAdapter: YtysxsAdapter
    let biliSearchApi: BiliSearchApi
    let playbackRepository: PlaybackRepository

    init(apiClient: APIClient,
         albumRepository: AlbumRepository? = nil,
         biliAdapter: BiliAdapter? = nil,
         biliSearchApi: BiliSearchApi? = nil,
         ytysxsAdapter: YtysxsAdapter? = nil) {
        self.apiClient = apiClient
        self.albumRepository = albumRepository
            ?? AlbumRepository(apiClient: apiClient)
        self.biliAdapter = biliAdapter ?? BiliAdapter()
        self.biliSearchApi = biliSearchApi ?? BiliSearchApi(adapter: self.biliAdapter)
        self.ytysxsAdapter = ytysxsAdapter ?? YtysxsAdapter(apiClient: apiClient)
        self.playbackRepository = PlaybackRepository(
            apiClient: apiClient,
            biliAdapter: self.biliAdapter,
            ytysxsAdapter: self.ytysxsAdapter)
    }

    // MARK: - 搜索

    func search(src: String, keyword: String) async throws -> [Album] {
        switch src {
        case SourceRegistry.TINGYOU:
            let result = try await albumRepository.search(keyword: keyword, page: 1)
            return result.items
        case SourceRegistry.BILI:
            let page = try await biliSearchApi.searchAudiobooks(keyword: keyword, page: 1)
            return page.items.map { Self.albumFromBili($0) }
        case SourceRegistry.YTYSXS:
            // v2.0.2：本地索引搜索，零网络——彻底规避站内搜索滑块验证。
            return await ytysxsAdapter.search(keyword: keyword).map { Self.albumFromYtysxs($0) }
        case SourceRegistry.QINGTING:
            // v2.0.13：旧蜻蜓FM 仅存量书架兼容，仍保留路由。
            return try await QingtingAdapter.search(keyword: keyword, source: SourceRegistry.QINGTING)
        case SourceRegistry.WUYU_QINGTING:
            // v2.2.4：唔语蜻蜓FM 新入口，复用已验证 qtfm.cn 链路。
            return try await QingtingAdapter.search(keyword: keyword, source: SourceRegistry.WUYU_QINGTING)
        case SourceRegistry.XIMALAYA:
            return try await XimalayaAdapter.search(keyword: keyword)
        case SourceRegistry.TINGYOU_WEB:
            return try await TingyouWebAdapter.search(keyword: keyword).items
        case SourceRegistry.CHILDREN:
            // v2.3.8：儿童音源关键词由服务端固定（儿童故事 + 儿童），忽略外部 keyword。
            return try await ChildrenAdapter.search(page: 1).items
        case SourceRegistry.TINGYOU_XIMALAYA:
            return try await TingyouTellerAdapter.Ximalaya.search().items
        case SourceRegistry.TINGYOU_QINGTING:
            return try await TingyouTellerAdapter.Qingting.search().items
        default:
            throw URLError(.unsupportedURL)
        }
    }

    // MARK: - 详情

    func albumDetail(src: String, albumId: Int64, detailPath: String? = nil) async throws -> Album {
        switch src {
        case SourceRegistry.TINGYOU:
            return try await albumRepository.albumDetail(id: albumId)
        case SourceRegistry.BILI:
            // B站不从此入口取详情；详情在导入环节通过 biliAdapter.videoInfo 获取
            throw URLError(.unsupportedURL)
        case SourceRegistry.YTYSXS:
            // v2.0.2：站点详情页解析 og:title/og:image/playlist 引用（带验证页检测）。
            // 悦听加速 #4：网络失败时用随包索引补标题/封面（零网络），标 available=false，
            // 页面不再整块报错；章节区保留 loading / 错误态，用户可下拉重试。
            do {
                let d = try await ytysxsAdapter.detail(albumId: albumId)
                return Album(albumId: albumId, title: d.title, author: nil, teller: nil,
                             coverUrl: d.cover, intro: d.intro,
                             category: nil, categoryId: nil, type: nil, typeId: nil,
                             status: nil, chapterCount: d.playlists.count, updatedAt: nil,
                             playCount: nil, available: true,
                             source: SourceRegistry.YTYSXS, detailPath: String(albumId))
            } catch {
                if let row = await ytysxsAdapter.indexRow(bookId: albumId) {
                    return Self.albumFromYtysxs(row, available: false)
                }
                throw error
            }
        case SourceRegistry.QINGTING:
            return try await QingtingAdapter.detail(albumId: albumId, source: SourceRegistry.QINGTING)
        case SourceRegistry.WUYU_QINGTING:
            return try await QingtingAdapter.detail(albumId: albumId, source: SourceRegistry.WUYU_QINGTING)
        case SourceRegistry.XIMALAYA:
            return try await XimalayaAdapter.detail(albumId: albumId)
        case SourceRegistry.TINGYOU_WEB:
            return try await TingyouWebAdapter.detail(albumId: albumId)
        case SourceRegistry.CHILDREN:
            return try await ChildrenAdapter.detail(albumId: albumId)
        case SourceRegistry.TINGYOU_XIMALAYA:
            return try await TingyouTellerAdapter.Ximalaya.detail(albumId: albumId)
        case SourceRegistry.TINGYOU_QINGTING:
            return try await TingyouTellerAdapter.Qingting.detail(albumId: albumId)
        default:
            throw URLError(.unsupportedURL)
        }
    }

    // MARK: - 章节列表

    func chapters(src: String, albumId: Int64, detailPath: String? = nil,
                  forceRefresh: Bool = false) async throws -> [Chapter] {
        switch src {
        case SourceRegistry.TINGYOU:
            return try await albumRepository.chapters(albumId: albumId)
        case SourceRegistry.BILI:
            // v1.4.1 · 发现页点书直达：detailPath 即 bvid，章节 = 分P列表。
            // index 取 0 基（page - 1）：PlaybackRepository BILI 播放口径为
            // page == chapterIdx + 1，且与导入页 ImportedChapterModel 的 chapterIdx（0 基）一致。
            // v1.4.4+ · 详情页章节加载与播放链路对齐：改走 playablePages 复合入口
            //（进程内缓存 → pagelist 轻接口 → view 兜底）。原 videoInfo 直连 view
            // 对匿名高频请求稳定 412，导致详情页标题已出但章节列表为空（testH
            // 长期失败根因）。守卫见 Build44FeedbackTests.testSourceRouterUsesPlayablePages。
            guard let bvid = detailPath, !bvid.isEmpty else { throw URLError(.badURL) }
            let pages = try await biliAdapter.playablePages(bvid: bvid).get()
            return pages.map {
                Chapter(chapterId: $0.cid, index: $0.page - 1, title: $0.part, durationSec: nil)
            }
        case SourceRegistry.YTYSXS:
            // v2.0.2：AudioIgniter playlist JSON → tracks；chapterId 用稳定序号（0 基）。
            // 章节标题已含序号（第xxx集），UI 的 ChapterTitleFormatting 自动去重。
            // 悦听加速 #1：先命中内存/24h 磁盘缓存；下拉刷新时先失效再重拉。
            if forceRefresh { await ytysxsAdapter.invalidate(bookId: albumId) }
            let tracks = try await ytysxsAdapter.chapters(albumId: albumId, forceRefresh: forceRefresh)
            guard !tracks.isEmpty else {
                throw YtysxsAdapter.YtysxsUnavailableError(detail: "站点未返回章节")
            }
            return tracks.enumerated().map { idx, t in
                Chapter(chapterId: Int64(idx + 1), index: idx, title: t.title, durationSec: nil)
            }
        case SourceRegistry.QINGTING:
            // v2.0.13：站点节目列表；chapterId=programId，index 0 基。
            // 收费章节照常展示，播放时由 PlaybackRepository 抛付费提示。
            let programs = try await QingtingAdapter.chapters(albumId: albumId)
            return programs.enumerated().map { idx, p in
                Chapter(chapterId: p.programId, index: idx,
                        title: p.title, durationSec: p.duration, isPaid: QingtingAdapter.isPaid(p))
            }
        case SourceRegistry.WUYU_QINGTING:
            let programs = try await QingtingAdapter.chapters(albumId: albumId)
            return programs.enumerated().map { idx, p in
                Chapter(chapterId: p.programId, index: idx,
                        title: p.title, durationSec: p.duration, isPaid: QingtingAdapter.isPaid(p))
            }
        case SourceRegistry.XIMALAYA:
            // v2.2.4：chapterId = trackId，index 0 基；付费在播放时按授权状态提示。
            let tracks = try await XimalayaAdapter.chapters(albumId: albumId)
            return tracks.enumerated().map { idx, t in
                Chapter(chapterId: t.trackId, index: idx,
                        title: t.title, durationSec: t.duration, isPaid: XimalayaAdapter.isPaid(t))
            }
        case SourceRegistry.CHILDREN:
            let rows = try await ChildrenAdapter.chapters(albumId: albumId)
            return rows.enumerated().map { idx, c in
                Chapter(chapterId: Int64(c.index), index: idx,
                        title: c.title ?? "", durationSec: c.duration)
            }
        case SourceRegistry.TINGYOU_WEB, SourceRegistry.TINGYOU_XIMALAYA, SourceRegistry.TINGYOU_QINGTING:
            // 上游 index 为 1-based；App Chapter.index 为 0-based。teller 分离源复用同源链路。
            let rows = try await TingyouWebAdapter.chapters(albumId: albumId)
            return rows.enumerated().map { idx, c in
                Chapter(chapterId: Int64(c.index), index: idx,
                        title: c.title ?? "", durationSec: c.duration)
            }
        default:
            throw URLError(.unsupportedURL)
        }
    }

    // MARK: - 播放地址（委托 PlaybackRepository）

    func playUrl(src: String, albumId: Int64, chapterIdx: Int, detailPath: String? = nil) async throws -> String {
        try await playbackRepository.getPlayUrl(src: src, albumId: albumId, chapterIdx: chapterIdx, detailPath: detailPath)
    }

    // MARK: - 发现页分类（build 21 · 反馈 4/6：按原始音源分类拉取）

    /// 发现页分类数据：tingyou 走 rank API；bili 走分类关键词搜索口径。
    /// 已下架源抛 unsupportedURL，由 UI 层如实标注。
    func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
        switch src {
        case SourceRegistry.TINGYOU:
            // v2.4.7 · 三段式：c<cat>[t<type>] 走 category 真分类（评书/小说）；
            // 榜单 section（recommend/new/hot/serial）仍走 rank。
            if let parsed = DiscoverCatalog.parseTingyouCategory(categoryId) {
                let result = try await albumRepository.category(page: page,
                                                               catId: parsed.cat,
                                                               typeId: parsed.type)
                return (result.items, result.hasMore)
            }
            let result = try await albumRepository.rank(section: categoryId, page: page)
            return (result.items, result.hasMore)
        case SourceRegistry.BILI:
            // v1.4.1 · B站「分类」实为该分类关键词的搜索（沿用原 BiliHomeScreen 的口径：
            // 取 BiliCategories.ALL 对应分类的首个关键词调 searchAudiobooks）
            // v2.5.8：热门推荐改为 3 个大IP混排（盗墓笔记/凡人修仙传等），
            // 冷启动与每次切到 B站音源换一组；同组翻页稳定，避免串书单。
            // 其余分类沿用 v2.5.6 的 pubdate 最新发布排序。
            let cat = BiliCategories.of(categoryId)
            let isHot = categoryId == "hot"
            if isHot {
                let mix = BiliHotIPs.currentMix()
                let results = await hotSearchResults(
                    keywords: mix, page: page, order: BiliCategories.ORDER_CLICK)
                var pages: [BiliSearchApi.SearchPage] = []
                var firstError: Error?
                for (_, result) in results {
                    switch result {
                    case .success(let page): pages.append(page)
                    case .failure(let error): if firstError == nil { firstError = error }
                    }
                }
                if pages.isEmpty {
                    throw firstError ?? URLError(.badServerResponse,
                        userInfo: [NSLocalizedDescriptionKey: "B站热门推荐全部 IP 搜索失败"])
                }
                let merged = Self.interleaveBili(pages.map(\.items))
                return (merged.map { Self.albumFromBili($0) },
                        pages.contains { $0.hasMore })
            }
            let keyword = cat?.keywords.first ?? categoryId
            let order = cat?.order ?? BiliCategories.ORDER_TOTALRANK
            let result = try await biliSearchApi.searchAudiobooks(
                keyword: keyword, page: page, order: order)
            return (result.items.map { Self.albumFromBili($0) }, result.hasMore)
        case SourceRegistry.YTYSXS:
            // v2.0.2：本地索引按分类过滤（零网络，封面随索引携带）
            let out = await ytysxsAdapter.categoryRows(categoryId: categoryId, page: page)
            return (out.rows.map { Self.albumFromYtysxs($0) }, out.hasMore)
        case SourceRegistry.QINGTING:
            // v2.0.13：分类 ID 为站点 categories/{id}，SSR 页面含书籍卡片。
            let albums = try await QingtingAdapter.categoryBooks(categoryId: categoryId,
                                                                  source: SourceRegistry.QINGTING)
            return (albums, false)
        case SourceRegistry.WUYU_QINGTING:
            let albums = try await QingtingAdapter.categoryBooks(categoryId: categoryId,
                                                                  source: SourceRegistry.WUYU_QINGTING)
            return (albums, false)
        case SourceRegistry.CHILDREN:
            let r = try await ChildrenAdapter.categoryBooks(categoryId: categoryId, page: page)
            return (r.items, r.hasMore)
        case SourceRegistry.TINGYOU_WEB:
            let r = try await TingyouWebAdapter.categoryBooks(categoryId: categoryId, page: page)
            return (r.items, r.hasMore)
        case SourceRegistry.TINGYOU_XIMALAYA:
            let r = try await TingyouTellerAdapter.Ximalaya.categoryBooks(categoryId: categoryId, page: page)
            return (r.items, r.hasMore)
        case SourceRegistry.TINGYOU_QINGTING:
            let r = try await TingyouTellerAdapter.Qingting.categoryBooks(categoryId: categoryId, page: page)
            return (r.items, r.hasMore)
        case SourceRegistry.XIMALAYA:
            let albums = try await XimalayaAdapter.categoryBooks(categoryId: categoryId, page: page)
            // 发现页增强：喜马搜索每页固定 10 条，本页非空即允许继续翻页；
            // 末页接口返回空数组，hasMore 自然转 false 终止（实测 page=100 返回 0 条）。
            return (albums, !albums.isEmpty)
        default:
            throw URLError(.unsupportedURL) // 该源暂不支持发现页
        }
    }

    // MARK: - 映射辅助

    /// v1.4.1：B站 Album 的稳定 albumId——由 bvid 计算（FNV-1a 64）。
    /// 背景：recordHistory 按 (src, albumId) 去重，此前 albumId 恒为 0 会导致
    /// 不同 B站 书共用同一条历史互相覆盖（续播错乱）；同时 Album.id = albumId，
    /// 恒 0 会造成发现页/搜索列表 ForEach 重复 id。播放链路不消费该值
    /// （PlaybackRepository BILI 以 detailPath=bvid 为准，章节解析亦同）。
    static func biliAlbumId(from bvid: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a offset basis
        for byte in bvid.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3 // FNV-1a prime
        }
        return Int64(bitPattern: hash)
    }

    /// 热门混排：并发搜多个 IP，单个失败不影响其余；保持 keywords 顺序。
    private func hotSearchResults(
        keywords: [String], page: Int, order: String
    ) async -> [(Int, Result<BiliSearchApi.SearchPage, Error>)] {
        await withTaskGroup(of: (Int, Result<BiliSearchApi.SearchPage, Error>).self) { group in
            for (idx, keyword) in keywords.enumerated() {
                group.addTask {
                    do {
                        let result = try await self.biliSearchApi.searchAudiobooks(
                            keyword: keyword, page: page, order: order)
                        return (idx, .success(result))
                    } catch {
                        return (idx, .failure(error))
                    }
                }
            }
            var out: [(Int, Result<BiliSearchApi.SearchPage, Error>)] = []
            for await item in group { out.append(item) }
            return out.sorted { $0.0 < $1.0 }
        }
    }

    /// 按 IP 轮转交错，保证首屏同时出现多个 IP；同一 bvid 只保留一次。
    private static func interleaveBili(
        _ lists: [[BiliSearchApi.SearchResult]]
    ) -> [BiliSearchApi.SearchResult] {
        var seen = Set<String>()
        var merged: [BiliSearchApi.SearchResult] = []
        let maxCount = lists.map(\.count).max() ?? 0
        for i in 0..<maxCount {
            for list in lists where i < list.count {
                let item = list[i]
                if seen.insert(item.bvid).inserted { merged.append(item) }
            }
        }
        return merged
    }

    private static func albumFromBili(_ item: BiliSearchApi.SearchResult) -> Album {
        Album(albumId: biliAlbumId(from: item.bvid), // v1.4.1：bvid 稳定哈希（原恒 0），见 biliAlbumId 注释
              title: item.title, author: item.author, teller: nil,
              coverUrl: item.coverUrl, intro: item.description,
              category: nil, categoryId: nil, type: nil, typeId: nil,
              status: nil, chapterCount: nil, updatedAt: nil,
              playCount: item.play, available: !item.paid,
              source: SourceRegistry.BILI, detailPath: item.bvid)
    }

    /// v2.0.2：本地索引行 → Album（albumId = 站点书 ID，detailPath 同为书 ID 字符串）。
    private static func albumFromYtysxs(_ row: YtysxsAdapter.IndexRow,
                                        available: Bool = true) -> Album {
        Album(albumId: row.bookId, title: row.title, author: nil, teller: nil,
              coverUrl: row.cover, intro: nil,
              category: row.category, categoryId: nil, type: nil, typeId: nil,
              status: nil, chapterCount: nil, updatedAt: nil,
              playCount: row.views > 0 ? row.views : nil, available: available,
              source: SourceRegistry.YTYSXS, detailPath: String(row.bookId))
    }

}
