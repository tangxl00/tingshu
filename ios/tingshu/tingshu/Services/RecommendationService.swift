import Foundation

/// v2.0.10：详情页相关推荐 + 榜单 / 搜索发现数据（纯本地，无音源接口依赖）。
/// 从「本地收藏 + 收听历史 + 发现页缓存」取候选，按作者/播音/音源/分类匹配打分。
enum RecommendationService {

    /// 候选书（统一收藏与历史的展示载体）
    struct Candidate: Equatable, Sendable {
        let src: String
        let albumId: Int64
        let title: String
        let author: String?
        let teller: String?
        let category: String?
        let coverUrl: String?
        let playCount: Int?

        var id: String { "\(src)_\(albumId)" }

        func toAlbum() -> Album {
            Album(albumId: albumId, title: title, author: author, teller: teller,
                  coverUrl: coverUrl, intro: nil, category: category, categoryId: nil,
                  type: nil, typeId: nil, status: nil, chapterCount: nil,
                  updatedAt: nil, playCount: playCount.map { Int64($0) },
                  available: nil, source: src, detailPath: nil)
        }
    }

    /// 相关推荐打分：同作者 +3，同播音 +2，同音源 +1，同分类 +1。
    /// 返回按分数降序、最多 limit 条，排除自身。
    /// 纯函数，供单测与 UI 共用。
    static func related(to album: Candidate,
                        from candidates: [Candidate], limit: Int = 5) -> [Candidate] {
        let scored: [(Candidate, Int)] = candidates.compactMap { c in
            guard c.src != album.src || c.albumId != album.albumId else { return nil }
            var score = 0
            if let a = album.author, let b = c.author, !a.isEmpty, a == b { score += 3 }
            if let a = album.teller, let b = c.teller, !a.isEmpty, a == b { score += 2 }
            if album.src == c.src { score += 1 }
            if let a = album.category, let b = c.category, !a.isEmpty, a == b { score += 1 }
            guard score > 0 else { return nil }
            return (c, score)
        }
        return scored
            .sorted { $0.1 > $1.1 || ($0.1 == $1.1 && $0.0.title < $1.0.title) }
            .prefix(limit)
            .map { $0.0 }
    }

    /// 热播榜：按 playCount 降序取前 limit；playCount 缺失视为 0。
    static func hotRank(_ candidates: [Candidate], limit: Int = 10) -> [Candidate] {
        Array(candidates
            .sorted { ($0.playCount ?? 0) > ($1.playCount ?? 0) }
            .prefix(limit))
    }

    /// 搜索空态热搜词：从候选标题里取出现频次最高的 category 作为引导词。
    static func hotKeywords(_ candidates: [Candidate], limit: Int = 6) -> [String] {
        var freq: [String: Int] = [:]
        for c in candidates {
            guard let cat = c.category, !cat.isEmpty else { continue }
            freq[cat, default: 0] += 1
        }
        return freq.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(limit).map { $0.key }
    }

    /// 搜索空态默认发现词（无数据时兜底，双端同清单）。
    static let defaultDiscoveryKeywords: [String] = [
        "有声小说", "评书", "广播剧", "悬疑推理", "玄幻仙侠", "名著悦读"
    ]
}
