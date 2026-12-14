import Foundation
import CryptoKit
import CommonCrypto

/// v2.2.6 · 唔语付费网关客户端（本地签名 + 302 直链解析）。
///
/// 链路（12/12 真实样本验证，见唔语逆向解析报告）：
///   KEY   = "f40787883820a11zd152c83d63265c40"  (32 字节 ASCII → AES-256)
///   IV    = md5(utf8(entityId)).hexString.prefix(16)  (16 字节 ASCII)
///   param = 蜻蜓: type=qt&trackId=<channelId>&section=<programId>
///           喜马: type=xm&trackId=<trackId>&title=<urlencoded>&entityId=<albumId>
///   t     = 毫秒时间戳
///   blob  = percentEncode(base64(AES-256-CBC(param + "&now=" + t, KEY, IV, PKCS7)))
///   s     = md5(entityId + param + t)
///   URL   = http://47.76.165.64:8891/bp/url2/<entityId>/<blob>?s=<s>&t=<t>
///
/// 播放：signPlayUrl → resolveToCdn（只跟随 302，Bearer 只发第一跳，剥离后不泄露给 CDN）。
/// token 由深链 tingshu://settoken?jwt= 或「我的 → 建议反馈」粘贴写入，不随云函数下发。
/// 网关地址/签名算法是协议固定的，不依赖云端配置；无 token 时付费章沿用原「到 App 内收听」提示。

// MARK: - 网关配置模型（保留以兼容云端下发的可选覆盖 + 白名单合并）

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

/// 网关配置缓存：仅供白名单合并/兼容云端下发；真实签名链路用内置协议常量。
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
              let data = try? JSONEncoder().encode(cfg) else {
            UserDefaults.standard.removeObject(forKey: cacheKey)
            return
        }
        UserDefaults.standard.set(data, forKey: cacheKey)
    }
}

extension GatewayConfig: Codable {
    enum CodingKeys: String, CodingKey {
        case baseURL = "baseUrl", path, method, authScheme, responseURLField
        case enabled, extraQuery = "query", allowHosts
    }
}

/// 网关 token 存储：UserDefaults + 深链 /「建议反馈」文本框写入。
/// v2.2.6：用户不单独提供授权码输入框——在「建议反馈」里粘贴 JWT 提交即保存。
/// v2.2.8：授权码验签结果。
enum TokenVerifyResult {
    case valid        // 网关确认有效（302/200）
    case invalid      // 401 TOKEN_INVALID——字符有误/过期
    case authNotSent  // 401 LOGIN_REQUIRED——授权码未送达服务器（头部被剥离/网络代理）
    case unknown      // 网络不可达，无法判定（不阻断保存，由结构校验兜底）
}

/// v2.3.6：服务端时间校准（与 Android ServerClock 对称）。
/// 根因：部分设备系统时钟偏差达数十分钟，签名时间戳 t 落在网关 ±5 分钟窗口外，
/// 被判 403 PLAY_SIGNATURE_INVALID（expired_or_future），表现为「播放签名已失效」。
/// 方案：网关每个响应都带 nginx 的 Date 头（可信服务器时间）。首次/过期时请求
/// 网关根路径读 Date，算 offset = 服务器ms − 本地ms 存入 UserDefaults；
/// sign() 用 now+offset。校准失败静默降级为本地时间，不阻断播放。
enum ServerClock {
    static let offsetKey = "tingyouClockOffsetV1"
    static let atKey = "tingyouClockOffsetAtV1"
    static let host = "http://47.76.165.64:8891"
    /// 校准有效期 5 分钟；超时后下次 resolve/verify 重新校准。
    static let maxAgeMs: Int64 = 5 * 60 * 1000

    static var offsetMs: Int64 {
        Int64(UserDefaults.standard.integer(forKey: offsetKey))
    }

