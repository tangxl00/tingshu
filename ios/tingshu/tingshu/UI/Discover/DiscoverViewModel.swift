import Foundation
import SwiftData

/// 发现页数据出口：tingyou rank API 与多源分类数据统一抽象。
/// build 21 · 反馈 4/6：发现页数据跟随所选音源切换，分类按原始音源结构拉取。
protocol DiscoverDataLoading: Sendable {
    func loadRank(section: String, page: Int) async throws -> PagedResult<Album>
    func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool)
}

/// AlbumRepository（tingyou rank）+ SourceRouter（分类路由）组合实现。
/// router 为 nil 时仅 tingyou 榜单可用（单测注入假 router 覆盖多源路径）。
struct CombinedDiscoverLoader: DiscoverDataLoading {
    let repo: AlbumRepository
    let router: SourceRouter?

    func loadRank(section: String, page: Int) async throws -> PagedResult<Album> {
        try await repo.rank(section: section, page: page)
    }

    func discoverCategory(src: String, categoryId: String, page: Int) async throws -> (albums: [Album], hasMore: Bool) {
        guard let router else { throw URLError(.unsupportedURL) }
        return try await router.discoverCategory(src: src, categoryId: categoryId, page: page)
    }
}

/// 发现页 ViewModel（P1 修复：APIClient 经 attach 注入后全程复用单例，
/// 不再在每次 loadRank / loadMore 中新建 APIClient 与 AlbumRepository；
/// 增强 5.1：分区第 1 页数据本地缓存——启动先渲染上次缓存，后台静默刷新替换；
/// build 21 · 反馈 4/6：加载目标扩展为「音源 + 分类」二维，按源路由数据出口）。
@Observable
final class DiscoverViewModel {
    var albums: [Album] = []
    var hasMore = false
    /// 最近一次加载是否失败（UI 显示错误与重试）
    var loadError: String?
    /// build 24（存量 P2）：加载更多失败的用户可见反馈——轻量提示 + 重试入口，
    /// 不弹窗打断；成功后自动清除。与 loadError 分离：loadMore 失败不该清空已加载列表。
    var loadMoreFailed = false
    private var currentPage = 1
    private var currentCacheKey = "tingyou|recommend"
    private var currentTarget: LoadTarget = .tingyouRank(section: "recommend")
    private var isLoading = false
    private var repo: (any DiscoverDataLoading)?
    private var cache: (any DiscoverCacheStore)?
    /// v2.1.2：冷启动竞态暂存目标。repo 未注入 / 已有加载在跑时不静默丢弃，
    /// 当前加载结束后补跑最后一次目标——消除「打开后空白、再点一次才有数据」。
    private var pendingTarget: LoadTarget?

    /// v2.5.4：音源切换预加载——内存缓存按「音源|分类」保存第 1 页，
    /// 切源时同步命中，避免等待磁盘读取或网络返回；TTL 与磁盘缓存对齐 24h。
    private var memoryCache: [String: [Album]] = [:]
    private var memorySavedAt: [String: Date] = [:]
    private var prewarmingKeys: Set<String> = []
    private let memoryTTL: TimeInterval = 24 * 60 * 60

    /// 加载目标（build 21）：tingyou 榜单 section 或某源某分类。
    enum LoadTarget: Equatable {
        case tingyouRank(section: String)
        case category(src: String, categoryId: String)
    }

    /// 幂等注入共享客户端（AppContainer.apiClient）与本地缓存。
    /// 默认使用磁盘缓存（build 24：启动一次性清理多源时代孤儿键）；
    /// v1.4.1：合法键前缀扩至 bili| / ting59|（浏览区新增两源的「src|cat」分区键，
    /// 否则每次 attach 会把上一会话写入的这两源缓存当孤儿清掉）；
    /// 单测可注入假实现验证「优先读缓存」路径。
    func attach(apiClient: APIClient, sourceRouter: SourceRouter? = nil, cache: (any DiscoverCacheStore)? = DiskDiscoverCache(validKeyPrefixes: ["tingyou|", "bili|"])) {
        attach(loader: CombinedDiscoverLoader(
            repo: AlbumRepository(apiClient: apiClient), router: sourceRouter), cache: cache)
    }

