import Foundation

/// GitHub Release 检查更新结果
struct UpdateInfo {
    let latestVersion: String
    let changelog: String
    let htmlUrl: String
    let apkUrl: String?
    /// iOS 安装包直链（unsigned IPA），用于跳转到浏览器下载后自签。
    let ipaUrl: String?

    /// 加速下载链接（国内镜像），主下载按钮使用；非 GitHub 直链原样返回。
    var ipaDownloadURL: String? { DownloadMirrors.primary(for: ipaUrl) }

    /// 全部下载候选：镜像优先，原直链兜底。供 UI 展示，镜像失效可手动切换。
    var ipaCandidates: [String] { DownloadMirrors.candidates(for: ipaUrl) }

    /// 从 IPA 资产名解析出的 iOS 版本（如 1.4.6）。iOS 检查更新必须以它为准，
    /// 不能拿 Release tag 比较——tag 跟随 Android 版本号（如 v1.2.7），与 iOS 版本不同步。
    let iosVersion: String?
    let publishedAt: String?

    /// 弹窗副标题：当前版本 → 最新版本 · 发布日期
    var versionLine: String {
        let current = Self.currentVersion
        let latest = displayVersion
        let date = publishedAt ?? ""
        return "v\(current) → v\(latest)\(date.isEmpty ? "" : " · \(date)")"
    }

    /// 用于展示的版本号：优先 IPA 里的 iOS 版本，回退到 tag。
    var displayVersion: String {
        if let iosVersion, !iosVersion.isEmpty { return iosVersion }
        return latestVersion
    }

    /// 是否有新版本：iOS 必须比 IPA 里的版本；没有 IPA 资产时不误报更新。
    var hasNewer: Bool {
        guard let iosVersion, !iosVersion.isEmpty else { return false }
        return Self.isNewer(current: Self.currentVersion, ipa: iosVersion)
    }

    /// 纯函数版本判断，便于单元测试（不依赖测试 bundle 的 CFBundleShortVersionString）。
    static func isNewer(current: String, ipa: String?) -> Bool {
        guard let ipa, !ipa.isEmpty else { return false }
        return compare(current, ipa) < 0
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    /// 语义化版本比较：相等 0，前者大 1，前者小 -1
    static func compare(_ a: String, _ b: String) -> Int {
        func numbers(_ s: String) -> [Int] {
            s.split(separator: ".").map { part in
                let digits = String(part.filter { $0.isNumber })
                return Int(digits) ?? 0
            }
        }
        let pa = numbers(a)
        let pb = numbers(b)
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y ? 1 : -1 }
        }
        return 0
    }

    /// 从 IPA 资产名解析 iOS 版本与构建号。
    /// 支持 `TingYou-unsigned-1.4.6-61.ipa`（CI 打包命名）与 `TingYou-unsigned-1.4.6.ipa`。
    static func parseIPAVersion(_ name: String) -> (version: String, build: String?)? {
        guard name.hasPrefix("TingYou-unsigned-"), name.hasSuffix(".ipa") else { return nil }
        let core = String(name.dropFirst("TingYou-unsigned-".count).dropLast(".ipa".count))
        let parts = core.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, !first.isEmpty else { return nil }
        // 版本段必须形如 x.y.z
        let nums = first.split(separator: ".").map { $0.allSatisfy(\.isNumber) }
        guard nums.count >= 2, nums.allSatisfy({ $0 }) else { return nil }
        return (first, parts.count > 1 ? parts[1] : nil)
    }
}

/// 国内下载加速镜像（v2.0.6）。
///
/// GitHub Release 直链在国内无代理环境下跨境链路慢、易超时；把 `browser_download_url`
/// 前置镜像域名让请求走国内中转。只改下载链接，检查更新 API 仍走官方（请求体小）。
/// 镜像站可能失效，因此提供多个候选 + 原直链兜底，UI 允许用户手动切换。
enum DownloadMirrors {
    /// 依次尝试的镜像前缀；拼接方式为 `前缀 + 原 GitHub 直链`。
    static let prefixes: [String] = [
        "https://gh-proxy.com/",
        "https://ghproxy.net/",
    ]

