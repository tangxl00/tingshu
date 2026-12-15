import Foundation

/// 儿童独立音源（v2.3.8）：听友FM 儿童关键词聚合结果，10 个分类各自映射关键词。
/// 数据源为自有云函数 GET /children?page=N&category=X（按分类并发、按 id 去重、分页）。
/// 详情/章节/播放与听友FM网站同源，复用 TingyouWebAdapter，仅 source 归属改为 children。
enum ChildrenAdapter {
    static let source = SourceRegistry.CHILDREN
    static let displayName = "儿童"

    private struct ChildrenResponse: Decodable {
        let albums: [TingyouWebAdapter.AlbumDTO]?
        let has_more: Bool?
        let total: Int?
    }

    struct AlbumPage: Sendable {
        let items: [Album]
        let hasMore: Bool
        let total: Int
    }

    /// 搜索/发现统一走 /children?page=N&category=X；keyword 由服务端按分类固定。
    static func search(category: String = "recommend", page: Int = 1) async throws -> AlbumPage {
        let data = try await TingyouWebAdapter.requestData("/children", query: [
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "category", value: category),
        ])
        let r = try JSONDecoder().decode(ChildrenResponse.self, from: data)
        let items = (r.albums ?? []).map { TingyouWebAdapter.album($0, sourceOverride: source) }
        return AlbumPage(items: items, hasMore: r.has_more ?? !items.isEmpty,
                         total: r.total ?? items.count)
    }

    static func detail(albumId: Int64) async throws -> Album {
        let dto = try await TingyouWebAdapter.detailDTO(albumId: albumId)
        return TingyouWebAdapter.album(dto, sourceOverride: source)
    }

    static func chapters(albumId: Int64) async throws -> [TingyouWebAdapter.ChapterDTO] {
        try await TingyouWebAdapter.chapters(albumId: albumId)
    }

    /// - Parameter chapterIdx: 上游 1-based 章节序号（由播放层 0-based +1 传入）。
    static func playUrl(albumId: Int64, chapterIdx: Int) async throws -> String {
        try await TingyouWebAdapter.playUrl(albumId: albumId, chapterIdx: chapterIdx)
    }

    /// 10 个儿童分类（与云函数 CHILDREN_CATEGORIES 对齐）；未知 id 一律拒绝。
    static let categoryIds: Set<String> = [
        "recommend", "tonghua", "shuqian", "shaoner", "yuyan",
        "huiben", "erge", "qinzi", "qimeng", "yingyu",
    ]

    static func categoryBooks(categoryId: String, page: Int = 1) async throws -> AlbumPage {
        guard categoryIds.contains(categoryId) else { throw URLError(.badURL) }
        return try await search(category: categoryId, page: page)
    }
}
