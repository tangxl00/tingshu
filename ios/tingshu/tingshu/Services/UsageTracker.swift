import Foundation

/// 带统计标识的请求不跟随跳转，不把专用请求头转发给其他站点。
private final class StatisticsRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum StatisticsTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: StatisticsRedirectPolicy(), delegateQueue: nil)
    }()
}

/// 按参与偏好在本机累加计数，5 分钟或退后台时批量上报。关闭或重置时丢弃未提交的增量。
final class UsageTracker {
    static let shared = UsageTracker(identity: .shared)

    private let endpoint = "https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/v2/usage"
    private let lock = NSLock()
    private let identity: DeviceIdStore
    private let session: URLSession
    private var sourcePlays: [String: Int] = [:]
    private var playFailures: [String: Int] = [:]
    private var networkFailures: Int = 0
    private var networkFailureSources: [String: Int] = [:]
    private var networkFailureReasons: [String: Int] = [:]
    private var uploads: [UUID: URLSessionDataTask] = [:]
    private var timer: Timer?

    init(identity: DeviceIdStore, session: URLSession = StatisticsTransport.session) {
        self.identity = identity
        self.session = session
    }

    var isEnabled: Bool { identity.isEnabled }

    func setEnabled(_ enabled: Bool) throws {
        defer { start() }
        try lock.withLock {
            if !enabled { discardLocked() }
            try identity.setEnabled(enabled)
        }
    }

    func resetIdentifier() throws {
        try lock.withLock {
            discardLocked()
            try identity.resetIdentifier()
        }
    }

    func recordSourcePlay(_ source: String) {
        lock.withLock {
            guard isEnabled, !source.isEmpty else { return }
            sourcePlays[Self.sources.contains(source) ? source : "other", default: 0] += 1
        }
    }

    func recordPlayFailure(_ code: String) {
        lock.withLock {
            guard isEnabled else { return }
            playFailures[["PAID", "NETWORK", "PLAYBACK"].contains(code) ? code : "other", default: 0] += 1
        }
    }

    func recordNetworkFailure(source: String = "unknown", reason: String = "other") {
        lock.withLock {
            guard isEnabled else { return }
            networkFailures += 1
            networkFailureSources[["github", "proxy", "cloud", "unknown"].contains(source) ? source : "other", default: 0] += 1
            networkFailureReasons[Self.reasons.contains(reason) ? reason : "other", default: 0] += 1
        }
    }

    // 只接收应用预定义的分类，其他输入统一归类，不上传自定义文本。
    private static let sources: Set<String> = [
        "tingyou", "bili", "import", "ytysxs", "qingting", "ximalaya",
        "wuyu_qingting", "tingyou_web", "children", "tingyou_ximalaya", "tingyou_qingting"
    ]
    private static let reasons: Set<String> = [
        "timeout", "network", "http_403", "http_4xx", "http_5xx", "parse"
    ]

    /// 只在主队列管理计时器。测试宿主跳过。
    func start() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.isEnabled else {
                self.timer?.invalidate()
                self.timer = nil
                return
            }
            guard self.timer == nil else { return }
            self.timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                self?.flush()
            }
        }
    }

    func flushOnBackground() { flush() }

    private func clearCountsLocked() {
        sourcePlays.removeAll()
        playFailures.removeAll()
        networkFailures = 0
        networkFailureSources.removeAll()
        networkFailureReasons.removeAll()
    }

    private func discardLocked() {
        clearCountsLocked()
        for task in uploads.values { task.cancel() }
        uploads.removeAll()
    }

    private func flush() {
        lock.withLock {
            guard !sourcePlays.isEmpty || !playFailures.isEmpty || networkFailures > 0 else { return }
            defer { clearCountsLocked() }
            guard let id = identity.current, let url = URL(string: endpoint) else { return }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(id, forHTTPHeaderField: "X-Private-Device-Id")
            req.setValue("TingYou/\(UpdateInfo.currentVersion)", forHTTPHeaderField: "User-Agent")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "sourcePlays": sourcePlays, "playFailures": playFailures, "networkFailures": networkFailures,
                "networkFailureSources": networkFailureSources, "networkFailureReasons": networkFailureReasons,
            ])
            let batch = UUID()
            let task = session.dataTask(with: req) { [weak self] _, _, _ in
                guard let self else { return }
                self.lock.withLock { self.uploads[batch] = nil }
            }
            uploads[batch] = task
            task.resume()
        }
    }
}
