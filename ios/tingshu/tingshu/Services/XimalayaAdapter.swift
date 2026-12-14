import Foundation
import CommonCrypto

/// v2.2.4：喜马拉雅音源适配器（与 Android XimalayaApi 对等）。
///
/// 实测可用链路（2026-12-12）：
/// - 搜索：GET www.ximalaya.com/revision/search?core=album&kw=关键词&page=1
///   &spellchecker=true&condition=relation&device=iPhone
///   → data.result.response.docs[]（id/title/nickname/cover_path/intro/play/tracks/is_paid）。
/// - 详情：GET www.ximalaya.com/revision/album?albumId=...
///   → data.mainInfo / data.anchorInfo / data.tracksInfo。
/// - 章节：GET www.ximalaya.com/revision/album/getTracksList?albumId=...&pageNum=N&sort=0
///   → data.tracks[]、data.trackTotalCount。每页固定 30 条，按 total 翻页。
///   禁止改回旧版 v1 章节接口（返回 webtk缺失）。
/// - 播放：GET www.ximalaya.com/mobile-playpage/track/v3/baseInfo/{albumId}
///   ?device=web&trackId=...&trackQualityLevel=1&reqId=毫秒时间戳
///   → trackInfo.playUrlList[].url 为 AES-128-ECB 密文（URL-safe Base64）。
///   key = aaad3e4fd540b0f79dca95606e72bf93，PKCS7 去填充。
///
/// 付费策略：track.isPaid / album.isPaid 只做标记；baseInfo.isAuthorized == false
/// 时不提供播放地址，UI 提示前往喜马拉雅 App 收听，不绕过付费墙。
enum XimalayaAdapter {
    static let source = SourceRegistry.XIMALAYA
    static let displayName = "喜马拉雅"

    private static let base = "https://www.ximalaya.com"
    private static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36"
    private static let aesKeyHex = "aaad3e4fd540b0f79dca95606e72bf93"
    static let chaptersPageSize = 30
    static let chaptersMaxPages = 200

    struct PaidError: LocalizedError {
        let title: String
        var errorDescription: String? {
            "《\(title)》为喜马拉雅付费内容，请到喜马拉雅 App 内收听"
        }
    }

    // MARK: - DTO

    struct SearchDoc: Decodable {
        let id: Int64
        let title: String
        let nickname: String?
        let cover_path: String?
        let intro: String?
        let play: Int64?
        let tracks: Int?
        let is_paid: Bool?
    }

    private struct SearchResponse: Decodable {
        let ret: Int?
        let data: SearchData?
    }

    private struct SearchData: Decodable {
        let result: SearchResult?
    }

    private struct SearchResult: Decodable {
        let response: SearchPayload?
    }

    private struct SearchPayload: Decodable {
        let docs: [SearchDoc]?
    }

    private struct AlbumResponse: Decodable {
        let ret: Int?
        let data: AlbumData?
    }

    private struct AlbumData: Decodable {
        let mainInfo: MainInfo?
        let anchorInfo: AnchorInfo?
        let tracksInfo: TracksInfo?
    }

    private struct MainInfo: Decodable {
        let cover: String?
        let albumTitle: String?
        let shortIntro: String?
        let playCount: Int64?
        let isPaid: Bool?
        let isFinished: Int?
    }

    private struct AnchorInfo: Decodable {
        let nickname: String?
    }

    private struct TracksInfo: Decodable {
        let trackTotalCount: Int?
    }

    private struct TracksResponse: Decodable {
        let ret: Int?
        let data: TracksData?
    }

    private struct TracksData: Decodable {
        let trackTotalCount: Int?
        let tracks: [Track]?
    }

    struct Track: Decodable {
        let trackId: Int64
        let title: String
        let duration: Int?
        let isPaid: Bool?
        let index: Int?
    }

    private struct PlayResponse: Decodable {
        let ret: Int?
        let msg: String?
        let trackInfo: TrackInfo?
    }

    private struct TrackInfo: Decodable {
        let title: String?
        let isAuthorized: Bool?
        let isPaid: Bool?
        let isFree: Bool?
        let sampleDuration: Int?
        let playUrlList: [PlayURL]?
    }

    private struct PlayURL: Decodable {
        let type: String?
        let url: String?
    }

    // MARK: - 网络

