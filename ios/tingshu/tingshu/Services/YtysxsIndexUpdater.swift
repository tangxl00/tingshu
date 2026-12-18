import Foundation

/// 悦听索引远程更新（v2.4.1）。
///
/// - 每日一次 GET 云函数 `/ytysxs-index`，拿到 `{version, content, count}`。
/// - 成功且内容合法（行数 ≥ 50、格式 4 段）写覆盖索引 `YtysxsCache/index_override.txt`；
///   YtysxsAdapter 下次冷启动优先读覆盖索引，新书无需等 App 发版。
/// - 失败静默：无网络 / 502 / 数据异常一律保留随包索引，不影响任何用户可见行为。
/// - 冷启动窗口内经 LaunchPreloader 调用；测试宿主跳过真网络（与 LaunchPreloader 同口径）。
enum YtysxsIndexUpdater {

    static let endpoint = "https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/ytysxs-index"
    private static let lastCheckKey = "ytysxsIndexLastCheckAt"
    private static let lastVersionKey = "ytysxsIndexLastVersion"
    private static let checkInterval: TimeInterval = 24 * 3600

    /// 每日一次检查。冷启动调用；节流未到 / 测试宿主直接返回。
    static func refreshIfNeeded(diskCache: YtysxsDiskCache? = nil) async {
        let defaults = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let last = defaults.double(forKey: lastCheckKey)
        guard now - last >= checkInterval else { return }
        // 先写时间戳：无论成功失败，24h 内只尝试一次，避免站点/云函数异常时反复请求。
        defaults.set(now, forKey: lastCheckKey)

        guard let url = URL(string: endpoint) else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("TingYou-YtysxsIndex", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let content = json["content"] as? String,
              let version = json["version"] as? String else { return }

        // 版本未变跳过写盘（sha 前 12 位）。
        if defaults.string(forKey: lastVersionKey) == version { return }
        // 内容合法性：至少 50 行且每行 4 段。
        let rows = content.split(separator: "\n").filter { $0.contains("|") }
        guard rows.count >= 50, rows.allSatisfy({ $0.split(separator: "|", omittingEmptySubsequences: false).count >= 4 }) else { return }

        let cache = diskCache ?? YtysxsDiskCache()
        cache.saveIndexOverride(content)
        defaults.set(version, forKey: lastVersionKey)
    }
}
