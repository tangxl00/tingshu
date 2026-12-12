import Foundation
import CryptoKit

/// v2.0.13：蜻蜓FM 音源适配器（双端对等 Android QingtingApi）。
///
/// 实测可用链路（2026-12-06）：
/// - 搜索：GET search.qtfm.cn/v3/search?include=channel&k=关键词&page=1&pagesize=20
///   → data.data.docs[]，type=channel_ondemand 为专辑（program_ondemand 是单集，过滤）。
/// - 分类：GET webapi.qtfm.cn/api/mobile/categories/new/{id}?sex=female（v2.1.4）
///   recommend[] 每块 data.data[] 为书，link.content 为频道 ID。
///   原移动端 SSR 分类页（m.qtfm.cn 的 categories 路径）已被华为云 WAF 拦截
///   （HTTP 200 但返回 Access Verification，无 window.__initStores），故改用同源 JSON 接口。
/// - 详情：GET webapi.qtfm.cn/api/mobile/channels/{id} → channel（title/cover/description/
///   program_count/playcount/channelType/purchase/finished）。
/// - 章节：GET webapi.qtfm.cn/api/mobile/channels/{id}/programs?version={v}&page_index={n}
///   → programs[]（programId/title/duration/isFree/fee/saleStatus/canPlay）。
/// - 播放：GET webapi.qtfm.cn/media/audio/{cid}/{pid}/{sign}?msite_id=0
///   sign = HMAC-MD5(key="z4ja1a8&@9^2", data="\(cid)\(pid)0") → 302 到真实音频流。
///
/// 收费策略（遵循站点授权，不绕过付费墙）：
/// 列表 free==false、详情 channelType=="paid"、章节 canPlay==false 均标记付费，
/// 播放入口直接抛 QingtingPaidError，UI 提示「请在蜻蜓FM App 内收听」。
enum QingtingAdapter {
    static let source = "qingting"
    static let displayName = "蜻蜓FM"

    private static let md5Key = "z4ja1a8&@9^2"
    private static let msiteId = "0"
    private static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

    struct PaidError: LocalizedError {
        let title: String
        var errorDescription: String? {
            "《\(title)》为蜻蜓FM付费内容，请到蜻蜓FM App 内收听"
        }
    }

    struct SearchDoc: Decodable {
        let id: Int64
        let id_str: String?
        let title: String
        let type: String
        let cover: String?
        let description: String?
        let playcount: String?
        let program_count: Int?
        let free: Bool?
    }

    struct SearchResponse: Decodable {
        let errcode: Int?
        let data: SearchData?
    }

    struct SearchData: Decodable {
        let data: SearchDocs?
    }

    struct SearchDocs: Decodable {
        let docs: [SearchDoc]?
    }

    struct Purchase: Decodable {
        let item_type: Int?
    }

    struct Channel: Decodable {
        let id: Int64
        let v: String?
        let title: String
        let cover: String?
        let description: String?
        let program_count: Int?
        let playcount: String?
        let channelType: String?
        let purchase: Purchase?
        let finished: Int?
        let novel_monthly_vip: Bool?
    }

    struct ChannelResponse: Decodable {
        let channel: Channel
    }

    struct Program: Decodable {
        let programId: Int64
        let title: String
        let duration: Int?
        let isFree: Bool?
        let fee: Int?
        let saleStatus: String?
        let canPlay: Bool?
    }

    struct ProgramsResponse: Decodable {
        let total: Int?
        let programs: [Program]?
        let version: String?
    }

    /// v2.1.5：分类接口被 WAF 拦截时返回的验证页特征。
    /// 这类响应 HTTP 200 但正文不是 JSON，必须识别为「可切换下一数据源」，
    /// 不能再直接抛 URLError(.badServerResponse)（-1011）给用户。
    static func isVerificationPage(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("access verification")
            || lower.contains("huaweicloudwaf")
            || lower.contains("captcha")
    }