    private static func requestData(_ path: String, query: [URLQueryItem]) async throws -> Data {
        var comps = URLComponents(string: base + path)
        comps?.queryItems = query
        guard let url = comps?.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(base + "/", forHTTPHeaderField: "Referer")
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func requireRet(_ ret: Int?) throws {
        guard ret == nil || ret == 200 || ret == 0 else { throw URLError(.badServerResponse) }
    }

    /// 站点封面常返回 `//imagev2.xmcdn.com/...` 或 http，统一升到 https。
    static func fixCover(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { return "https:" + raw }
        if raw.hasPrefix("http://") { return "https://" + raw.dropFirst("http://".count) }
        return raw
    }

    // MARK: - 搜索

    static func search(keyword: String, page: Int = 1) async throws -> [Album] {
        let data = try await requestData("/revision/search", query: [
            URLQueryItem(name: "core", value: "album"),
            URLQueryItem(name: "kw", value: keyword),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "spellchecker", value: "true"),
            URLQueryItem(name: "condition", value: "relation"),
            URLQueryItem(name: "device", value: "iPhone"),
        ])
        let result = try JSONDecoder().decode(SearchResponse.self, from: data)
        try requireRet(result.ret)
        return (result.data?.result?.response?.docs ?? []).map { Self.album(from: $0) }
    }

    private static func album(from doc: SearchDoc) -> Album {
        let paid = doc.is_paid == true
        return Album(albumId: doc.id, title: doc.title, author: doc.nickname, teller: doc.nickname,
                     coverUrl: fixCover(doc.cover_path), intro: doc.intro,
                     category: nil, categoryId: nil, type: nil, typeId: nil,
                     status: nil, chapterCount: doc.tracks, updatedAt: nil,
                     playCount: doc.play, available: !paid,
                     source: source, detailPath: String(doc.id))
    }

    // MARK: - 发现页分类（按站点分类名做搜索，零签名）

    /// 分类 id → 搜索关键词；与 Android DiscoverCatalog / XimalayaApi 同源。
    static let categoryKeywords: [String: String] = [
        "novel": "有声小说", "radio": "广播剧", "pingshu": "评书",
        "children": "儿童故事", "history": "历史", "mystery": "悬疑推理",
        "romance": "言情", "scifi": "科幻",
        // 发现页增强：新增 8 类（实测 10 条/页、字段齐全、付费占比 ≤30%）。
        "xiangsheng": "相声", "caijing": "财经", "xiqu": "戏曲", "yinyue": "音乐",
        "kepu": "科普", "guoxue": "国学", "lvyou": "旅游", "ertongyingyu": "儿童英语",
    ]

    static func categoryBooks(categoryId: String, page: Int = 1) async throws -> [Album] {
        guard let keyword = categoryKeywords[categoryId] else {
            throw URLError(.badURL)
        }
        return try await search(keyword: keyword, page: page)
    }

    // MARK: - 详情

    static func detail(albumId: Int64) async throws -> Album {
        let data = try await requestData("/revision/album", query: [
            URLQueryItem(name: "albumId", value: String(albumId)),
        ])
        let result = try JSONDecoder().decode(AlbumResponse.self, from: data)
        try requireRet(result.ret)
        let main = result.data?.mainInfo
        let paid = main?.isPaid ?? false
        return Album(albumId: albumId,
                     title: main?.albumTitle ?? "",
                     author: result.data?.anchorInfo?.nickname,
                     teller: result.data?.anchorInfo?.nickname,
                     coverUrl: fixCover(main?.cover), intro: main?.shortIntro,
                     category: nil, categoryId: nil, type: nil, typeId: nil,
                     status: main?.isFinished == 2 ? 0 : 1,
                     chapterCount: result.data?.tracksInfo?.trackTotalCount,
                     updatedAt: nil, playCount: main?.playCount,
                     available: !paid, source: source, detailPath: String(albumId))
    }

    // MARK: - 章节

    /// 非 v1 接口免 webtk；每页 30 条，按 trackTotalCount 翻全，不能只取第 1 页。
    static func chaptersPage(albumId: Int64, page: Int) async throws -> (tracks: [Track], total: Int?) {
        let data = try await requestData("/revision/album/getTracksList", query: [
            URLQueryItem(name: "albumId", value: String(albumId)),
            URLQueryItem(name: "pageNum", value: String(page)),
            URLQueryItem(name: "sort", value: "0"),
        ])
        let result = try JSONDecoder().decode(TracksResponse.self, from: data)
        try requireRet(result.ret)
        return (result.data?.tracks ?? [], result.data?.trackTotalCount)
    }

    /// 并发上限：首页拿到 total 后并行拉剩余页，避免 200 页串行导致「加载缓慢」。
    static let chaptersConcurrency = 6