    /// 测试入口：直接注入假数据源（tingshuTests/DiscoverCacheTests）。
    func attach(loader: any DiscoverDataLoading, cache: (any DiscoverCacheStore)? = DiskDiscoverCache()) {
        guard repo == nil else { return }
        repo = loader
        self.cache = cache
        // v2.1.2：注入完成后补跑「onAppear 早于 .task」期间暂存的目标。
        if let queued = pendingTarget {
            pendingTarget = nil
            Task { await self.load(target: queued) }
        }
    }

    /// 缓存键：按「音源|分类」分区（旧版只有 section 一个维度， tingyou 沿用旧键兼容历史缓存）。
    private static func cacheKey(for target: LoadTarget) -> String {
        switch target {
        case .tingyouRank(let section): return "tingyou|\(section)"
        case .category(let src, let cat) where src == SourceRegistry.BILI && cat == "hot":
            // v2.5.8：B站热门每次换混排，缓存键带组签名，避免旧会话内容闪现。
            return "\(src)|\(cat)|\(BiliHotIPs.cacheToken)"
        case .category(let src, let cat): return "\(src)|\(cat)"
        }
    }

    /// 统一加载入口（第 1 页）。源不支持（已下架源抛 unsupportedURL）时置 loadError。
    /// build 24：整页重载时同步清除加载更多的失败态。
    func load(target: LoadTarget) async {
        // v2.1.2 · 冷启动修复：repo 尚未注入时不再静默丢弃，暂存目标并在注入后补跑。
        // 原实现 `guard let repo = repo ... else { return }` 会让 onAppear 早于 .task 的
        // loadCurrent() 直接返回——列表空、loadError 也空，用户须再点一次才加载。
        guard let repo else {
            pendingTarget = target
            return
        }
        // 已有加载在跑（切分类 / onAppear 与 .task 重入）：暂存最新目标，
        // 待当前结束后补跑，避免用户操作被静默吞掉。
        if isLoading {
            // v2.5.4：切源时即使上一请求仍在跑，也先同步显示目标缓存，
            // 再排队等当前请求结束后补跑，避免等待期间停留在旧源列表。
            if target != currentTarget {
                let key = Self.cacheKey(for: target)
                albums = freshMemory(key)
                    ?? cache?.loadSectionFresh(key, ttlSeconds: DiskDiscoverCache.defaultTTLSeconds)
                    ?? []
            }
            pendingTarget = target
            return
        }
        await performLoad(target: target, repo: repo)
        // 补跑排队的最新目标（与刚完成目标相同则跳过，避免重复请求）
        if let queued = pendingTarget, queued != target {
            pendingTarget = nil
            await load(target: queued)
        } else {
            pendingTarget = nil
        }
    }

