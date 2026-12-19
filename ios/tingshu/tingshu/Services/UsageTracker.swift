import Foundation

/// v2.4.6 · 匿名使用统计上报（无登录、无个人信息）。
/// 只累加 4 类计数：音源播放 / 播放失败 / 网络失败；版本分布由云函数从 UA 提取。
/// 本地累加，定时（5 分钟）或退后台批量上报云函数 /usage；
/// 上报失败最多丢一批（增量语义，不重复计时）。
/// 不上报：搜索词、时长、章节内容、任何可识别信息。
final class UsageTracker {
    static let shared = UsageTracker()

    private let endpoint = "https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/usage"
    private let lock = NSLock()
    private var sourcePlays: [String: Int] = [:]
    private var playFailures: [String: Int] = [:]
    private var networkFailures: Int = 0
    private var networkFailureSources: [String: Int] = [:]
    private var networkFailureReasons: [String: Int] = [:]
    private var lastFlush: Date = .distantPast
    private var task: URLSessionDataTask?
    private var timer: Timer?

    private init() {}

    /// 起播时记录音源（album.source，如 QINGTING / TINGYOU / BILIBILI）。
    func recordSourcePlay(_ source: String) {
        guard !source.isEmpty else { return }
        lock.lock()
        sourcePlays[source, default: 0] += 1
        lock.unlock()
    }

    /// 播放失败（短码归类，不存原文）。
    func recordPlayFailure(_ code: String) {
        let key = String(code.prefix(24))
        lock.lock()
        playFailures[key, default: 0] += 1
        lock.unlock()
    }

    /// 网络失败（检查更新/音源请求）。
    /// v2.5.1：同时按更新源 + 原因短码归类；短码白名单，不存错误原文/URL。
    func recordNetworkFailure(source: String = "unknown", reason: String = "other") {
        let src = Self.shortCode(source)
        let why = Self.shortCode(reason)
        lock.lock()
        networkFailures += 1
        networkFailureSources[src, default: 0] += 1
        networkFailureReasons[why, default: 0] += 1
        lock.unlock()
    }

    /// 只保留 24 位以内的 ASCII 短码，避免原文/URL 进入统计。
    private static func shortCode(_ raw: String) -> String {
        let s = raw.prefix(24)
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            ? String(s) : "other"
    }

    /// App 启动：起 5 分钟定时上报。测试宿主跳过。
    func start() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard timer == nil else { return }
        DispatchQueue.main.async {
            self.timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                self?.flush()
            }
        }
    }

    /// 退后台：立即上报。
    func flushOnBackground() {
        flush()
    }

    private func flush() {
        lock.lock()
        let plays = sourcePlays
        let fails = playFailures
        let net = networkFailures
        let netSources = networkFailureSources
        let netReasons = networkFailureReasons
        guard !plays.isEmpty || !fails.isEmpty || net > 0 else { lock.unlock(); return }
        sourcePlays.removeAll()
        playFailures.removeAll()
        networkFailures = 0
        networkFailureSources.removeAll()
        networkFailureReasons.removeAll()
        lastFlush = Date()
        lock.unlock()

        guard let url = URL(string: endpoint) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(DeviceIdStore.current, forHTTPHeaderField: "X-Device-Id")
        req.setValue("TingYou/\(UpdateInfo.currentVersion)", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "sourcePlays": plays, "playFailures": fails, "networkFailures": net,
            "networkFailureSources": netSources, "networkFailureReasons": netReasons,
        ])
        task = URLSession.shared.dataTask(with: req)
        task?.resume()
    }
}