    /// v2.2.5：先取第 1 页拿 total，再按页并发拉全并保序；单页失败不拖垮整体
    ///（返回已成功页 + 缺口），彻底消除串行等待造成的「加载缓慢/cancelled」。
    static func chapters(albumId: Int64) async throws -> [Track] {
        let first = try await chaptersPage(albumId: albumId, page: 1)
        var pages: [Int: [Track]] = [1: first.tracks]
        let total = first.total ?? 0
        let needed = total > 0
            ? min(Int(ceil(Double(total) / Double(chaptersPageSize))), chaptersMaxPages)
            : (first.tracks.count < chaptersPageSize ? 1 : chaptersMaxPages)

        guard needed > 1 else { return first.tracks }

        // 并发按页拉取；失败页留空，不抛出，保证整体可用。
        // 按 chaptersConcurrency 分批（批次内并发、批次间串行），避开在并发闭包里
        // 捕获并修改共享计数器（Swift 6 并发隔离），同时把并发度限制在安全范围。
        var fetched: [Int: [Track]] = [:]
        var batchStart = 2
        while batchStart <= needed {
            let end = min(batchStart + chaptersConcurrency - 1, needed)
            let range = batchStart...end
            batchStart = end + 1
            let groupResult = await withTaskGroup(of: (Int, [Track]).self) { group in
                for p in range {
                    group.addTask {
                        let tracks = (try? await chaptersPage(albumId: albumId, page: p))?.tracks ?? []
                        return (p, tracks)
                    }
                }
                var local: [Int: [Track]] = [:]
                for await (page, tracks) in group { local[page] = tracks }
                return local
            }
            fetched.merge(groupResult) { _, new in new }
        }
        pages.merge(fetched) { _, new in new }

        var all: [Track] = []
        for page in 1...needed {
            guard let batch = pages[page], !batch.isEmpty else { continue }
            all.append(contentsOf: batch)
        }
        return all
    }

    static func isPaid(_ track: Track) -> Bool { track.isPaid == true }

    // MARK: - 播放

    /// baseInfo 必须带 reqId（毫秒时间戳），否则站点风控返回 1001「系统繁忙」。
    static func playUrl(albumId: Int64, trackId: Int64, title: String) async throws -> String {
        let reqId = Int64(Date().timeIntervalSince1970 * 1000)
        let data = try await requestData("/mobile-playpage/track/v3/baseInfo/\(albumId)", query: [
            URLQueryItem(name: "device", value: "web"),
            URLQueryItem(name: "trackId", value: String(trackId)),
            URLQueryItem(name: "trackQualityLevel", value: "1"),
            URLQueryItem(name: "reqId", value: String(reqId)),
        ])
        let result = try JSONDecoder().decode(PlayResponse.self, from: data)
        guard result.ret == nil || result.ret == 0 || result.ret == 200 else {
            throw URLError(.badServerResponse)
        }
        let info = result.trackInfo
        if info?.isAuthorized == false {
            throw PaidError(title: title)
        }
        let priority = ["128KMP3": 0, "M4A_64": 1, "MP3_64": 2, "M4A_24": 3, "MP3_32": 4]
        let ordered = (info?.playUrlList ?? []).sorted {
            (priority[$0.type ?? ""] ?? 99) < (priority[$1.type ?? ""] ?? 99)
        }
        for item in ordered {
            guard let cipher = item.url, !cipher.isEmpty else { continue }
            if let plain = try? decryptURL(cipher), plain.hasPrefix("http") {
                return plain
            }
        }
        throw URLError(.badServerResponse)
    }

    // MARK: - AES-128-ECB 解密

    private static func hexBytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            out.append(UInt8(String(hex[idx..<next]), radix: 16) ?? 0)
            idx = next
        }
        return out
    }

    static func decryptURL(_ cipher: String) throws -> String {
        var normalized = cipher
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = normalized.count % 4
        if remainder != 0 { normalized += String(repeating: "=", count: 4 - remainder) }
        guard let raw = Data(base64Encoded: normalized), !raw.isEmpty, raw.count % 16 == 0 else {
            throw URLError(.badServerResponse)
        }
        let keyBytes = hexBytes(aesKeyHex)
        var output = [UInt8](repeating: 0, count: raw.count + kCCBlockSizeAES128)
        var outLength = 0
        let status = keyBytes.withUnsafeBytes { keyPtr in
            raw.withUnsafeBytes { inPtr in
                output.withUnsafeMutableBytes { outPtr in
                    CCCrypt(CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode),
                            keyPtr.baseAddress, kCCKeySizeAES128,
                            nil,
                            inPtr.baseAddress, raw.count,
                            outPtr.baseAddress, outPtr.count,
                            &outLength)
                }
            }
        }
        guard status == kCCSuccess, outLength > 0 else { throw URLError(.badServerResponse) }
        let plain = Array(output[0..<outLength])
        guard let pad = plain.last, pad >= 1, pad <= 16, Int(pad) <= plain.count else {
            throw URLError(.badServerResponse)
        }
        let body = Array(plain.dropLast(Int(pad)))
        guard let text = String(bytes: body, encoding: .utf8), text.hasPrefix("http") else {
            throw URLError(.badServerResponse)
        }
        return text
    }
}
