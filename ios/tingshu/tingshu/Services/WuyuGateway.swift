import Foundation

/// v2.2.6 · 唔语付费网关客户端（配置驱动）。
///
/// 设计要点：网关地址、路径、请求方法、鉴权头、响应字段全部由云函数 /latest
/// 下发的 `gateway` 配置提供，App 不写死任何端点——第三方网关随时改版，
/// 配置改一次即可生效，无需重发 App。
///
/// token 为服务端 HS256 签发的 Bearer JWT，App 端不能本地生成；
/// 通过 `tingshu://settoken?jwt=...` 深链写入（TG /settoken 机器人回链）。
/// 无 token / 无网关配置时，付费章节沿用原「到 App 内收听」提示，行为不变。
struct GatewayConfig: Sendable, Equatable {
    let baseURL: String
    let path: String
    let method: String
    let authScheme: String
    let responseURLField: String
    let enabled: Bool
    let extraQuery: [String: String]
    /// 出站白名单：网关域名需加入 fail-closed 允许表（可含子域）。
    let allowHosts: [String]

    static func from(_ dict: [String: Any]) -> GatewayConfig? {
        guard let base = dict["baseUrl"] as? String,
              base.hasPrefix("https://"),
              let path = dict["resolvePath"] as? String, !path.isEmpty else { return nil }
        let method = ((dict["method"] as? String) ?? "GET").uppercased()
        let scheme = (dict["authScheme"] as? String) ?? "Bearer"
        let field = dict["urlKeyPath"] as? String ?? "url"
        let extra = (dict["query"] as? [String: String]) ?? [:]
        let hosts = (dict["allowHosts"] as? [String]) ?? []
        return GatewayConfig(baseURL: base, path: path, method: method,
                             authScheme: scheme, responseURLField: field,
                             enabled: dict["enabled"] as? Bool ?? true,
                             extraQuery: extra, allowHosts: hosts)
    }

    func queryItems(source: String, albumId: Int64, chapterId: Int64) -> [URLQueryItem] {
        var items = extraQuery.map { URLQueryItem(name: $0.key, value: $0.value) }
        items.append(URLQueryItem(name: "source", value: source))
        items.append(URLQueryItem(name: "albumId", value: String(albumId)))
        items.append(URLQueryItem(name: "chapterId", value: String(chapterId)))
        return items
    }

    /// 从 JSON 点分路径提取直链，如 "data.url"。仅接受 http(s) 链接。
    static func extractURL(from data: Data, field: String) throws -> String {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        var cursor: Any = obj
        for key in field.split(separator: ".") {
            guard let dict = cursor as? [String: Any], let next = dict[String(key)] else {
                throw URLError(.badServerResponse)
            }
            cursor = next
        }
        guard let url = cursor as? String, url.hasPrefix("http") else {
            throw URLError(.badServerResponse)
        }
        return url
    }
}

/// 网关配置缓存：跟随 SourceConfig 一起从 /latest 下发，落 UserDefaults。
enum GatewayConfigStore {
    static let cacheKey = "tingyouGatewayConfigV1"

    static var current: GatewayConfig? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cfg = GatewayConfig.from(obj) else { return nil }
        return cfg
    }

    static func apply(_ json: [String: Any]) {
        guard let cfg = GatewayConfig.from(json),
              let data = try? JSONEncoder().encode(cfg) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
    }
}

extension GatewayConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case baseURL = "baseUrl", path, method, authScheme, responseURLField
        case enabled, extraQuery = "query", allowHosts
    }
}

/// 网关 token 存储：UserDefaults + 深链写入。
enum GatewayTokenStore {
    static let key = "tingyouGatewayJwtV1"

    static var token: String? {
        let v = UserDefaults.standard.string(forKey: key) ?? ""
        return v.isEmpty ? nil : v
    }

    static func save(_ jwt: String) {
        UserDefaults.standard.set(jwt, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

/// 付费网关解析失败原因（区分「未配置」「网络失败」「鉴权失效」）。
enum GatewayError: LocalizedError {
    case notConfigured
    case noToken
    case authExpired
    case resolveFailed

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "网关尚未配置"
        case .noToken: return "尚未设置网关鉴权，请在「我的 → 网关鉴权」配置"
        case .authExpired: return "网关鉴权已过期，请重新抓取并配置 token"
        case .resolveFailed: return "网关解析失败，请稍后重试"
        }
    }
}

/// 唔语网关客户端。用 URLSession（不走 pinning 会话——网关域名由配置下发，
/// 其证书链可能不在内置锚点内；域名白名单仍由 PinnedDomainAllowlist 运行时合并管控）。
final class WuyuGateway: Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session { self.session = session }
        else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: cfg)
        }
    }

    /// 解析付费章节播放地址。配置/token 缺失或请求失败时抛对应 GatewayError。
    func resolve(source: String, albumId: Int64, chapterId: Int64) async throws -> String {
        guard let config = GatewayConfigStore.current, config.enabled else {
            throw GatewayError.notConfigured
        }
        guard let token = GatewayTokenStore.token else {
            throw GatewayError.noToken
        }
        guard var components = URLComponents(string: config.baseURL) else {
            throw GatewayError.resolveFailed
        }
        components.path = config.path
        components.queryItems = config.queryItems(source: source, albumId: albumId, chapterId: chapterId)
        guard let url = components.url else { throw GatewayError.resolveFailed }

        var request = URLRequest(url: url)
        request.httpMethod = config.method
        request.setValue("\(config.authScheme) \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GatewayError.resolveFailed
        }
        guard let http = response as? HTTPURLResponse else {
            throw GatewayError.resolveFailed
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw GatewayError.authExpired
        }
        guard (200..<300).contains(http.statusCode) else {
            throw GatewayError.resolveFailed
        }
        return try GatewayConfig.extractURL(from: data, field: config.responseURLField)
    }
}