    /// 单次加载：失败时按网络层口径判定是否瞬时故障，是则再自动重试一次。
    /// v2.1.2：听友FM 冷启动偶发 TLS 握手/连接抖动，APIClient 已有传输层重试，
    /// 这里补一次应用层重试覆盖「首次请求恰在重试预算耗尽窗口」的场景。
    private func performLoad(target: LoadTarget, repo: any DiscoverDataLoading) async {
        let targetChanged = target != currentTarget
        isLoading = true
        currentTarget = target
        currentCacheKey = Self.cacheKey(for: target)
        currentPage = 1
        loadError = nil
        loadMoreFailed = false

        // v2.5.4：切源 / 切分类时目标变化，立即用该目标缓存替换旧源列表；
        // v2.4.2 原有「仅当前列表为空才读缓存」会在切源时把旧源内容留到网络返回。
        if targetChanged {
            albums = freshMemory(currentCacheKey)
                ?? cache?.loadSectionFresh(currentCacheKey, ttlSeconds: DiskDiscoverCache.defaultTTLSeconds)
                ?? []
        } else if albums.isEmpty,
                  let cached = cache?.loadSectionFresh(currentCacheKey, ttlSeconds: DiskDiscoverCache.defaultTTLSeconds),
                  !cached.isEmpty {
            albums = cached
        }

        do {
            let result: PagedResult<Album>
            do {
                result = try await fetch(target: target, page: 1)
            } catch {
                // 仅对连接级瞬时故障重试一次；业务错误（不支持的源/解析失败）直达 UI。
                guard Self.isTransientLoadFailure(error) else { throw error }
                try? await Task.sleep(nanoseconds: 600_000_000)
                result = try await fetch(target: target, page: 1)
            }
            // v2.5.7：等待期间目标若已变化、或已有排队的新目标，则丢弃过期结果。
            // 旧实现只比 currentTarget，而切源时新目标仅进 pendingTarget 排队，
            // 旧请求完成仍会把 A 源列表写进 albums，闪现后才补跑 B 源。
            guard currentTarget == target,
                  pendingTarget == nil || pendingTarget == target else {
                isLoading = false
                return
            }
            albums = result.items
            hasMore = result.hasMore
            if !result.items.isEmpty {
                remember(currentCacheKey, albums: result.items)
                try? cache?.saveSection(currentCacheKey, albums: result.items)
            }
        } catch {
            // v2.5.7：目标已切换（含排队新目标）时，不把旧源的错误/旧缓存写进当前页面。
            guard currentTarget == target,
                  pendingTarget == nil || pendingTarget == target else {
                isLoading = false
                return
            }
            // v2.4.2：网络失败时用过期缓存兜底（比空白页好），仍如实显示错误。
            if albums.isEmpty, let stale = cache?.loadSection(currentCacheKey), !stale.isEmpty {
                albums = stale
            }
            // build 21 · 反馈 4：不支持的源 / 加载失败如实上报，不静默显示空列表
            loadError = Self.describe(error)
            print("Discover load error: \(error)")
        }
        isLoading = false
    }

