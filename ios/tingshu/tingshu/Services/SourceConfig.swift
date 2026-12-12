import Foundation

/// 听友FM 音源配置（v2.2.2 生成物，请勿手改——改 source_config.json 后运行
/// `python tools/gen_source_config.py` 重新生成）。
///
/// 双保险：运行时由云函数 /latest 下发同构配置覆盖；本文件是内置兜底基线，
/// 仅在配置拉取失败/离线首启时生效。换域只改云函数配置 + 重新生成本基线。
enum SourceConfigBaseline {
    static let version = 1
    /// API 主域（必须以 / 结尾）
    static let apiBase = "https://tingyoufm.com/listening-api/"
    /// 端点候选：主域优先，其后为回退域；请求失败按顺序切换。
    static let apiBases: [String] = [
        "https://tingyoufm.com/listening-api/",
        "https://tingyou.fm/listening-api/",
    ]
    /// 听友FM 必需请求头（新域 play 接口缺 timezone 头会 404）
    static let headers: [String: String] = [
        "x-listening-timezone": "Asia/Shanghai",
    ]
    /// 出站白名单基线后缀（fail-closed：内置基线 ∪ 运行时配置）
    static let allowedHosts: [String] = [
        "tingyoufm.com",
        "tingyou.fm",
        "tingyou8.vip",
        "fdhtbz.cn",
    ]
}

/// 运行时音源配置（与云函数 /latest 的 source_config 字段同构）。
struct RemoteSourceConfig: Codable, Equatable {
    var apiBase: String
    var fallback: [String]
    var headers: [String: String]
    var allowedHosts: [String]

    /// 合并去重后的端点候选：主域永远第一，fallback 剔除主域与空串。
    var bases: [String] {
        var out = [apiBase]
        for b in fallback where !b.isEmpty && b != apiBase && !out.contains(b) {
            out.append(b)
        }
        return out
    }

    /// 内置基线（拉取失败时兜底）
    static let baseline = RemoteSourceConfig(
        apiBase: SourceConfigBaseline.apiBase,
        fallback: Array(SourceConfigBaseline.apiBases.dropFirst()),
        headers: SourceConfigBaseline.headers,
        allowedHosts: SourceConfigBaseline.allowedHosts
    )

    /// 从云函数下发的 JSON 解析；字段缺失/类型不符时用基线值补齐（宽松解析，
    /// 单点字段坏不丢弃整份配置）。
    static func from(_ json: [String: Any]) -> RemoteSourceConfig? {
        guard let base = json["apiBase"] as? String, base.hasPrefix("https://"), base.hasSuffix("/") else {
            return nil
        }
        let fb = (json["fallback"] as? [String]) ?? []
        var headers = SourceConfigBaseline.headers
        if let h = json["headers"] as? [String: String] {
            for (k, v) in h { headers[k] = v }
        }
        let allowed = (json["allowedHosts"] as? [String]) ?? SourceConfigBaseline.allowedHosts
        // 运行时白名单必须包含内置基线（防下发配置遗漏导致 fail-closed 拦截基线域）
        var merged = Set(SourceConfigBaseline.allowedHosts)
        merged.formUnion(allowed)
        return RemoteSourceConfig(apiBase: base, fallback: fb, headers: headers, allowedHosts: Array(merged))
    }
}

/// 运行时配置缓存：UserDefaults 持久化，冷启动拉到新配置即覆盖，失败用上次缓存或基线。
enum SourceConfigStore {
    static let cacheKey = "tingyouSourceConfigV1"

    static var current: RemoteSourceConfig {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cfg = RemoteSourceConfig.from(obj) else {
            return .baseline
        }
        return cfg
    }

    /// 拉取成功后写入缓存（同版本重复写无害）
    static func apply(_ json: [String: Any]) {
        guard let cfg = RemoteSourceConfig.from(json) else { return }
        if let data = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }
}
