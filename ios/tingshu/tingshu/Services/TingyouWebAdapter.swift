import Foundation

/// 听友FM 网站音源适配器（CloudBase 代理版，与 Android TingyouWebApi 对等）。
///
/// 上游：tingyoufm.com/listening-api/*，经自有云函数代理（Header-only API Key），
/// 避免客户端直连站点与密钥进 URL。
/// - 搜索：GET /search?keyword=&page= → albums[] + has_more + total
/// - 详情：GET /detail?albumId= → 专辑字段
/// - 章节：GET /chapters?albumId= → chapters[]（上游 1-based index）
/// - 播放：GET /play?albumId=&chapterIdx= → url（签名短效，实时取不缓存）
///
/// 分类走关键词搜索口径（上游 category/rank 接口的分类参数实测无效）。
enum TingyouWebAdapter {
    static let source = SourceRegistry.TINGYOU_WEB
    static let displayName = "听友FM网站"

    private static let base = "https://tingshu-d2gjera4688800c8e-1519991450.ap-shanghai.app.tcloudbase.com/children-audio"
    private static let apiKey = "aIGrX3xQ-5fcqHZWBTzsWXc-"

    // MARK: - DTO

    struct AlbumDTO: Decodable {
        let id: String
        let title: String?
        let author: String?
        let teller: String?
        let cover_url: String?
        let intro: String?
        let category: String?
        let category_type: String?
        let chapter_count: Int?
        let updated_at: Int64?
    }

    struct ChapterDTO: Decodable {
        let index: Int
        let title: String?
        let duration: Int?
    }

    private struct SearchResponse: Decodable {
        let albums: [AlbumDTO]?
        let has_more: Bool?
        let total: Int?
    }

    private struct ChaptersResponse: Decodable {
        let chapters: [ChapterDTO]?
        let count: Int?
    }

    private struct PlayResponse: Decodable {
        let url: String?
    }

    struct AlbumPage: Sendable {
        let items: [Album]
        let hasMore: Bool
        let total: Int
    }

    // MARK: - 网络

    static func requestData(_ path: String, query: [URLQueryItem]) async throws -> Data {
        var comps = URLComponents(string: base + path)
        comps?.queryItems = query
        guard let url = comps?.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: - 映射

    static func album(_ d: AlbumDTO, sourceOverride: String? = nil) -> Album {
        let id = Int64(d.id) ?? 0
        return Album(albumId: id, title: d.title ?? "", author: d.author, teller: d.teller,
                     coverUrl: d.cover_url, intro: d.intro,
                     category: d.category, categoryId: nil,
                     type: d.category_type, typeId: nil,
                     status: nil, chapterCount: d.chapter_count,
                     updatedAt: d.updated_at, playCount: nil, available: true,
                     source: sourceOverride ?? source, detailPath: d.id)
    }

    // MARK: - 搜索

    /// v2.3.9：tellerFilter 非空时按 teller 字段包含匹配（上游 teller 形如「主播，喜马拉雅」）；
    /// sourceOverride 非空时改写 Album.source，供 teller 分离音源复用同一代理链路。
    static func search(keyword: String, page: Int = 1,
                       tellerFilter: String? = nil,
                       sourceOverride: String? = nil) async throws -> AlbumPage {
        let data = try await requestData("/search", query: [
            URLQueryItem(name: "keyword", value: keyword),
            URLQueryItem(name: "page", value: String(max(1, page))),
        ])
        let r = try JSONDecoder().decode(SearchResponse.self, from: data)
        var items = (r.albums ?? []).map { album($0, sourceOverride: sourceOverride) }
        if let token = tellerFilter, !token.isEmpty {
            items = items.filter { ($0.teller ?? "").contains(token) }
        }
        return AlbumPage(items: items, hasMore: r.has_more ?? !items.isEmpty,
                         total: r.total ?? items.count)
    }

    // MARK: - 详情

    /// v2.3.9：sourceOverride 供 teller 分离音源改写 Album.source。
    static func detail(albumId: Int64, sourceOverride: String? = nil) async throws -> Album {
        return album(try await detailDTO(albumId: albumId), sourceOverride: sourceOverride)
    }

    /// v2.3.8：供儿童独立音源复用详情 DTO（source 归属由调用方映射）。
    static func detailDTO(albumId: Int64) async throws -> AlbumDTO {
        let data = try await requestData("/detail", query: [
            URLQueryItem(name: "albumId", value: String(albumId)),
        ])
        return try JSONDecoder().decode(AlbumDTO.self, from: data)
    }

    // MARK: - 章节

    static func chapters(albumId: Int64) async throws -> [ChapterDTO] {
        let data = try await requestData("/chapters", query: [
            URLQueryItem(name: "albumId", value: String(albumId)),
        ])
        return try JSONDecoder().decode(ChaptersResponse.self, from: data).chapters ?? []
    }

    // MARK: - 播放

    /// - Parameter chapterIdx: 上游 1-based 章节序号（ChapterDTO.index）
    static func playUrl(albumId: Int64, chapterIdx: Int) async throws -> String {
        let data = try await requestData("/play", query: [
            URLQueryItem(name: "albumId", value: String(albumId)),
            URLQueryItem(name: "chapterIdx", value: String(chapterIdx)),
        ])
        guard let url = try JSONDecoder().decode(PlayResponse.self, from: data).url,
              !url.isEmpty else { throw URLError(.badServerResponse) }
        return url
    }

    // MARK: - 发现页分类

    /// 分类 id → 搜索关键词；与 Android DiscoverCatalog / TingyouWebApi 逐项一致。
    static let categoryKeywords: [String: String] = [
        "novel": "有声小说", "children": "儿童故事", "history": "历史",
        "mystery": "悬疑", "xuanhuan": "玄幻", "wuxia": "武侠",
        "urban": "都市", "pingshu": "评书", "romance": "言情", "scifi": "科幻",
    ]

    static func categoryBooks(categoryId: String, page: Int = 1) async throws -> AlbumPage {
        guard let keyword = categoryKeywords[categoryId] else { throw URLError(.badURL) }
        return try await search(keyword: keyword, page: page)
    }
}
