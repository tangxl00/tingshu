import Foundation

/// 悦听有声书（ytysxs.com）适配器。
///
/// v2.0.2 重新接入（对齐用户「按原有节奏接入音源，并拉取分类/封面」）：
/// - 搜索 / 发现分类：读随包本地索引 ytysxs_index.txt（title|cover|category），
///   零网络请求——彻底规避站点站内搜索的滑块验证，离线可用。
/// - 详情：`/<bookId>.html` 解析 og:title / og:image / data-tracks-url 播放列表引用。
/// - 章节：AudioIgniter playlist JSON 的 tracks（audio 即 mp3.ytysxs.top 直链）。
/// - 播放：章节直链白名单自检（仅 https 且 host 为 ytysxs.top 域）。
///
/// 稳定性约定（用户确认方案）：
/// - 验证页检测：详情/章节返回内容命中 captcha 特征时抛 YtysxsUnavailableError，
///   UI 明确提示「暂不可用，可切换其他音源」，不把验证页当数据解析（避免误报「加载成功」）。
/// - 缓存兜底：详情与章节进程内缓存 + 章节列表落盘缓存（24h TTL），
///   冷启动直接读盘，避免每次打开书都串行重拉详情页 + playlist JSON。
/// - 预取：详情解析完成后后台预取章节，用户点目录时通常已命中，不阻塞 UI。
/// - 传输：URLSession 默认发送 Accept-Encoding 并自动解压 gzip；
///   悦听专用超时 8s / 连接重试 1 次，避免站点 SSL EOF 时拖到 45s+。
/// - 合规底线：不识别/伪造验证码、不模拟滑块轨迹；仅访问站点公开页面与公开 JSON。
actor YtysxsAdapter: Sendable {

    static let SRC = "ytysxs"
    static let BASE = "https://www.ytysxs.com"
    static let AUDIO_HOST = "mp3.ytysxs.top"

    /// 悦听专用重试预算：站点偶发 SSL EOF / 502，全局 3 次尝试会把单次拖到 ~47s。
    /// 这里只重试 1 次（共 2 次），退避 0.5s；超时在 fetchHtml 用 8s 覆盖全局 15s。
    static let transportRetry = RetryConfig(
        maxRetries: 0,
        backoffSecs: [],
        transportBackoffSecs: [0.5],
        connectionMaxRetries: 1
    )
    static let requestTimeout: TimeInterval = 8
    static let diskCacheTTLSeconds: TimeInterval = 24 * 3600

    /// 站点验证/反爬拦截特征（命中即视为「源暂不可用」，不做自动绕过）。
    static let antibotPatterns = [
        "搜索驗證", "搜索验证", "安全检查", "安全验证",
        "cf-turnstile", "滑动验证", "滑块验证",
    ]

    /// 悦听源暂不可用（站点验证拦截 / 非 JSON 响应）。UI 按 LocalizedError 文案透出。
    struct YtysxsUnavailableError: LocalizedError, Sendable {
        let detail: String
        var errorDescription: String? {
            "悦听音源暂时不可用（\(detail)），请稍后重试或切换其他音源"
        }
    }

    // ---- 数据形态 ----

    struct IndexRow: Sendable, Equatable {
        let bookId: Int64
        let title: String
        let cover: String?
        let category: String
    }

    struct PlaylistRef: Sendable, Equatable {
        let pid: Int64
        let url: String
    }

    struct YtysxsDetail: Sendable, Equatable {
        let title: String
        let cover: String?
        let intro: String?
        let playlists: [PlaylistRef]
    }

    struct Track: Codable, Sendable, Equatable {
        let title: String
        let subtitle: String
        let audio: String
        let cover: String
    }

    // ---- 正则 ----

    private static let reTracksUrl = try! NSRegularExpression(
        pattern: #"data-tracks-url="([^"]*(?:audioigniter/v1/playlist/(\d+)|audioigniter_playlist_id=(\d+))[^"]*)""#)
    private static let reOgTitle = try! NSRegularExpression(
        pattern: #"<meta\s+property="og:title"\s+content="([^"]+)""#)
    private static let reOgImage = try! NSRegularExpression(
        pattern: #"<meta\s+property="og:image"\s+content="([^"]+)""#)
    private static let reOgDesc = try! NSRegularExpression(
        pattern: #"<meta\s+property="og:description"\s+content="([^"]+)""#)
    private static let reEntryTitle = try! NSRegularExpression(
        pattern: #"<h1[^>]*class="entry-title"[^>]*>([\s\S]*?)</h1>"#)
    private static let reTag = try! NSRegularExpression(pattern: #"<[^>]*>"#)

    private let apiClient: APIClient
    private let diskCache: YtysxsDiskCache
    private var indexCache: [IndexRow]?
    private var indexById: [Int64: IndexRow]?
    private var detailCache: [Int64: YtysxsDetail] = [:]
    private var tracksCache: [Int64: [Track]] = [:]
    private var prefetchStarted: Set<Int64> = []

    init(apiClient: APIClient, diskCache: YtysxsDiskCache? = nil) {
        self.apiClient = apiClient
        self.diskCache = diskCache ?? YtysxsDiskCache()
    }

    // ---- 验证页检测（纯函数） ----

    static func isAntibot(_ text: String) -> Bool {
        antibotPatterns.contains { text.localizedCaseInsensitiveContains($0) }
    }

    // ---- 本地索引（纯函数 + 随包加载） ----

    /// 解析索引文本：每行 `bookId|title|cover|category`，标题中的 `|` 已在生成阶段替换。
    static func parseIndex(_ raw: String) -> [IndexRow] {
        var rows: [IndexRow] = []
        var seen = Set<Int64>()
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 4,
                  let bid = Int64(parts[0].trimmingCharacters(in: .whitespaces)),
                  !parts[1].isEmpty, seen.insert(bid).inserted else { continue }
            let cover = parts[2].isEmpty ? nil : String(parts[2])
            rows.append(IndexRow(bookId: bid,
                                 title: String(parts[1]),
                                 cover: cover,
                                 category: String(parts[3])))
        }
        return rows
    }

    /// 本地索引搜索：前缀命中优先，其次子串命中；同档按标题长度升序（短标题更相关）。
    /// 纯函数，XCTest 可用黄金样本锁定。
    static func searchIndex(_ rows: [IndexRow], keyword: String) -> [IndexRow] {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return [] }
        var prefix: [IndexRow] = []
        var substring: [IndexRow] = []
        for row in rows {
            let t = row.title.lowercased()
            // 书名号开头（《关键词》）与裸开头都算前缀命中
            if t.hasPrefix("《" + kw) || t.hasPrefix(kw) {
                prefix.append(row)
            } else if t.contains(kw) {
                substring.append(row)
            }
        }
        prefix.sort { $0.title.count < $1.title.count }
        substring.sort { $0.title.count < $1.title.count }
        return Array((prefix + substring).prefix(30))
    }

    /// 随包索引只读一次（actor 内缓存）。缺失时返回空数组，UI 如实显示无结果。
    private func loadIndex() -> [IndexRow] {
        if let cache = indexCache { return cache }
        guard let url = Bundle.main.url(forResource: "ytysxs_index", withExtension: "txt"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            indexCache = []
            indexById = [:]
            return []
        }
        let rows = Self.parseIndex(raw)
        indexCache = rows
        indexById = Dictionary(uniqueKeysWithValues: rows.map { ($0.bookId, $0) })
        return rows
    }

    /// 详情失败时的索引占位：标题/封面来自随包索引，无需网络。
    func indexRow(bookId: Int64) -> IndexRow? {
        _ = loadIndex()
        return indexById?[bookId]
    }

    func search(keyword: String) -> [IndexRow] {
        Self.searchIndex(loadIndex(), keyword: keyword)
    }

    /// 发现分类：从本地索引按 category 过滤（零网络），返回书籍行。
    func categoryRows(categoryId: String, page: Int, pageSize: Int = 20) -> (rows: [IndexRow], hasMore: Bool) {
        let all = loadIndex().filter { $0.category == categoryId }
        let start = max(0, (page - 1) * pageSize)
        guard start < all.count else { return ([], false) }
        let end = min(start + pageSize, all.count)
        return (Array(all[start..<end]), end < all.count)
    }

    // ---- 详情 ----

    func detail(albumId: Int64) async throws -> YtysxsDetail {
        if let cached = detailCache[albumId] { return cached }
        guard albumId > 0 else { throw URLError(.badURL) }
        let html = try await fetchHtml("\(Self.BASE)/\(albumId).html")
        guard !Self.isAntibot(html) else {
            throw YtysxsUnavailableError(detail: "站点验证拦截")
        }
        let detail = Self.parseDetailHtml(html)
        detailCache[albumId] = detail
        // 详情已解析出 playlist 引用，后台预取章节；不阻塞当前调用。
        schedulePrefetch(albumId: albumId)
        return detail
    }

    /// 详情页解析（纯函数）：og:title 优先、h1.entry-title 兜底；封面 og:image；
    /// 简介 og:description；播放列表 data-tracks-url（路径式与查询式均支持）。
    static func parseDetailHtml(_ html: String) -> YtysxsDetail {
        let title = firstMatch(reOgTitle, 1, in: html).isEmpty
            ? decode(Self.stripTags(firstMatch(reEntryTitle, 1, in: html)))
            : decode(firstMatch(reOgTitle, 1, in: html))
        let cover = firstMatch(reOgImage, 1, in: html)
        let intro = decode(firstMatch(reOgDesc, 1, in: html))
        var playlists: [PlaylistRef] = []
        var seen = Set<Int64>()
        let ns = html as NSString
        reTracksUrl.enumerateMatches(in: html, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m = m else { return }
            let url = group(m, 1, in: html)
            let pid = Int64(group(m, 2, in: html)) ?? Int64(group(m, 3, in: html))
            guard let pid = pid, seen.insert(pid).inserted else { return }
            playlists.append(PlaylistRef(pid: pid, url: url))
        }
        return YtysxsDetail(title: title,
                            cover: cover.isEmpty ? nil : cover,
                            intro: intro.isEmpty ? nil : intro,
                            playlists: playlists)
    }

    // ---- 章节 ----

    /// 章节列表：内存缓存 → 24h 磁盘缓存 → 网络（详情页 HTML + playlist JSON）。
    /// forceRefresh 用于下拉刷新，跳过磁盘缓存并覆盖写入。
    func chapters(albumId: Int64, forceRefresh: Bool = false) async throws -> [Track] {
        if !forceRefresh, let cached = tracksCache[albumId] { return cached }
        if !forceRefresh, let disk = diskCache.load(bookId: albumId, ttl: Self.diskCacheTTLSeconds) {
            tracksCache[albumId] = disk
            return disk
        }
        let detail = try await detail(albumId: albumId)
        guard !detail.playlists.isEmpty else { return [] }
        let tracks = try await fetchTracks(playlists: detail.playlists)
        tracksCache[albumId] = tracks
        diskCache.save(bookId: albumId, tracks: tracks)
        return tracks
    }

    /// 串行拉取全部 playlist JSON（站点 AudioIgniter 接口，查询式 URL 可用；
    /// REST 端点实测 401，不要改）。
    private func fetchTracks(playlists: [PlaylistRef]) async throws -> [Track] {
        var out: [Track] = []
        for pl in playlists {
            let body = try await fetchHtml(pl.url)
            guard !Self.isAntibot(body) else {
                throw YtysxsUnavailableError(detail: "章节列表验证拦截")
            }
            out.append(contentsOf: Self.parseTracksJson(body))
        }
        return out
    }

    /// 详情成功后立即预取，避免用户点目录时才串行等待。
    /// 同一 albumId 只预取一次；失败静默（正式 chapters 调用仍会如实报错）。
    private func schedulePrefetch(albumId: Int64) {
        guard !prefetchStarted.contains(albumId) else { return }
        prefetchStarted.insert(albumId)
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.chapters(albumId: albumId)
        }
    }

    /// 手动失效（下拉刷新入口）：清内存 + 磁盘，下次 chapters 走网络。
    func invalidate(bookId: Int64) {
        tracksCache[bookId] = nil
        prefetchStarted.remove(bookId)
        diskCache.remove(bookId: bookId)
    }

    /// AudioIgniter playlist JSON 解析（纯函数）：缺 title/audio 或 audio 为空的条目跳过。
    /// 返回空数组即视为「章节暂不可用」，由调用方给出明确提示，不静默当成功。
    static func parseTracksJson(_ raw: String) -> [Track] {
        guard let data = raw.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        var out: [Track] = []
        for obj in arr {
            guard let title = obj["title"] as? String, !title.isEmpty,
                  let audio = obj["audio"] as? String, !audio.isEmpty else { continue }
            out.append(Track(title: decode(title),
                             subtitle: decode(obj["subtitle"] as? String ?? ""),
                             audio: audio,
                             cover: obj["cover"] as? String ?? ""))
        }
        return out
    }

    // ---- 播放地址 ----

    /// 按 albumId + chapterIdx 取直链（复用章节缓存，缓存未命中则重新拉取章节）。
    func playUrl(albumId: Int64, chapterIdx: Int) async throws -> String {
        let tracks = try await chapters(albumId: albumId)
        guard chapterIdx >= 0, chapterIdx < tracks.count else {
            throw URLError(.resourceUnavailable)
        }
        return try Self.validateAudioUrl(tracks[chapterIdx].audio)
    }

    /// 音频直链白名单自检（纯函数）：仅 https 且 host 为 ytysxs.top 或其子域。
    static func validateAudioUrl(_ url: String) throws -> String {
        guard !url.isEmpty,
              let u = URL(string: url),
              let scheme = u.scheme?.lowercased(), scheme == "https",
              let host = u.host()?.lowercased() else {
            throw URLError(.badURL)
        }
        guard host == AUDIO_HOST || host.hasSuffix(".ytysxs.top") else {
            throw URLError(.badURL) // 音频地址不在悦听白名单内，已拦截
        }
        return url
    }

    // ---- HTTP ----

    /// 悦听专用：8s 超时 + 连接重试 1 次。URLSession 默认带 Accept-Encoding 并自动
    /// 解压 gzip，这里不覆盖该头（实测站点 gzip 后 65KB → 约 10KB）。
    private func fetchHtml(_ url: String) async throws -> String {
        try await apiClient.fetchHTML(url,
                                      headers: ["User-Agent": APIClient.browserUA],
                                      retry: Self.transportRetry,
                                      timeout: Self.requestTimeout)
    }

    // ---- 纯函数工具 ----

    private static func group(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String {
        guard let r = Range(m.range(at: i), in: s) else { return "" }
        return String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMatch(_ re: NSRegularExpression, _ i: Int, in s: String) -> String {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return "" }
        return group(m, i, in: s)
    }

    private static func stripTags(_ s: String) -> String {
        reTag.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }

    private static func decode(_ s: String) -> String {
        MsrcHtml.decodeHTMLEntities(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// 悦听章节列表磁盘缓存（Caches/YtysxsCache/<bookId>.json）。
/// 只存章节元数据（title/audio/cover），不含用户下载音频；可被 CacheCleaner 一并清理。
final class YtysxsDiskCache: @unchecked Sendable {
    private let dir: URL
    private let lock = NSLock()

    private struct Envelope: Codable {
        let savedAt: TimeInterval
        let tracks: [YtysxsAdapter.Track]
    }

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YtysxsCache", isDirectory: true)
        self.dir = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    static func directoryURL() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YtysxsCache", isDirectory: true)
    }

    func load(bookId: Int64, ttl: TimeInterval) -> [YtysxsAdapter.Track]? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL(bookId)),
              let env = try? JSONDecoder().decode(Envelope.self, from: data),
              Date().timeIntervalSince1970 - env.savedAt < ttl else { return nil }
        return env.tracks
    }

    func save(bookId: Int64, tracks: [YtysxsAdapter.Track]) {
        guard !tracks.isEmpty else { return }
        let env = Envelope(savedAt: Date().timeIntervalSince1970, tracks: tracks)
        guard let data = try? JSONEncoder().encode(env) else { return }
        lock.lock()
        defer { lock.unlock() }
        try? data.write(to: fileURL(bookId), options: .atomic)
    }

    func remove(bookId: Int64) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL(bookId))
    }

    static func clearAll() {
        let dir = directoryURL()
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)
        }
    }

    private func fileURL(_ bookId: Int64) -> URL {
        dir.appendingPathComponent("\(bookId).json")
    }
}