    /// 把 GitHub 直链转成首选镜像链接；非 GitHub 链接原样返回。
    static func primary(for url: String?) -> String? {
        guard let url, !url.isEmpty else { return nil }
        guard isGitHubReleaseAsset(url), let first = prefixes.first else { return url }
        return first + url
    }

    /// 生成候选列表：各镜像 + 原直链兜底，去重保序。
    static func candidates(for url: String?) -> [String] {
        guard let url, !url.isEmpty else { return [] }
        guard isGitHubReleaseAsset(url) else { return [url] }
        var result = prefixes.map { $0 + url }
        result.append(url)
        return result
    }

    /// 只对 release 资产直链加速，api.github.com / Release 页面不动。
    static func isGitHubReleaseAsset(_ url: String) -> Bool {
        url.hasPrefix("https://github.com/") && url.contains("/releases/download/")
    }
}

private enum UpdateError: LocalizedError {
    case badStatus(Int)
    case badJSON

    var errorDescription: String? {
        switch self {
        case .badStatus(let code): return "检查更新失败（HTTP \(code)）"
        case .badJSON: return "检查更新失败，返回数据异常"
        }
    }
}

/// 检查更新：读取 tangxl00/tingshu 的最新 Release
enum AppUpdate {
    /// 检查更新 API 候选（v2.0.8）。
    ///
    /// GitHub 匿名 API 限额 60 次/小时/IP；国内蜂窝/宽带共享 NAT 出口极易触发 HTTP 403。
    /// 官方优先，403 / 超时 / 解析失败自动切下一个源；实测 gh-proxy.com 的 API 代理
    /// 返回完整 JSON（约 1s）。ghproxy.net 不支持 API 代理，故不列入。
    static let apiURLs: [String] = [
        "https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/latest",
        "https://api.github.com/repos/tangxl00/tingshu/releases/latest",
        "https://gh-proxy.com/https://api.github.com/repos/tangxl00/tingshu/releases/latest",
    ]
    private static let fallbackURL = "https://github.com/tangxl00/tingshu/releases/latest"

    /// v2.5.1：更新源短码（只存分类，不存 URL）。
    private static func updateSourceCode(for url: String) -> String {
        if url.contains("gh-proxy.com") { return "proxy" }
        if url.contains("api.github.com") { return "github" }
        if url.contains("1519991450-0vywqjh2s7") { return "cloud" }
        return "other"
    }

