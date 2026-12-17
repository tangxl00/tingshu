import Foundation

/// v2.3.9 · 听友FM 按 teller 分离的喜马拉雅 / 蜻蜓FM 音源。
/// 与 TingyouWebAdapter 同站点同源，区别仅在搜索时用平台词作关键词并按 teller 二次过滤；
/// 详情 / 章节 / 播放完全复用 TingyouWebAdapter（自有云函数代理，Header-only 鉴权）。
///
/// 实测口径（2026-12-16）：上游 listening-api/search 为精确关键词匹配——
///   keyword="喜马拉雅" → total≈151，teller 含「喜马拉雅」约 10/10；
///   keyword="蜻蜓"     → total≈9，teller 含「蜻蜓」约 5/9；
/// 组合词（如「喜马拉雅 有声小说」）返回 0，故分类不叠加平台词以外的修饰词。
enum TingyouTellerAdapter {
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