    private static func requestData(_ urlString: String) async throws -> Data {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func requestString(_ urlString: String) async throws -> String {
        let data = try await requestData(urlString)
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// SSR 页 `window.__initStores=` 后的 JSON 原文（到 `;` 或 `</script>` 前）。
    static func extractInitStores(_ html: String) -> String? {
        guard let marker = html.range(of: "window.__initStores=") else { return nil }
        let tail = String(html[marker.upperBound...])
        // 用 JSONDecoder 逐字符找完整 JSON 终点，避免 SSR 内嵌字符串含分号被截断。
        var depth = 0
        var inString = false
        var escaped = false
        var endIndex: String.Index?
        for (i, ch) in tail.enumerated() {
            if inString {
                if escaped { escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true; continue }
            if ch == "{" { depth += 1 }
            if ch == "}" {
                depth -= 1
                if depth == 0 {
                    endIndex = tail.index(tail.startIndex, offsetBy: i + 1)
                    break
                }
            }
            if depth == 0, ch == ";" { break }
        }
        guard let e = endIndex else { return nil }
        return String(tail[..<e])
    }

    // MARK: - 搜索

    /// v2.2.4：source 参数化——旧 qingting 仅存量书架兼容，新入口用 wuyu_qingting。
    static func search(keyword: String, page: Int = 1,
                       source: String = SourceRegistry.QINGTING) async throws -> [Album] {
        let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let url = "https://search.qtfm.cn/v3/search?include=channel&k=\(encoded)&page=\(page)&pagesize=20"
        let data = try await requestData(url)
        let result = try JSONDecoder().decode(SearchResponse.self, from: data)
        guard result.errcode == nil || result.errcode == 0 else { throw URLError(.badServerResponse) }
        return (result.data?.data?.docs ?? [])
            .filter { $0.type == "channel_ondemand" }
            .map { Self.album(from: $0, source: source) }
    }

    private static func album(from doc: SearchDoc, source: String) -> Album {
        let paid = doc.free == false
        return Album(albumId: doc.id, title: doc.title, author: nil, teller: nil,
                     coverUrl: Self.fixCover(doc.cover), intro: doc.description,
                     category: nil, categoryId: nil, type: nil, typeId: nil,
                     status: nil, chapterCount: doc.program_count, updatedAt: nil,
                     playCount: Self.parsePlayCount(doc.playcount),
                     available: !paid, source: source, detailPath: String(doc.id))
    }

    /// "12.1亿" / "2402.7万" → Int64
    static func parsePlayCount(_ text: String?) -> Int64? {
        guard let text, !text.isEmpty else { return nil }
        let cleaned = text.trimmingCharacters(in: .whitespaces)
        let number: Double
        let multiplier: Double
        if cleaned.hasSuffix("亿") {
            number = Double(cleaned.dropLast()) ?? 0
            multiplier = 100_000_000
        } else if cleaned.hasSuffix("万") {
            number = Double(cleaned.dropLast()) ?? 0
            multiplier = 10_000
        } else {
            number = Double(cleaned) ?? 0
            multiplier = 1
        }
        return Int64(number * multiplier)
    }

    /// 站点 http 封面在 App 内统一升 https，避免 ATS 拦截。
    static func fixCover(_ url: String?) -> String? {
        guard let url else { return nil }
        if url.hasPrefix("http://") {
            return "https://" + url.dropFirst("http://".count)
        }
        return url
    }

    // MARK: - 发现分类

    /// 分类 ID → 搜索兜底关键词（v2.1.5）。
    /// 两个 JSON 域名都被 WAF 拦截时，用搜索接口按站点原始分类名取专辑，
    /// 保证发现页不空白；语义从「分类榜单」退化为「分类关键词搜索」，UI 无感。
    static let categoryFallbackKeywords: [String: String] = [
        "521": "小说", "1599": "儿童故事", "3613": "文化", "529": "情感故事",
        "537": "教育", "531": "历史", "3251": "脱口秀", "3496": "评书",
    ]

    /// 分类 ID 即站点 categories/{id}，取自首页 SSR 的 recSecList。
    static func categoryBooks(categoryId: String,
                              source: String = SourceRegistry.QINGTING) async throws -> [Album] {
        // 只允许数字分类 ID，杜绝路径注入
        guard !categoryId.isEmpty, categoryId.allSatisfy({ $0.isNumber }) else {
            throw URLError(.badURL)
        }
        // v2.1.5：三级回退。WAF 会按设备/地区拦截单一域名，单源必失败。
        // 1) qtfm.cn JSON → 2) qingting.fm JSON → 3) 分类名搜索接口。
        let jsonSources = [
            "https://webapi.qtfm.cn/api/mobile/categories/new/\(categoryId)?sex=female",
            "https://webapi.qingting.fm/api/mobile/categories/new/\(categoryId)?sex=female",
        ]
        // v2.2.5：循环变量曾用 `source`，遮蔽函数参数 source（wuyu_qingting），
        // 导致分类专辑的 source 被写成接口 URL，详情页 chapters 落入 unsupportedURL(-1002)。
        for endpoint in jsonSources {
            if let albums = try? await categoryBooksFromJSON(endpoint, categoryId: categoryId, sourceId: source), !albums.isEmpty {
                return albums
            }
        }
        if let keyword = categoryFallbackKeywords[categoryId],
           let albums = try? await search(keyword: keyword, source: source), !albums.isEmpty {
            return albums
        }
        // 全部数据源失败：抛出可读中文，不再透出 NSURLErrorDomain -1011。
        throw QingtingCategoryUnavailableError(categoryId: categoryId)
    }

    struct QingtingCategoryUnavailableError: LocalizedError {
        let categoryId: String
        var errorDescription: String? {
            "蜻蜓FM分类暂时无法加载（站点访问受限），请稍后重试或切换其他音源"
        }
    }

    /// 单个 JSON 源解析。WAF 验证页、非 JSON、字段缺失均视为该源失败。
    private static func categoryBooksFromJSON(_ urlString: String, categoryId: String,
                                               sourceId: String) async throws -> [Album] {
        let data = try await requestData(urlString)
        let text = String(data: data, encoding: .utf8)
            ?? String(decoding: data, as: UTF8.self)
        if isVerificationPage(text) { throw URLError(.badServerResponse) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modules = obj["recommend"] as? [[String: Any]] else {
            throw URLError(.badServerResponse)
        }
        var out: [Album] = []
        var seen = Set<Int64>()
        for module in modules {
            guard let md = module["data"] as? [String: Any],
                  let books = md["data"] as? [[String: Any]] else { continue }
            for b in books {
                guard let link = b["link"] as? [String: Any],
                      let idStr = link["content"] as? String,
                      let cid = Int64(idStr), seen.insert(cid).inserted else { continue }
                let title = b["title"] as? String ?? ""
                guard !title.isEmpty else { continue }
                let free = b["free"] as? Bool ?? true
                let finished = b["finished"] as? Bool ?? false
                out.append(Album(
                    albumId: cid, title: title, author: nil, teller: nil,
                    coverUrl: fixCover(b["imgUrl"] as? String),
                    intro: b["recWords"] as? String,
                    category: b["category"] as? String,
                    categoryId: Int(categoryId), type: nil, typeId: nil,
                    status: finished ? 0 : 1,
                    chapterCount: b["programCnt"] as? Int,
                    updatedAt: nil, playCount: parsePlayCount(b["playCnt"] as? String),
                    available: free, source: sourceId, detailPath: String(cid)))
            }
        }
        return out
    }

    // MARK: - 详情

    static func detail(albumId: Int64,
                       source: String = SourceRegistry.QINGTING) async throws -> Album {
        let data = try await requestData("https://webapi.qtfm.cn/api/mobile/channels/\(albumId)")
        let channel = try JSONDecoder().decode(ChannelResponse.self, from: data).channel
        let paid = channel.channelType == "paid" || channel.novel_monthly_vip == true
        return Album(albumId: channel.id, title: channel.title, author: nil, teller: nil,
                     coverUrl: fixCover(channel.cover), intro: channel.description,
                     category: nil, categoryId: channel.id == 0 ? nil : nil,
                     type: channel.channelType, typeId: nil,
                     status: channel.finished == 1 ? 0 : (channel.finished == 0 ? 1 : nil),
                     chapterCount: channel.program_count, updatedAt: nil,
                     playCount: parsePlayCount(channel.playcount),
                     available: !paid, source: source, detailPath: String(channel.id))
    }

    /// 详情.version 用于章节接口分页（服务端按版本返回节目列表）。
    static func channelVersion(albumId: Int64) async throws -> String {
        let data = try await requestData("https://webapi.qtfm.cn/api/mobile/channels/\(albumId)")
        let channel = try JSONDecoder().decode(ChannelResponse.self, from: data).channel
        return channel.v ?? "0"
    }

    // MARK: - 章节

    /// 站点每页固定 30 条；章节列表必须按 total 翻页拉全，不能只取第 1 页。
    /// v2.1.8：此前 chapters() 只请求 page_index=1，431 集专辑仅显示前 30 章。
    static let chaptersPageSize = 30
    /// 站方 total 异常时最多翻 100 页（3000 章），防御性上限，避免无限请求。
    static let chaptersMaxPages = 100

    /// 单页原语：保留按页拉取能力，供全量分页与测试使用。
    static func chaptersPage(albumId: Int64, version: String, page: Int) async throws -> ProgramsResponse {
        let encoded = version.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? version
        let url = "https://webapi.qtfm.cn/api/mobile/channels/\(albumId)/programs?version=\(encoded)&page_index=\(page)"
        let data = try await requestData(url)
        return try JSONDecoder().decode(ProgramsResponse.self, from: data)
    }

    /// 章节全量：按 total 循环翻页，返回该专辑全部节目（不再截断为 30 条）。
    static func chapters(albumId: Int64, version: String? = nil) async throws -> [Program] {
        // 不能在 ?? 右侧直接写 try? await（Swift 判定默认值表达式不支持并发），先显式解析。
        let resolvedVersion: String
        if let version { resolvedVersion = version }
        else { resolvedVersion = (try? await channelVersion(albumId: albumId)) ?? "0" }

        var all: [Program] = []
        var page = 1
        while page <= chaptersMaxPages {
            let response = try await chaptersPage(albumId: albumId, version: resolvedVersion, page: page)
            let batch = response.programs ?? []
            all.append(contentsOf: batch)
            // 站点以 total 报总数；无 total 时以「不足一页」为终止条件。
            if let total = response.total, total > 0 {
                if all.count >= total { break }
            } else if batch.count < chaptersPageSize {
                break
            }
            if batch.isEmpty { break }
            page += 1
        }
        return all
    }

    /// 章节是否收费：saleStatus != "free" 或 fee > 0 或 canPlay == false。
    static func isPaid(_ program: Program) -> Bool {
        if program.saleStatus.map({ $0 != "free" }) == true { return true }
        if (program.fee ?? 0) > 0 { return true }
        if program.canPlay == false { return true }
        return false
    }

    // MARK: - 播放

    /// HMAC-MD5(密钥, "\(cid)\(pid)\(msiteId)")，iOS 17 CryptoKit 可用。
    static func sign(channelId: Int64, programId: Int64) -> String {
        let message = "\(channelId)\(programId)\(msiteId)"
        let key = SymmetricKey(data: Data(md5Key.utf8))
        let digest = HMAC<Insecure.MD5>.authenticationCode(
            for: Data(message.utf8), using: key)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 返回可直接交给 AVFoundation 的音频 URL（站点 302 后的真实流）。
    /// 收费章节抛 PaidError，由 UI 显示「请在蜻蜓FM App 内收听」。
    static func playUrl(channelId: Int64, programId: Int64,
                        programTitle: String, isPaid: Bool) async throws -> String {
        if isPaid { throw PaidError(title: programTitle) }
        let s = sign(channelId: channelId, programId: programId)
        let url = "https://webapi.qtfm.cn/media/audio/\(channelId)/\(programId)/\(s)?msite_id=\(msiteId)"
        guard let target = URL(string: url) else { throw URLError(.badURL) }
        var req = URLRequest(url: target)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        // 不跟随 302：把站点 redirect 地址交给播放器，避免签名时效在代理侧过期。
        let (_, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse,
           let location = http.value(forHTTPHeaderField: "Location"),
           let resolved = URL(string: location, relativeTo: target)?.absoluteURL {
            return resolved.absoluteString
        }
        return url
    }
}
