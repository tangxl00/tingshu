import Foundation
import Network
import Observation

/// 一次可信的 /latest 响应。版本、宽限期和下载地址都来自同一正式发布。
struct ForcedUpdate: Equatable {
    let version: String
    let minimum: String
    let directURL: URL
    let remaining: TimeInterval

    var required: ForcedUpdate? { remaining <= 0 ? self : nil }

    var primaryURL: URL {
        guard let mirror = DownloadMirrors.primary(for: directURL.absoluteString),
              let url = URL(string: mirror) else { return directURL }
        return url
    }

    private static func isNumber(_ part: Substring) -> Bool {
        guard let n = Int(part), n >= 0 else { return false }
        return String(n) == part
    }

    private static func isVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { $0.count <= 5 && isNumber($0) }
    }

    private static func utc(_ raw: Any?) -> Date? {
        guard let text = raw as? String, text.hasSuffix("Z") else { return nil }
        let formatter = ISO8601DateFormatter()
        if text.contains(".") { formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
        guard let value = formatter.date(from: text), formatter.string(from: value) == text else { return nil }
        return value
    }

    /// 旧版自有服务仅代理 GitHub releases/latest，未下发策略或 JSON 时钟。
    /// 用响应 Date 判断整整 72 小时，不能从设备时区或本地时钟推算。
    private static func httpDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        formatter.isLenient = false
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        return date
    }

    private static func hasFreshMetadata(_ response: HTTPURLResponse) -> Bool {
        switch response.value(forHTTPHeaderField: "X-Cache")?.uppercased() {
        case "MISS": return true
        case "HIT":
            guard let text = response.value(forHTTPHeaderField: "X-Cache-Age"),
                  let age = Int(text), String(age) == text else { return false }
            return (0...600).contains(age)
        default: return false
        }
    }

    static func evaluate(_ json: [String: Any], response: HTTPURLResponse,
                         source: String, current: String) -> ForcedUpdate? {
        guard source == AppUpdate.apiURLs[0], response.url?.absoluteString == source,
              response.statusCode == 200, hasFreshMetadata(response),
              let tag = json["tag_name"] as? String, tag.hasPrefix("v"),
              json["html_url"] as? String == "https://github.com/tangxl00/tingshu/releases/tag/\(tag)",
              let published = utc(json["published_at"]),
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        let version = String(tag.dropFirst())
        guard isVersion(current), isVersion(version),
              UpdateInfo.compare(current, version) < 0 else { return nil }

        let deadline = published.addingTimeInterval(72 * 3600)
        // 显式空策略、部分字段或 null 都不能回退旧规则，以便后台随时撤销。
        let legacy = ["update_policy", "server_time", "draft", "prerelease"]
            .allSatisfy { json[$0] == nil }
        let minimum: String
        let remaining: TimeInterval
        if legacy {
            guard let server = httpDate(response.value(forHTTPHeaderField: "Date")),
                  server >= published else { return nil }
            minimum = version
            remaining = deadline.timeIntervalSince(server)
        } else {
            guard json["draft"] as? Bool == false, json["prerelease"] as? Bool == false,
                  let policy = json["update_policy"] as? [String: Any],
                  let ios = policy["ios"] as? [String: Any],
                  let floor = ios["minimum_version"] as? String, isVersion(floor),
                  UpdateInfo.compare(current, floor) < 0, UpdateInfo.compare(version, floor) >= 0,
                  let enforced = utc(ios["enforce_at"]), enforced >= deadline,
                  let server = utc(json["server_time"]), server >= published else { return nil }
            minimum = floor
            remaining = enforced.timeIntervalSince(server)
        }
        for asset in assets {
            guard (legacy && asset["state"] == nil) || asset["state"] as? String == "uploaded",
                  let name = asset["name"] as? String,
                  let parsed = UpdateInfo.parseIPAVersion(name), parsed.version == version,
                  (asset["size"] as? Int ?? 0) > 0 else { continue }
            let buildSuffix: String
            if let build = parsed.build {
                guard isNumber(build[...]), build != "0" else { continue }
                buildSuffix = "-" + build
            } else {
                buildSuffix = ""
            }
            guard name == "TingYou-unsigned-\(version)\(buildSuffix).ipa",
                  let raw = asset["browser_download_url"] as? String,
                  raw == "https://github.com/tangxl00/tingshu/releases/download/\(tag)/\(name)",
                  let url = URL(string: raw) else { continue }
            return ForcedUpdate(version: version, minimum: minimum, directURL: url, remaining: remaining)
        }
        return nil
    }
}

/// 只有自有服务能决定是否必须升级。断网、服务不可用或规则撤销时立即恢复使用。
@MainActor
@Observable
final class UpdateGate {
    typealias Result = (info: UpdateInfo, policy: ForcedUpdate?)
    static let shared = UpdateGate { sendStatistics in
        try await AppUpdate.fetch(from: AppUpdate.apiURLs[0], sendStatistics: sendStatistics)
    }

    private(set) var required: ForcedUpdate? {
        didSet { if required != oldValue { onChange?(required != nil) } }
    }
    @ObservationIgnored private var onChange: ((Bool) -> Void)?
    private(set) var checking = false
    private let loader: @MainActor (Bool) async throws -> Result
    @ObservationIgnored private var pending: Task<Result, Error>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var checkFailed = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var online: Bool?

    init(loader: @escaping @MainActor (Bool) async throws -> Result) {
        self.loader = loader
    }

    func observeNetwork(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        onChange(required != nil)
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(available) }
        }
        monitor.start(queue: .main)
    }

    func networkChanged(_ available: Bool) {
        let previous = online
        online = available
        if !available {
            deadline?.cancel()
            deadline = nil
            pending?.cancel()
            pending = nil
            required = nil
            checking = false
        } else if previous == false || (previous == nil && checkFailed) {
            Task { await refresh() }
        }
    }

    func refresh() async {
        _ = try? await load()
    }

    /// 启动、回前台及手动操作复用在途请求。取消后的旧响应不得重新锁定界面。
    func load(sendStatistics: Bool = false) async throws -> UpdateInfo {
        if let pending {
            let response = try await pending.value
            guard !pending.isCancelled else { throw CancellationError() }
            return response.info
        }
        guard online != false else { throw URLError(.notConnectedToInternet) }
        deadline?.cancel()
        deadline = nil
        checking = true
        let task = Task { try await loader(sendStatistics) }
        pending = task
        defer {
            if !task.isCancelled {
                checking = false
                pending = nil
            }
        }
        do {
            let response = try await task.value
            guard !task.isCancelled else { throw CancellationError() }
            checkFailed = false
            required = response.policy?.required
            if let remaining = response.policy?.remaining, remaining > 0 {
                // 倒计时只能触发复查，不能直接锁定。到期时断网或服务失败仍允许使用。
                deadline = Task { [weak self] in
                    let delay = min(max(remaining, 1), 72 * 3600)
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard !Task.isCancelled else { return }
                    await self?.refresh()
                }
            }
            return response.info
        } catch {
            if !task.isCancelled {
                checkFailed = true
                required = nil
            }
            throw error
        }
    }
}