    /// 签名用的"当前服务器时间"（毫秒）。未校准时 offset=0 → 等价本地时间。
    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000) + offsetMs
    }

    private static func dateFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }

    /// 请求网关读 Date 头校准。返回是否成功；失败不改 offset。
    static func calibrate(session: URLSession) async -> Bool {
        guard let url = URL(string: host + "/") else { return false }
        var req = URLRequest(url: url)
        req.setValue("Dart/3.12 (dart:io)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch { return false }
        guard let http = resp as? HTTPURLResponse,
              let dateStr = http.value(forHTTPHeaderField: "Date"),
              let serverDate = dateFormatter().date(from: dateStr) else { return false }
        let serverMs = Int64(serverDate.timeIntervalSince1970 * 1000)
        let localMs = Int64(Date().timeIntervalSince1970 * 1000)
        let next = serverMs - localMs
        UserDefaults.standard.set(next, forKey: offsetKey)
        UserDefaults.standard.set(localMs, forKey: atKey)
        _ = data
        return true
    }

    /// 入口调用：offset 为 0 或已过期则校准一次。
    static func calibrateIfNeeded(session: URLSession) async {
        let at = Int64(UserDefaults.standard.integer(forKey: atKey))
        let localMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fresh = at > 0 && (localMs - at) <= maxAgeMs
        if offsetMs != 0 && fresh { return }
        _ = await calibrate(session: session)
    }
}

enum GatewayTokenStore {
    static let key = "tingyouGatewayJwtV1"

    /// v2.2.8：JWT 结构校验。三段齐全、header/签名 base64 可解码、
    /// 签名段为 32 字节（HS256）、payload 含非空 uid 且 exp 未过期。
    /// 能拦截粘贴时少/多字符导致的截断；字符替换仍靠网关验签兜底。
    static func isWellFormed(_ jwt: String) -> Bool {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return false }
        func decode(_ s: Substring) -> Data? {
            var t = s.replacingOccurrences(of: "-", with: "+")
            t = t.replacingOccurrences(of: "_", with: "/")
            let pad = (4 - t.count % 4) % 4
            return Data(base64Encoded: t + String(repeating: "=", count: pad))
        }
        guard let headerData = decode(parts[0]),
              let sigData = decode(parts[2]), sigData.count == 32,
              let payloadData = decode(parts[1]),
              let obj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let uid = obj["uid"] as? String, !uid.isEmpty,
              let exp = obj["exp"] as? NSNumber,
              exp.doubleValue > Date().timeIntervalSince1970 else { return false }
        // header 必须是 JWT 头
        guard let hObj = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              hObj["alg"] as? String == "HS256" else { return false }
        return true
    }

    /// v2.3.0：严格长度校验——完整授权码必须 332 字符、三段 36/251/43。
    /// v2.2.8 的 isWellFormed 只验 base64 可解 + 签名 32 字节 + exp，
    /// 331 错版（payload 少一个 e）仍会通过并被误标「结构有效」。严格校验
    /// 用整串长度 + 三段长度双断言，把这类截断在保存前就拦下。
    static func isExact(_ jwt: String) -> Bool {
        guard jwt.count == 332, isWellFormed(jwt) else { return false }
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        return parts[0].count == 36 && parts[1].count == 251 && parts[2].count == 43
    }

    /// v2.3.0：授权码诊断文案——实时显示字符数与三段长度，明确标出
    /// 是否达到 332/36-251-43 的完整标准，杜绝「331 却显示结构有效」的误导。
    static func diagnostic(_ jwt: String) -> String {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        let shape = parts.map { "\($0.count)" }.joined(separator: "/")
        if isExact(jwt) {
            return "完整：\(jwt.count) 字符 · 三段 \(shape) ✓"
        }
        return "不完整：\(jwt.count) 字符 · 三段 \(shape)（完整应为 332 · 36/251/43）"
    }

    static var token: String? {
        let v = UserDefaults.standard.string(forKey: key) ?? ""
        return v.isEmpty ? nil : v
    }

    /// 从任意文本中提取第一段 JWT（eyJ 开头的三段式，可带 Bearer 前缀）。
    /// 反馈框里可能只有授权码，也可能附带说明文字，取第一段合法 JWT 即视为配置。
    static func extractJWT(from text: String) -> String? {
        guard let re = try? NSRegularExpression(
            pattern: #"(?:Bearer\s+)?(eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)"#,
            options: []
        ) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = re.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[swiftRange])
    }

    static func save(_ jwt: String) {
        let t = jwt.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(t, forKey: key)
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
    // v2.3.2：鉴权失败按响应码细分，杜绝把 403 签名错/401 未送达一律误报「已过期」。
    case authNotSent       // 401 LOGIN_REQUIRED——授权码未送达，不是过期
    case authInvalid       // 401 TOKEN_INVALID——字符有误/过期，需重贴完整码
    case authIncomplete(String) // 本地存量错版码（如旧版 331）——结构不完整
    case signatureInvalid  // 403 PLAY_SIGNATURE_INVALID——签名/时间错，与授权码无关
    // v2.3.6：后续跳（第三方 CDN）返回 401——内容权限问题（如蜻蜓「用户未购买」errorno=2007），
    // 与授权码无关。必须独立于 authInvalid，避免误清用户正确的码并连累其它音源。
    case contentUnavailable(String)
    case resolveFailed

    /// v2.3.3：网关已明确判定 token 无效（或本地结构不合格），存量码应清除。
    /// authNotSent（未送达）不在此列——token 可能是对的，清了反而误伤。
    var invalidatesToken: Bool {
        switch self {
        case .authInvalid, .authExpired, .authIncomplete:
            return true
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "网关尚未配置"
        case .noToken: return "尚未设置授权码，请在「我的 → 建议反馈」粘贴授权码"
        case .authExpired: return "授权码已过期，请在「我的 → 建议反馈」重新粘贴"
        case .authNotSent: return "授权码未能送达服务器，请检查网络后重试"
        // v2.3.3：明确提示「可能复制时字符损坏」——单字符替换（如 r→z）能通过本地结构校验，
        // 只有网关验签能识别，用户需重新完整复制，而不是反复重贴同一枚坏码。
        case .authInvalid: return "授权码无效：可能复制时字符有误或损坏，请在「我的 → 建议反馈」重新完整复制粘贴"
        case .authIncomplete(let diagnostic):
            return "授权码不完整：\(diagnostic)，请在「我的 → 建议反馈」重新粘贴"
        case .signatureInvalid: return "播放签名已失效，请稍后重试"
        // v2.3.6：内容侧权限错误——明确告知授权码保留，别让用户误以为码坏了反复重贴。
        case .contentUnavailable(let detail):
            return "该章节授权码无播放权限（\(detail)），授权码已保留，可播放其它已授权章节"
        case .resolveFailed: return "网关解析失败，请稍后重试"
        }
    }
}