    /// 瞬时故障判定：连接级 URLError、APIClient 传输层重试耗尽错误，
    /// 以及 v2.1.3 的 URLError.cancelled(-999)。
    /// - cancelled 是 SwiftUI `.task` 在冷启动视图重渲染/切 Tab 时取消网络请求
    ///   的典型报错（真机截图「加载失败：cancelled」）。该错误本身不代表业务失败，
    ///   重发请求即可恢复；Screen 层已改用非结构化 Task 避免取消传播，此处为兜底。
    ///   与 RetryConfig.connectionErrorCodes + ConnectionRetryExhaustedError 同源。
    private static func isTransientLoadFailure(_ error: Error) -> Bool {
        if error is ConnectionRetryExhaustedError { return true }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return true }
            // v2.1.10：badURL(-1000) 为网络层偶发的 URL 解析失败（服务端实测正常），
            // 与 cancelled 同属可恢复瞬时故障，纳入一次应用层重试；不改
            // RetryConfig.connectionErrorCodes（该集合专管传输层且已有守卫断言）。
            if urlError.code == .badURL { return true }
            return RetryConfig.isConnectionError(urlError)
        }
        return false
    }

    /// 兼容入口：tingyou 榜单（旧调用方 DiscoverScreen.task 之外的书架等处）。
    func loadRank(section: String) async {
        await load(target: .tingyouRank(section: section))
    }

    func loadMore() async {
        guard let repo = repo, !isLoading, hasMore, loadError == nil else { return }
        // v2.5.7：捕获本次翻页的目标与页码；切源后旧页结果不得追加到新源列表。
        let target = currentTarget
        let page = currentPage + 1
        isLoading = true
        currentPage = page
        do {
            let result = try await fetch(target: target, page: page)
            guard currentTarget == target,
                  pendingTarget == nil || pendingTarget == target else {
                isLoading = false
                return
            }
            // 发现页增强：翻页追加前按 albumId 去重，避免接口偶发重复条目
            // 在列表里出现两次（首屏 load 不在此路径，无需处理）。
            let seen = Set(albums.map(\.albumId))
            let fresh = result.items.filter { !seen.contains($0.albumId) }
            albums.append(contentsOf: fresh)
            hasMore = result.hasMore
            loadMoreFailed = false
            // v2.4.2：翻页结果落盘（仅前 3 页，控制磁盘占用；离线可翻页）。
            if currentPage <= 3 {
                try? cache?.saveSection(currentCacheKey, albums: albums)
            }
        } catch {
            currentPage -= 1 // 失败回退页码，允许重试同一页
            // build 24（存量 P2）：失败置轻量反馈态（UI 尾部显示提示 + 重试入口），
            // 不清空已加载列表、不弹窗打断
            loadMoreFailed = true
            print("Discover loadMore error: \(error)")
        }
        isLoading = false
    }

    private func fetch(target: LoadTarget, page: Int) async throws -> PagedResult<Album> {
        switch target {
        case .tingyouRank(let section):
            return try await repo!.loadRank(section: section, page: page)
        case .category(let src, let categoryId):
            let r = try await repo!.discoverCategory(src: src, categoryId: categoryId, page: page)
            return PagedResult(items: r.albums, hasMore: r.hasMore)
        }
    }

    /// v2.5.4：后台预热指定目标第 1 页到内存缓存。不触碰 albums / currentTarget，
    /// 避免与用户正在浏览的音源互相干扰；失败静默，切到该源仍走正常错误提示。
    func prewarm(targets: [LoadTarget]) async {
        guard let repo else { return }
        for target in targets {
            let key = Self.cacheKey(for: target)
            if freshMemory(key) != nil { continue }
            if let cached = cache?.loadSectionFresh(key, ttlSeconds: memoryTTL), !cached.isEmpty {
                remember(key, albums: cached)
                continue
            }
            guard prewarmingKeys.insert(key).inserted else { continue }
            do {
                let paged = try await fetch(target: target, page: 1)
                if !paged.items.isEmpty {
                    remember(key, albums: paged.items)
                    try? cache?.saveSection(key, albums: paged.items)
                }
            } catch {
                // 预热失败不影响前台浏览。
            }
            prewarmingKeys.remove(key)
        }
    }

    private func remember(_ key: String, albums: [Album]) {
        memoryCache[key] = albums
        memorySavedAt[key] = Date()
    }

    private func freshMemory(_ key: String) -> [Album]? {
        guard let savedAt = memorySavedAt[key],
              let albums = memoryCache[key],
              !albums.isEmpty,
              Date().timeIntervalSince(savedAt) <= memoryTTL else { return nil }
        return albums
    }

    private static func describe(_ error: Error) -> String {
        if let urlError = error as? URLError, urlError.code == .unsupportedURL {
            return "该源暂不支持发现页"
        }
        // build 44 · 反馈 5（听友FM TLS）：实测该音源证书链有效（Google Trust Services WE1，
        // 在本地 27 锚点集合内且锚点为 additive 模式），失败为外部间歇性 TLS 握手问题，
        // 客户端无法根治——把原始「A TLS error caused the secure connection to fail」
        // 映射成人话 + 规避建议（换音源），避免用户误以为 App 故障。
        if let urlError = error as? URLError, urlError.code == .secureConnectionFailed {
            return "安全连接失败：该音源服务器暂时无法建立加密连接，请稍后重试或切换其他音源"
        }
        // v2.1.10：badURL(-1000) 原文案是英文，用户只见「加载失败：bad URL」无法理解。
        // 该错误为网络层偶发的 URL 解析失败（非音源故障），映射到可操作中文提示。
        if let urlError = error as? URLError, urlError.code == .badURL {
            return "网络异常，请重试或切换网络"
        }
        // v2.1.3：cancelled 原文案是英文，用户只见「加载失败：cancelled」无法理解。
        // 该错误为视图/任务取消导致的请求中断，映射到可操作中文提示。
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return "加载被中断，请重试"
        }
        return "加载失败：\(error.localizedDescription)"
    }
}
