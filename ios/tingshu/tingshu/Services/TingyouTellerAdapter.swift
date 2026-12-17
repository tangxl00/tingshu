import Foundation

/// v2.3.9 · 听友FM 按 teller 分离的喜马拉雅 / 蜻蜓FM 音源。
/// 与 TingyouWebAdapter 同站点同源，区别仅在搜索时用平台词作关键词并按 teller 二次过滤；
/// 详情 / 章节 / 播放完全复用 TingyouWebAdapter（自有云函数代理，Header-only 鉴权）。
///
/// 实测口径（2026-12-16/17）：
/// - 上游 listening-api/search 为精确关键词匹配：keyword="喜马拉雅" total≈151、
///   keyword="蜻蜓" total≈9；组合词（"喜马拉雅 有声小说"）返回 0，不能用叠加词分类。
/// - 搜索结果 `category_type` 字段有真实分布（喜马 11 类、蜻蜓 3 类），`category` 恒空。
///   故分类丰富改为「拉平台词分页 → 按 category_type 客户端过滤」，
///   并做内存缓存避免重复翻页（上游连续快速请求会 429）。
enum TingyouTellerAdapter {

    /// 分类 id → category_type 原值（与 Android TingyouTellerApi.categoryTypes 逐项一致）。
    /// "recommend"/"new" 为平台词搜索原样分页，不参与过滤。
    static let ximalayaCategoryTypes: [String: String] = [
        "urban": "都市现代", "fantasy": "玄幻奇幻", "mystery": "悬疑灵异",
        "apocalypse": "末世", "history": "历史架空", "romance": "古代言情",
        "military": "历史军事", "female": "女生爱听", "love": "言情通俗",
        "xianxia": "仙侠修仙", "other": "未分类",
    ]
    static let qingtingCategoryTypes: [String: String] = [
        "fantasy": "玄幻奇幻", "love": "言情通俗", "other": "未分类",
    ]

    /// 平台词结果缓存：key=source，value=已按 teller 过滤的全量书。
    /// 首次进入任一分类时扫描一次（喜马最多 16 页 / 蜻蜓 1 页），后续分类切换零网络。
    private static var cache: [String: [Album]] = [:]
    private static let cacheLock = NSLock()

    private static func cachedBooks(
        source: String,
        keyword: String,
        tellerToken: String,
        maxPages: Int
    ) async throws -> [Album] {
        cacheLock.lock()
        let hit = cache[source]
        cacheLock.unlock()
        if let hit { return hit }

        var all: [Album] = []
        var seen = Set<Int64>()
        for page in 1...maxPages {
            let r = try await TingyouWebAdapter.search(
                keyword: keyword, page: page,
                tellerFilter: tellerToken, sourceOverride: source
            )
            if r.items.isEmpty { break }
            for a in r.items where !seen.contains(a.albumId) {
                seen.insert(a.albumId)
                all.append(a)
            }
            if !r.hasMore { break }
        }
        cacheLock.lock()
        cache[source] = all
        cacheLock.unlock()
        return all
    }

    /// 按 category_type 过滤 + 本地分页（每页 10 条）。
    private static func paged(
        _ all: [Album],
        type: String,
        page: Int
    ) -> TingyouWebAdapter.AlbumPage {
        let matched = all.filter { ($0.type ?? "未分类") == type }
        let size = 10
        let start = (max(1, page) - 1) * size
        guard start < matched.count else {
            return TingyouWebAdapter.AlbumPage(items: [], hasMore: false, total: matched.count)
        }
        let end = min(start + size, matched.count)
        return TingyouWebAdapter.AlbumPage(
            items: Array(matched[start..<end]),
            hasMore: end < matched.count,
            total: matched.count
        )
    }

    struct Ximalaya {
        static let source = SourceRegistry.TINGYOU_XIMALAYA
        static let displayName = "喜马拉雅"
        static let keyword = "喜马拉雅"
        static let tellerToken = "喜马拉雅"

        static func search(page: Int = 1) async throws -> TingyouWebAdapter.AlbumPage {
            try await TingyouWebAdapter.search(keyword: keyword, page: page,
                                               tellerFilter: tellerToken,
                                               sourceOverride: source)
        }
        static func categoryBooks(categoryId: String, page: Int = 1) async throws -> TingyouWebAdapter.AlbumPage {
            if categoryId == "recommend" || categoryId == "new" { return try await search(page: page) }
            guard let type = ximalayaCategoryTypes[categoryId] else { throw URLError(.badURL) }
            let all = try await cachedBooks(source: source, keyword: keyword,
                                            tellerToken: tellerToken, maxPages: 16)
            return paged(all, type: type, page: page)
        }
        static func detail(albumId: Int64) async throws -> Album {
            try await TingyouWebAdapter.detail(albumId: albumId, sourceOverride: source)
        }
        static func chapters(albumId: Int64) async throws -> [TingyouWebAdapter.ChapterDTO] {
            try await TingyouWebAdapter.chapters(albumId: albumId)
        }
        static func playUrl(albumId: Int64, chapterIdx: Int) async throws -> String {
            try await TingyouWebAdapter.playUrl(albumId: albumId, chapterIdx: chapterIdx)
        }
    }

    struct Qingting {
        static let source = SourceRegistry.TINGYOU_QINGTING
        static let displayName = "蜻蜓FM"
        static let keyword = "蜻蜓"
        static let tellerToken = "蜻蜓"

        static func search(page: Int = 1) async throws -> TingyouWebAdapter.AlbumPage {
            try await TingyouWebAdapter.search(keyword: keyword, page: page,
                                               tellerFilter: tellerToken,
                                               sourceOverride: source)
        }
        static func categoryBooks(categoryId: String, page: Int = 1) async throws -> TingyouWebAdapter.AlbumPage {
            if categoryId == "recommend" || categoryId == "new" { return try await search(page: page) }
            guard let type = qingtingCategoryTypes[categoryId] else { throw URLError(.badURL) }
            let all = try await cachedBooks(source: source, keyword: keyword,
                                            tellerToken: tellerToken, maxPages: 1)
            return paged(all, type: type, page: page)
        }
        static func detail(albumId: Int64) async throws -> Album {
            try await TingyouWebAdapter.detail(albumId: albumId, sourceOverride: source)
        }
        static func chapters(albumId: Int64) async throws -> [TingyouWebAdapter.ChapterDTO] {
            try await TingyouWebAdapter.chapters(albumId: albumId)
        }
        static func playUrl(albumId: Int64, chapterIdx: Int) async throws -> String {
            try await TingyouWebAdapter.playUrl(albumId: albumId, chapterIdx: chapterIdx)
        }
    }
}