    /// v2.5.1：失败原因短码（只存分类，不存错误原文）。
    private static func updateFailureCode(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "timeout"
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
                 .notConnectedToInternet, .dnsLookupFailed: return "network"
            default: return "other"
            }
        }
        if let updateError = error as? UpdateError {
            switch updateError {
            case .badStatus(let code):
                if code == 403 { return "http_403" }
                return code >= 500 ? "http_5xx" : "http_4xx"
            case .badJSON: return "parse"
            }
        }
        return "other"
    }

    /// v2.2.1：对齐「读书」双保险——遍历全部 API 源，取版本最高者。
    ///
    /// 中转源（云函数）元数据可能滞后；只看首个成功源会把新版本误判为「已是最新」。
    /// 因此所有源都请求，以版本号最高者为准；全部失败才抛错。
    static func check() async throws -> UpdateInfo {
        var best: UpdateInfo?
        var lastError: Error = UpdateError.badJSON
        for api in apiURLs {
            do {
                let info: UpdateInfo
                if api == apiURLs[0] {
                    info = try await UpdateGate.shared.load(sendStatistics: true)
                } else {
                    info = try await fetch(from: api).info
                }
                let candidate = info.iosVersion ?? info.latestVersion
                if let bestCandidate = best {
                    let bestVersion = bestCandidate.iosVersion ?? bestCandidate.latestVersion
                    if UpdateInfo.compare(candidate, bestVersion) > 0 {
                        best = info
                    }
                } else {
                    best = info
                }
            } catch {
                lastError = error
                // v2.4.6 / v2.5.1：匿名网络失败计数（源 + 原因短码，不含错误原文）。
                UsageTracker.shared.recordNetworkFailure(
                    source: Self.updateSourceCode(for: api),
                    reason: Self.updateFailureCode(for: error)
                )
            }
        }
        guard let best else { throw lastError }
        return best
    }

    static func updateRequest(for url: URL, identity: DeviceIdStore = .shared,
                              sendStatistics: Bool = true) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TingYou/\(UpdateInfo.currentVersion)", forHTTPHeaderField: "User-Agent")
        if sendStatistics, url.scheme?.lowercased() == "https",
           url.host?.lowercased() == "1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com",
           url.absoluteString == apiURLs[0], let id = identity.current {
            request.setValue(id, forHTTPHeaderField: "X-Private-Device-Id")
        }
        return request
    }

    static func fetch(from apiURL: String, sendStatistics: Bool = false) async throws -> UpdateGate.Result {
        guard let url = URL(string: apiURL) else { throw UpdateError.badJSON }
        let request = updateRequest(for: url, sendStatistics: sendStatistics)
        // 自有源禁止重定向，包含更新策略的响应必须来自原始 HTTPS 地址。
        let session = apiURL == apiURLs[0] ? StatisticsTransport.session : URLSession.shared
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.badJSON }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateError.badStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UpdateError.badJSON
        }

        // v2.2.2：顺带刷新音源配置。云函数 /latest 会附带 source_config，
        // 其余源（GitHub/gh-proxy）无此字段，跳过即可。任一次检查拿到新配置
        // 即覆盖本地缓存；换域时只改云函数配置，已安装用户冷启动即自动切域。
        if let sourceCfg = json["source_config"] as? [String: Any] {
            SourceConfigStore.apply(sourceCfg)
        }
        // v2.2.6：付费网关配置随 /latest 下发（address/path/鉴权/响应字段），
        // App 不写死端点；网关改版只改云函数配置。缺失即跳过，付费章节行为不变。
        if let gatewayCfg = json["gateway"] as? [String: Any] {
            GatewayConfigStore.apply(gatewayCfg)
        }

        let rawTag = json["tag_name"] as? String ?? ""
        let latest = rawTag.hasPrefix("v") ? String(rawTag.dropFirst()) : rawTag
        let assets = json["assets"] as? [[String: Any]] ?? []

        let apkAsset = assets.first { (($0["name"] as? String) ?? "").hasSuffix(".apk") }
        let apk = apkAsset?["browser_download_url"] as? String

        let ipaAsset = assets.first {
            let name = ($0["name"] as? String) ?? ""
            return name.hasSuffix(".ipa") && UpdateInfo.parseIPAVersion(name) != nil
        }
        let ipa = ipaAsset?["browser_download_url"] as? String
        let ipaName = (ipaAsset?["name"] as? String) ?? ""
        let iosVersion = UpdateInfo.parseIPAVersion(ipaName)?.version

        let published = json["published_at"] as? String

        let info = UpdateInfo(
            latestVersion: latest,
            changelog: (json["body"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            htmlUrl: json["html_url"] as? String ?? fallbackURL,
            apkUrl: apk,
            ipaUrl: ipa,
            iosVersion: iosVersion,
            publishedAt: published.map { String($0.prefix(10)) }
        )
        let policy = ForcedUpdate.evaluate(json, response: http, source: apiURL,
                                           current: UpdateInfo.currentVersion)
        return (info, policy)
    }
}