// MARK: - 真实签名 + 302 解析

enum WuyuSigner {
    static let host = "http://47.76.165.64:8891"
    private static let key = "f40787883820a11zd152c83d63265c40"
    static let ua = "Dart/3.12 (dart:io)"

    struct SignError: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    static func md5Hex(_ s: String) -> String {
        // CryptoKit 的 Insecure.MD5 在 iOS 13+ 可用
        let digest = Insecure.MD5.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func iv(for entityId: String) -> String {
        String(md5Hex(entityId).prefix(16))
    }

    /// 构造加密前明文参数串（不含 &now=）
    static func buildParam(entityId: String, trackId: String,
                           source: String, title: String? = nil,
                           section: String? = nil) throws -> String {
        if source == "qt" {
            guard let section else { throw SignError(detail: "蜻蜓需 programId") }
            return "type=qt&trackId=\(entityId)&section=\(section)"
        }
        if source == "xm" {
            guard let title else { throw SignError(detail: "喜马需 title") }
            let q = title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? title
            return "type=xm&trackId=\(trackId)&title=\(q)&entityId=\(entityId)"
        }
        throw SignError(detail: "未知来源 \(source)")
    }

    /// AES-256-CBC + PKCS7 → base64（CommonCrypto）
    private static func aesCbcBase64(_ plain: String, iv: String) throws -> String {
        guard let keyData = key.data(using: .utf8),
              let ivData = iv.data(using: .utf8) else {
            throw SignError(detail: "密钥编码失败")
        }
        let data = Data(plain.utf8)
        let keyBytes = [UInt8](keyData)
        let ivBytes = [UInt8](ivData)
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = data.withUnsafeBytes { dataBytes -> CCCryptorStatus in
            keyBytes.withUnsafeBufferPointer { keyBuf in
                ivBytes.withUnsafeBufferPointer { ivBuf in
                    CCCrypt(CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress, keyBuf.count,
                            ivBuf.baseAddress,
                            dataBytes.baseAddress, data.count,
                            &out, out.count, &outLen)
                }
            }
        }
        guard status == kCCSuccess else { throw SignError(detail: "AES 加密失败 \(status)") }
        return Data(out.prefix(outLen)).base64EncodedString()
    }