// MARK: - v2.1.1：打开软件自动检测更新（静默）
extension AppUpdate {
    /// 自动检测节流窗口：6 小时（保留供 shouldRunAutoCheck 纯函数与历史守卫使用）。
    /// v2.1.9：冷启动不再受此约束——此前 6h 节流会把「新版本发布后首次冷启动」
    /// 直接跳过，正是用户反馈 2.1.7 打开没提示、手动检查才弹 2.1.8 的根因。
    static let autoCheckInterval: TimeInterval = 6 * 60 * 60

    /// v2.1.9：前台恢复检测的短节流窗口（30 分钟），避免频繁切后台反复请求。
    static let foregroundCheckInterval: TimeInterval = 30 * 60

    /// 「有更新」标记 key——与 MineScreen 的 @AppStorage 同源。
    static let availableVersionKey = "updateAvailableVersion"
    /// 上次自动检测时间戳 key。
    static let lastAutoCheckKey = "lastAutoUpdateCheckAt"

    /// 纯函数：是否应执行本次自动检测（lastCheckAt <= 0 表示从未检测过）。
    static func shouldRunAutoCheck(
        now: TimeInterval,
        lastCheckAt: TimeInterval,
        interval: TimeInterval
    ) -> Bool {
        guard lastCheckAt > 0 else { return true }
        return now - lastCheckAt >= interval
    }

    /// 启动自动检测（v2.1.9：冷启动无条件检测，v2.1.5 起返回更新结果供主动弹窗）。
    /// - 有新版本：写「有更新」标记 + 返回 UpdateInfo 触发主动提示；
    /// - 无新版本：清除标记（升级完成后自动消失），返回 nil；
    /// - 网络失败：不动标记、不写节流时间戳（下次冷启动可立即重试），静默降级。
    ///
    /// v2.1.4 坑：先写时间戳再请求，一次网络失败会静默 6 小时——正是用户
    /// 反馈「自动检测未实装」的主因。改为成功后才写时间戳。
    /// v2.1.9 坑：6h 节流让「新版本发布后首次冷启动」被跳过——用户反馈
    /// 2.1.7 打开没提示、手动检查才弹 2.1.8。冷启动改为无条件请求云函数
    /// （自有服务、0.3s、无 GitHub 限流），节流仅用于前台恢复场景。
    @MainActor
    @discardableResult
    static func autoCheckOnLaunch(defaults: UserDefaults = .standard) async -> UpdateInfo? {
        return await performAutoCheck(defaults: defaults, enforceThrottle: false)
    }

    /// v2.1.9：从后台恢复前台时触发的检测（30 分钟短节流）。
    /// 冷启动走 autoCheckOnLaunch（无条件）；前台恢复走这里，避免频繁切后台反复请求。
    @MainActor
    @discardableResult
    static func autoCheckOnForeground(defaults: UserDefaults = .standard) async -> UpdateInfo? {
        return await performAutoCheck(defaults: defaults, enforceThrottle: true)
    }

    /// 自动检测统一实现。
    /// - enforceThrottle=false（冷启动）：跳过节流，直接请求；
    /// - enforceThrottle=true（前台恢复）：30 分钟窗口内跳过。
    @MainActor
    private static func performAutoCheck(
        defaults: UserDefaults,
        enforceThrottle: Bool
    ) async -> UpdateInfo? {
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: lastAutoCheckKey)
        if enforceThrottle {
            guard shouldRunAutoCheck(
                now: now, lastCheckAt: last, interval: foregroundCheckInterval
            ) else {
                // 普通更新继续节流。回前台时仍检查强制规则及其撤销状态。
                await UpdateGate.shared.refresh()
                return nil
            }
        }
        guard let info = try? await check() else { return nil }
        // 仅在请求成功后写时间戳：失败不惩罚下一次冷启动。
        defaults.set(now, forKey: lastAutoCheckKey)
        if info.hasNewer {
            defaults.set(info.displayVersion, forKey: availableVersionKey)
            return info
        }
        defaults.removeObject(forKey: availableVersionKey)
        return nil
    }
}