    /// 生成 (blobUrlEncoded, s, t)
    static func sign(_ entityId: String, _ param: String,
                     t: Int64? = nil) throws -> (blob: String, s: String, t: Int64) {
        // v2.3.6：默认时间源改为服务端校准时间，规避设备时钟偏差导致的 403。
        // 显式传 t 时仍用调用方给定值。
        let ts = t ?? ServerClock.nowMs()
        let tstr = String(ts)
        let ivStr = iv(for: entityId)
        let plain = "\(param)&now=\(tstr)"
        let b64 = try aesCbcBase64(plain, iv: ivStr)
        let blob = b64.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? b64
        let s = md5Hex(entityId + param + tstr)
        return (blob, s, ts)
    }

    /// 一步生成网关签名 URL（302 入口，不直接交给播放器）
    static func signPlayUrl(entityId: String, trackId: String,
                            source: String, section: String? = nil,
                            title: String? = nil, t: Int64? = nil) throws -> String {
        let param = try buildParam(entityId: entityId, trackId: trackId,
                                   source: source, title: title, section: section)
        let sig = try sign(entityId, param, t: t)
        return "\(host)/bp/url2/\(entityId)/\(sig.blob)?s=\(sig.s)&t=\(sig.t)"
    }
}

/// 禁用 URLSession 自动重定向，改为手动读取 Location（Bearer 只发第一跳）
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 唔语网关客户端：付费章节先签名 → 带 Bearer 请求 → 跟随 302 拿 CDN 直链。
/// 用独立 URLSession（网关走明文 HTTP 例外域，不走 pinning 会话）。
final class WuyuGateway: Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session { self.session = session }
        else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
        }
    }

    /// v2.3.6：从 CDN 401 响应体提取可读原因（如「用户未购买」），失败则回退原始截断文本。
    static func contentDetail(_ body: String) -> String {
        if let data = body.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let msg = obj["errormsg"] as? String, !msg.isEmpty {
            return msg
        }
        return String(body.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 只跟随 302 拿最终 CDN 直链，不下载音频正文；Bearer 只发第一跳。
    func resolveToCdn(_ signedUrl: String, token: String, maxHops: Int = 6) async throws -> String {
        var current = signedUrl
        var firstHop = true
        for _ in 0..<maxHops {
            guard let url = URL(string: current) else { throw GatewayError.resolveFailed }
            var req = URLRequest(url: url)
            req.setValue(WuyuSigner.ua, forHTTPHeaderField: "User-Agent")
            if firstHop && !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
            }
            let data: Data
            let resp: URLResponse
            do {
                (data, resp) = try await session.data(for: req)
            } catch {
                throw GatewayError.resolveFailed
            }
            guard let http = resp as? HTTPURLResponse else { throw GatewayError.resolveFailed }
            // v2.3.2：鉴权失败按响应码/响应体细分——403 是签名/时间错误，
            // 与授权码无关；401 再分 LOGIN_REQUIRED（未送达）与 TOKEN_INVALID（字符错/过期）。
            // 关键：这里原先把 401 一律误报「授权码已过期」，403 则落到 resolveFailed
            // 被 PlaybackRepository 回落成「付费内容」，两者都误导用户反复重贴正确的码。
            // v2.3.6：401 必须按「第几跳」区分，否则会把内容侧错误误判成授权码失效。
            // - 第一跳是网关本体 47.76.165.64（我们带 Bearer）：401 才是授权码问题。
            // - 后续跳是第三方 CDN audio.qtfm.cn（Bearer 已剥离）：401 是内容权限
            //   （实测蜻蜓收费章 errorno=2007「用户未购买」），与授权码无关。
            //   若判成 authInvalid 会触发 invalidateToken 清掉用户正确的码，
            //   导致喜马等其它音源跟着报「尚未设置授权码」——必须避免。
            if http.statusCode == 401 {
                let body = String(data: data, encoding: .utf8) ?? ""
                if firstHop {
                    if body.contains("LOGIN_REQUIRED") {
                        throw GatewayError.authNotSent
                    }
                    throw GatewayError.authInvalid
                }
                throw GatewayError.contentUnavailable(Self.contentDetail(body))
            }
            if http.statusCode == 403 { throw GatewayError.signatureInvalid }
            if let loc = http.value(forHTTPHeaderField: "Location"),
               (301...308).contains(http.statusCode),
               let resolved = URL(string: loc, relativeTo: url)?.absoluteURL {
                current = resolved.absoluteString
                firstHop = false
                continue
            }
            if (200..<300).contains(http.statusCode) { return current }
            throw GatewayError.resolveFailed
        }
        throw GatewayError.resolveFailed
    }

    /// v2.2.8：提交授权码时即时验签。用一个固定的真实付费章签名请求打网关第一跳：
    /// 401 → token 无效（.invalid）；302/200 → 有效（.valid）；网络失败 → 无法判定（.unknown）。
    /// 只发第一跳（带 Bearer），不跟随 CDN、不下载音频正文，耗时 < 1s。
    func verify(token: String) async -> TokenVerifyResult {
        guard GatewayTokenStore.isWellFormed(token) else { return .invalid }
        // v2.3.6：设备时钟偏差会让固定样本签名落在时间窗外、误判 token 无效。
        await ServerClock.calibrateIfNeeded(session: session)
        // 固定探测样本：钱文忠《玄奘西游记》cid=505730 / 付费章 29506622。
        // 仅用于鉴权探测，不涉及具体播放内容；网关先验 token 再 302。
        guard let signed = try? WuyuSigner.signPlayUrl(
            entityId: "505730", trackId: "505730",
            source: "qt", section: "29506622") else { return .unknown }
        guard let url = URL(string: signed) else { return .unknown }
        var req = URLRequest(url: url)
        req.setValue(WuyuSigner.ua, forHTTPHeaderField: "User-Agent")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            return .unknown  // 网络不可达不判定为无效，由结构校验兜底
        }
        guard let http = resp as? HTTPURLResponse else { return .unknown }
        if http.statusCode == 401 {
            // 区分两种 401：LOGIN_REQUIRED=请求未带 token（头部被剥离），TOKEN_INVALID=字符有误。
            let body = String(data: data, encoding: .utf8) ?? ""
            return body.contains("LOGIN_REQUIRED") ? .authNotSent : .invalid
        }
        if (200..<400).contains(http.statusCode) { return .valid }
        return .unknown
    }

    /// 解析付费章节播放地址。source 为 SourceRegistry 值（qingting/wuyu_qingting/ximalaya）。
    /// 无 token → noToken；签名/解析失败 → resolveFailed；401 → authExpired。
    func resolve(source: String, albumId: Int64, chapterId: Int64) async throws -> String {
        guard let token = GatewayTokenStore.token else { throw GatewayError.noToken }
        // v2.3.2：旧版本（v2.2.x）曾放过 331 错版 token 并持久化，升级后提交校验不会重跑。
        // 播放前用严格校验拦截这类存量错码，并把字符数/三段长度回显，避免误报「已过期」。
        guard GatewayTokenStore.isExact(token) else {
            // v2.3.3：结构不合格的存量码直接清除，强制重贴。
            GatewayTokenStore.clear()
            throw GatewayError.authIncomplete(GatewayTokenStore.diagnostic(token))
        }
        // v2.3.6：签名前先校准服务端时间。失败静默降级为本地时间，不阻断播放。
        await ServerClock.calibrateIfNeeded(session: session)

        let signed: String
        do {
            switch source {
            case "qingting", "wuyu_qingting":
                // 蜻蜓：entityId = trackId = channelId(albumId)，section = programId(chapterId)
                signed = try WuyuSigner.signPlayUrl(
                    entityId: "\(albumId)", trackId: "\(albumId)",
                    source: "qt", section: "\(chapterId)")
            case "ximalaya":
                // 喜马：entityId = albumId，trackId = chapterId，title 不参与校验（占位 "x"）
                signed = try WuyuSigner.signPlayUrl(
                    entityId: "\(albumId)", trackId: "\(chapterId)",
                    source: "xm", title: "x")
            default:
                throw GatewayError.resolveFailed
            }
        } catch {
            throw GatewayError.resolveFailed
        }
        do {
            return try await resolveToCdn(signed, token: token)
        } catch let err as GatewayError {
            // v2.3.3：网关确认 token 无效时清除本地坏码，使下次启动授权快照变为未解锁，
            // 音源重新隐藏，用户明确知道要重贴。authNotSent 不清——那只是没送达。
            if err.invalidatesToken {
                GatewayTokenStore.clear()
            }
            throw err
        }
    }
}
