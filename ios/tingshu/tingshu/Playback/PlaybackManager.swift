import Foundation
import Observation
import AVFoundation
import MediaPlayer
import Combine
import UniformTypeIdentifiers

/// Swift 6 并发装箱：跨 Task 隔离域持有 AVAssetResourceLoadingRequest。
/// AVFoundation 的 finishLoading / redirect 支持任意线程调用，此处仅解除编译器 Sendable 检查。
private struct LoadingRequestBox: @unchecked Sendable {
    let request: AVAssetResourceLoadingRequest
}

/// v1.4.3 · P0（取证 A）：需要代理取流的 CDN 域后缀——B站 DASH 音轨直链域名
/// （bilivideo.com / akamaized.net / hdslb.com）。实测（2026-10-24 沙箱）：
/// AVPlayer 经 redirect 自行请求该 CDN 时**不带 Referer，一律 HTTP 403**
/// （带 Referer+UA 则 200, Content-Type video/mp4）——必须由 ResourceLoader
/// 代理取流注入 Referer/UA，再喂给 AVFoundation。API 域（bilibili.com 等）不在此列。
/// 其余音源（tingyou / msrc / ting59）直链此前 redirect 工作正常，维持原路径不代理。
enum ProxiedCdnHosts {
    static let suffixes: [String] = ["bilivideo.com", "akamaized.net", "hdslb.com"]

    static func needsProxy(_ host: String) -> Bool {
        suffixes.contains { host == $0 || host.hasSuffix(".\($0)") }
    }
}

/// build 33 · P0-2：代理流会话 delegate——URLSession dataTask 的 didReceive 回调
/// 按网络读取块（一次一大段 Data）respond 给 AVAssetResourceLoadingDataReceiver，
/// 取代 build 32 的 `for try await byte in bytes` 逐字节迭代（每字节一次异步
/// 挂起，真机上表现为长时间缓冲不播——用户 build 32 反馈"仍无法播放"的头号嫌疑）。
/// 口径保持不变的部分：
/// - 证书固定：质询转发给内部 PinningURLSessionDelegate，fail-closed 同
///   build 32 的 proxySession 挂载（取证 C：bilivideo.com 在后缀白名单内）；
/// - 媒体元信息回填：Content-Type→UTI、206 Content-Range 总长、可分段标志；
/// - 2xx 守卫与文案、取消语义（loadingRequest.isCancelled / 外层 Task 取消
///   均静默止流，不误报错误）。
/// 多 loadingRequest 在同一 session 上并发（AVFoundation 信息请求+多段数据请求），
/// 以 taskIdentifier 索引各自持有。
private final class ProxyStreamSessionDelegate: NSObject, URLSessionDataDelegate {
    private let pinning = PinningURLSessionDelegate()
    private let lock = NSLock()
    private var loadingRequests: [Int: AVAssetResourceLoadingRequest] = [:]
    /// build 46：taskIdentifier → 原始 Range 头（重定向重建用，见 attach 注释）
    private var taskRanges: [Int: String] = [:]
    /// build 47 · 防御层：taskIdentifier → 流内「下一字节」偏移——didReceive
    /// response 时按 Content-Range / 200 初始化（实际服务起始），每块数据
    /// 处理后推进。respond 前据此对齐 dataRequest 期望偏移（丢错位前缀）。
    private var taskOffsets: [Int: Int64] = [:]
    /// build 47 · 防御层：已记过「偏移对齐」诊断的任务（每任务只记一次，
    /// 防止多块数据刷屏）。
    private var taskSkipLogged: Set<Int> = []
    /// build 47 · Content-Type 嗅探兜底：响应期未改写成功（B站域
    /// octet-stream 但 URL 路径无扩展名线索）的任务，等首个覆盖流内
    /// 偏移 4..<8 的数据块按 ftyp 盒嗅探（didReceive data）。
    private var taskSniffPending: Set<Int> = []
    private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
    /// 已完成但 awaitCompletion 尚未挂起的任务（先完成后等待的边界序）
    private var finishedEarly: Set<Int> = []
    /// build 48 · 需求 4（B站取流超时二分）：本会话累计 respond 给
    /// AVFoundation 的净载荷字节数（偏移对齐丢弃的字节不计——对条目就绪
    /// 无贡献）。watchdog 到点采样，判定「零字节到达（真挂起，切镜像）」
    /// 与「数据缓慢到达（延长观察）」两种形态。条目重建时由
    /// PlaybackManager 重置。与 loadingRequests 等共用一把 lock。
    private var forwardedBytesTotal: Int64 = 0
    /// build 45 · 反馈 1a（错误透传）：取流层失败原文回传（阶段 play + 原始错误），
    /// 由 statusObserver .failed 拼进 playbackError——替代被 AVFoundation 吞成
    /// 裸「Cannot Open」的黑盒。仅记录，不影响 finishLoading 语义。
    private let failureRecorder: (@Sendable (String) -> Void)?
    /// build 46 · 反馈 1 增强：取流层元信息回传（HTTP 状态 + Content-Type +
    /// 实际服务域名）——成功路径也记录。下次失败时一眼看出喂给 AVPlayer 的
    /// 是「video/mp4 @ cn-sh-cc-xx.bilivideo.com」还是别的（真机 -12847 取证
    /// 的关键盲区：proxy 2xx 有内容但 AVPlayer 拒收，此前无法知道内容是什么）。
    private let metaRecorder: (@Sendable (String) -> Void)?
    /// build 58 · 修复 2/4（失败清缓存 + 403 过期自愈）：取流被拒（HTTP 非 2xx）
    /// 的**结构化**回传——(状态码, 实际服务域名, 所属章节占位 URI key)。
    /// 与 failureRecorder 的分工：failureRecorder 回传人话诊断原文（给用户截图看），
    /// 本 recorder 回传机器可判的判据（交给 PlaybackManager 决定「清缓存 / 自愈」）。
    /// 带 ownerKey 是为**不串章**：切章后旧条目的迟到 403 不得清掉新章的缓存。
    private let denialRecorder: (@Sendable (Int, String?, String) -> Void)?
    /// build 58：taskIdentifier → 该请求所属的章节占位 URI（attach 时记录）。
    private var taskOwners: [Int: String] = [:]

    init(failureRecorder: (@Sendable (String) -> Void)? = nil,
         metaRecorder: (@Sendable (String) -> Void)? = nil,
         denialRecorder: (@Sendable (Int, String?, String) -> Void)? = nil) {
        self.failureRecorder = failureRecorder
        self.metaRecorder = metaRecorder
        self.denialRecorder = denialRecorder
        super.init()
    }

    // MARK: 生命周期（PlaybackManager.proxyMedia 驱动）

    func attach(_ loadingRequest: AVAssetResourceLoadingRequest, to task: URLSessionTask,
                ownerKey: String) {
        lock.lock()
        defer { lock.unlock() }
        loadingRequests[task.taskIdentifier] = loadingRequest
        // build 58 · 修复 2/4：记下该请求属于哪一章的占位 URI——取流被拒时按此
        // 定位要清掉的缓存条目 / 要不要走 403 自愈（切章后旧请求的迟到拒绝不串章）。
        taskOwners[task.taskIdentifier] = ownerKey
        // build 46 · B站真机 -12847 根因修复：attach 时保存本 loadingRequest 的
        // Range 头——重定向后 URLSession 构造的新请求不保证保留自定义头；
        // Range 丢失时 CDN 返回 200 全量数据，respond 给期望偏移的 dataRequest
        // 造成数据错位，AVFoundation 报 -12847「media format is not supported」
        //（真机证据：player · -11828 Cannot Open {底层 -12847}；沙箱分离实验
        //  证实 CDN 对 Range 请求正确回 206 partial，问题在 App 侧转发链）。
        if let dr = loadingRequest.dataRequest {
            taskRanges[task.taskIdentifier] = Self.rangeHeader(for: dr)
        }
    }

    /// build 46：按 dataRequest 组装 Range 头（口径与 proxyMedia 一致）。
    static func rangeHeader(for dr: AVAssetResourceLoadingDataRequest) -> String? {
        if dr.requestsAllDataToEndOfResource {
            return "bytes=\(dr.requestedOffset)-"
        }
        let end = dr.requestedOffset + Int64(dr.requestedLength) - 1
        return "bytes=\(dr.requestedOffset)-\(max(end, dr.requestedOffset))"
    }

    private func rangeHeader(for task: URLSessionTask) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return taskRanges[task.taskIdentifier]
    }

    // MARK: build 47 · 偏移对齐防御层（与 b46 Range 重注入互为双保险）

    /// 解析 Content-Range「bytes start-end/total」的 start（200 全量响应
    /// 无此头，由调用方按 0 处理）。兼容「bytes=」等写法容错。
    static func contentRangeStart(_ header: String) -> Int64? {
        let parts = header.split(whereSeparator: { $0 == " " || $0 == "=" })
        guard parts.count >= 2 else { return nil }
        let bounds = parts[1].split(separator: "-")
        guard let start = bounds.first.flatMap({ Int64($0) }) else { return nil }
        return start
    }

    /// 当前流内「下一字节」偏移（未初始化按 0——200 全量的默认事实起点）。
    private func streamOffset(for task: URLSessionTask) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return taskOffsets[task.taskIdentifier] ?? 0
    }

    /// 记录响应实际起始偏移（didReceive response 调用；206 按 Content-Range，其余按 0）。
    private func setStreamOffset(_ offset: Int64, for task: URLSessionTask) {
        lock.lock()
        taskOffsets[task.taskIdentifier] = offset
        lock.unlock()
    }

    /// 数据块处理完成后推进「下一字节」偏移。
    private func advanceStreamOffset(for task: URLSessionTask, by delta: Int64) {
        lock.lock()
        taskOffsets[task.taskIdentifier, default: 0] += delta
        lock.unlock()
    }

    /// 「偏移对齐」诊断——每任务记一次（metaRecorder，失败时随诊断透出）。
    private func noteAlignmentSkip(task: URLSessionTask, skipped: Int, want: Int64, from: Int64) {
        lock.lock()
        let first = taskSkipLogged.insert(task.taskIdentifier).inserted
        lock.unlock()
        if first {
            metaRecorder?("play · 偏移对齐: 丢弃请求偏移前 \(skipped) 字节（dataRequest 期望自 \(want) 起，实收自 \(from) 起）——Range 丢失防御层生效")
        }
    }

    /// build 47 · 嗅探兜底记账（锁内三件套：标记 / 查询 / 清除）。
    private func markSniffPending(_ task: URLSessionTask) {
        lock.lock()
        defer { lock.unlock() }
        taskSniffPending.insert(task.taskIdentifier)
    }

    private func sniffPending(_ task: URLSessionTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return taskSniffPending.contains(task.taskIdentifier)
    }

    private func clearSniffPending(_ task: URLSessionTask) {
        lock.lock()
        defer { lock.unlock() }
        taskSniffPending.remove(task.taskIdentifier)
    }

    /// 挂起外层 Task 直到该 URLSessionTask 完成（didComplete 唤醒）
    func awaitCompletion(of task: URLSessionTask) async {
        await withCheckedContinuation { cont in
            lock.lock()
            defer { lock.unlock() }
            if finishedEarly.remove(task.taskIdentifier) != nil {
                cont.resume() // 任务已先行完成（如立即 4xx）：直接放行
            } else {
                continuations[task.taskIdentifier] = cont
            }
        }
    }

    private func request(for task: URLSessionTask) -> AVAssetResourceLoadingRequest? {
        lock.lock()
        defer { lock.unlock() }
        return loadingRequests[task.taskIdentifier]
    }

    /// build 58 · 修复 2/4：该请求所属的章节占位 URI（未登记时为空串）。
    private func ownerKey(for task: URLSessionTask) -> String {
        lock.lock()
        defer { lock.unlock() }
        return taskOwners[task.taskIdentifier] ?? ""
    }

    private func finish(task: URLSessionTask) {
        lock.lock()
        loadingRequests.removeValue(forKey: task.taskIdentifier)
        taskRanges.removeValue(forKey: task.taskIdentifier)
        // build 47 · 防御层：偏移与对齐诊断记账同步清理（防串任务）
        taskOffsets.removeValue(forKey: task.taskIdentifier)
        taskSkipLogged.remove(task.taskIdentifier)
        // build 58：所属章节 key 与其它按任务记账同道清理（防串任务）
        taskOwners.removeValue(forKey: task.taskIdentifier)
        // build 47 · 嗅探兜底：任务结束未嗅探到也不再挂起（防串任务）
        taskSniffPending.remove(task.taskIdentifier)
        let cont = continuations.removeValue(forKey: task.taskIdentifier)
        if cont == nil { finishedEarly.insert(task.taskIdentifier) }
        lock.unlock()
        cont?.resume()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let request = request(for: dataTask) else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            request.finishLoading(with: URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        }
        guard (200...299).contains(http.statusCode) else {
            // build 45 · 反馈 1a（错误透传）：HTTP 4xx/5xx 原文回传——设备侧
            // 「Cannot Open」的头号嫌疑层（直链被 CDN 拒绝），必须让用户截图
            // 能看到状态码而不是黑盒。
            failureRecorder?("play · 取流被拒 HTTP \(http.statusCode)（\(http.url?.host ?? "?")），请求域: \(dataTask.originalRequest?.url?.host ?? "?")")
            // build 58 · 修复 2/4：结构化拒绝信号——上层据此清掉该章缓存
            //（修复 2）并在 B站 403 时只自愈一次（修复 4）。必须在 finishLoading
            // **之前**发出：finishLoading 会触发 AVFoundation 的 .failed 回调，
            // 若届时缓存还在，.failed 分支拿到的仍是同一条过期直链的上下文。
            denialRecorder?(http.statusCode, http.url?.host, ownerKey(for: dataTask))
            request.finishLoading(with: URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "音频服务器拒绝访问（HTTP \(http.statusCode)），请稍后重试",
            ]))
            completionHandler(.cancel)
            return
        }
        // build 46 · 反馈 1 增强：元信息回传（成功路径也记）——HTTP 状态 +
        // Content-Type + 实际服务域名进诊断（失败时可见「喂的是什么」）。
        metaRecorder?("play · HTTP \(http.statusCode) \(http.mimeType ?? "?") @ \(http.url?.host ?? "?")")
        // build 47 · 防御层初始化：记录本响应的实际起始偏移——206 按
        // Content-Range 的 start（服务端真正开始传的位置），其余（200 全量，
        // 即 Range 头丢失的形态）按 0。didReceive data 据此对齐。
        if http.statusCode == 206,
           let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let start = Self.contentRangeStart(cr) {
            setStreamOffset(start, for: dataTask)
        } else {
            setStreamOffset(0, for: dataTask)
        }
        // build 47 · B站 CDN octet-stream 修复（真机证据：play · HTTP 206
        // application/octet-stream @ upos-sz-mirrorbd.bilivideo.com）——镜像
        // 节点把 DASH 音轨标成 octet-stream，AVPlayer 的
        // contentInformationRequest 拿到后按不支持格式拒收 → -12847。
        // B站代理域内按路径线索改写（.m4s → audio/mp4），改写前后都进
        // [诊断]（下次截图直接看到「octet-stream → audio/mp4 已改写」）；
        // 无路径线索的挂起等首块 ftyp 嗅探（didReceive data）。非 B站域、
        // 非 octet-stream 一律不改写。
        let originalMime = http.mimeType
        let effectiveMime = PlaybackManager.rewrittenBiliContentType(
            originalMime: originalMime,
            url: http.url ?? dataTask.originalRequest?.url)
        if let original = originalMime, let effective = effectiveMime, effective != original {
            metaRecorder?("play · Content-Type 改写: \(original) → \(effective)（\(http.url?.host ?? "?")）——B站 CDN octet-stream 修复")
        } else if originalMime?.lowercased() == "application/octet-stream",
                  let host = (http.url ?? dataTask.originalRequest?.url)?.host,
                  ProxiedCdnHosts.needsProxy(host) {
            markSniffPending(dataTask)
        }
        // 媒体元信息（首个信息请求）：Content-Type→UTI、总长度、可分段标志（口径同 build 32）
        if let info = request.contentInformationRequest {
            if let mime = effectiveMime {
                info.contentType = UTType(mimeType: mime)?.identifier ?? UTType.audio.identifier
            }
            if http.statusCode == 206,
               let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
               let total = contentRange.split(separator: "/").last.flatMap({ Int64($0) }),
               total > 0 {
                info.contentLength = total
            } else {
                info.contentLength = http.expectedContentLength
            }
            info.isByteRangeAccessSupported = true
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let request = request(for: dataTask) else { return }
        guard !request.isCancelled else {
            dataTask.cancel() // AVFoundation 已放弃本请求（seek/切章）：止流
            return
        }
        guard let dr = request.dataRequest else { return }
        // build 47 · Content-Type 嗅探兜底：响应期无路径线索的 B站
        // octet-stream 流，首个覆盖流内偏移 4..<8 的块按 ftyp 盒判 fMP4 →
        // audio/mp4，改写结果回填 contentInformationRequest（finishLoading 前
        // 生效）并进 [诊断]。嗅探在偏移对齐/推进之前用原始流位置判定。
        if sniffPending(dataTask) {
            if let sniffed = PlaybackManager.sniffedBiliMp4Mime(data: data, streamOffset: streamOffset(for: dataTask)) {
                clearSniffPending(dataTask)
                if let info = request.contentInformationRequest {
                    info.contentType = UTType(mimeType: sniffed)?.identifier ?? UTType.audio.identifier
                }
                metaRecorder?("play · Content-Type 改写: application/octet-stream → \(sniffed)（\(dataTask.currentRequest?.url?.host ?? dataTask.originalRequest?.url?.host ?? "?")，ftyp 嗅探）——B站 CDN octet-stream 修复")
            }
        }
        // build 47 · B站偏移对齐防御层（b46 Range 重注入之外的第二层保险，
        // 两层任一生效即可播）：respond 前按本任务请求的起始偏移与实际收到
        // 的字节位置对齐——若 Range 头在重定向后丢失（CDN 回 200 全量），
        // 数据从 0 开始而 dataRequest 期望 requestedOffset，直接 respond 会
        // 数据错位 → moov 解析失败 → AVFoundation -12847「media format is
        // not supported」。此处丢弃请求偏移之前的字节，只把对齐后的数据
        // respond 给 AVFoundation（200 全量响应也能切对偏移）。
        var payload = data
        let streamOffset = self.streamOffset(for: dataTask)
        let want = dr.requestedOffset
        if streamOffset < want {
            let skip = Int(want - streamOffset)
            if skip >= payload.count {
                // 整块都在请求偏移之前：全丢，推进偏移等后续块
                noteAlignmentSkip(task: dataTask, skipped: payload.count, want: want, from: streamOffset)
                advanceStreamOffset(for: dataTask, by: Int64(payload.count))
                return
            }
            noteAlignmentSkip(task: dataTask, skipped: skip, want: want, from: streamOffset)
            payload = payload.subdata(in: skip..<payload.count)
        }
        advanceStreamOffset(for: dataTask, by: Int64(data.count))
        addForwardedBytes(Int64(payload.count))
        dr.respond(with: payload)
    }

    // MARK: build 48 · 需求 4 —— watchdog 转发字节采样（锁保护，供
    // PlaybackManager 超时形态判定；静态可测的形态判定在
    // PlaybackManager.streamStallVerdict，单测直调）

    /// 累加本会话净转发字节（didReceive data 转发点调用）。
    private func addForwardedBytes(_ delta: Int64) {
        lock.lock()
        forwardedBytesTotal += delta
        lock.unlock()
    }

    /// 当前累计（watchdog 到点采样）。
    var totalForwardedBytes: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return forwardedBytesTotal
    }

    /// 条目重建起点归零（镜像重试 / 切章 / 重试共用）。
    func resetForwardedBytes() {
        lock.lock()
        forwardedBytesTotal = 0
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let request = request(for: task) else { return }
        defer { finish(task: task) }
        if request.isCancelled { return } // loadingRequest 侧取消：静默（build 32 同口径）
        if let urlError = error as? URLError, urlError.code == .cancelled { return } // 外层 Task 取消连带止流：静默
        if let error {
            // build 45 · 反馈 1a（错误透传）：网络层错误原文（域名 + 状态码 + 描述）
            // 回传——TLS/断连/超时等在设备侧的真实形态必须可见。
            let ns = error as NSError
            failureRecorder?("play · 网络错误 \(ns.domain) \(ns.code)：\(ns.localizedDescription)（\(task.currentRequest?.url?.host ?? task.originalRequest?.url?.host ?? "?")）")
            request.finishLoading(with: error)
        } else {
            request.finishLoading()
        }
    }

    /// build 45 · 反馈 1b（设备侧链路排查结论落地）：302 重定向后重注入
    /// Referer/UA——URLSession 默认重定向行为**不保证保留自定义请求头**，
    /// B站 CDN 直链常见 302 到镜像域（upos-sz-* / cn-sh-cc-*），跟随后的新请求
    /// 若丢了 Referer 即 403 → resolve/取流失败 → AVFoundation 吞成 Cannot Open。
    /// 初始请求带 Referer+UA 206 已实证（沙箱），此前缺的是重定向这一段——
    /// 本回调对每个重定向后的新请求按目标域名重新注入（BiliCdnHeadersTests
    /// 覆盖的是 applyBiliCdnHeaders 本身；本处是它在此前未被调用的路径）。
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        var req = request
        let targetUrl = request.url ?? response.url
        if let targetUrl = targetUrl {
            PlaybackManager.applyBiliCdnHeaders(to: &req, url: targetUrl)
        }
        // build 46 · B站真机 -12847 根因修复：重定向重建 Range——URLSession 的
        // 重定向新请求不保证保留 Range 头（b45 只补了 Referer/UA 重注入，Range
        // 仍是丢失面）。丢失时 CDN 对重定向后请求回 200 全量数据（沙箱实证 CDN
        // 正确支持 206 partial），respond 给期望 bytes=X- 的 dataRequest → 数据
        // 错位 → AVFoundation -12847「media format is not supported」（真机
        // Cannot Open 的底层错误）。直连节点（无 302）不受影响——与「部分稿件
        // 能播、部分不能」的真机现象吻合。
        if let range = rangeHeader(for: task),
           req.value(forHTTPHeaderField: "Range") != range {
            req.setValue(range, forHTTPHeaderField: "Range")
        }
        completionHandler(req)
    }

    // MARK: 证书固定（fail-closed，转发内部 PinningURLSessionDelegate）

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        pinning.urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}

@Observable
final class PlaybackManager: NSObject, @unchecked Sendable, AVAssetResourceLoaderDelegate {
    private let player = AVPlayer()
    /// 真实播放地址解析器（P0-1：占位 URI 经 AVAssetResourceLoaderDelegate 惰性解析）
    private let playbackRepository: PlaybackRepository?
    /// Bug 2：对外只读暴露当前专辑（收藏/历史接线用，原为 private）
    private(set) var currentAlbum: Album?
    var currentChapters: [Chapter] = []
    /// v2.4.2：已缓冲比例（0...1），供播放器进度条显示缓冲区间。
    var bufferedFraction: Double {
        guard let item = player.currentItem, item.duration.seconds.isFinite,
              item.duration.seconds > 0 else { return 0 }
        let total = item.duration.seconds
        let ranges = item.loadedTimeRanges.map { $0.timeRangeValue }
        let end = ranges
            .filter { $0.start.seconds.isFinite && $0.duration.seconds.isFinite }
            .map { $0.start.seconds + $0.duration.seconds }
            .max() ?? 0
        return min(1, max(0, end / total))
    }
    /// Bug 2：对外只读暴露当前章序号（章节列表当前项高亮用，避免按标题匹配）
    private(set) var currentChapterIdx: Int = 0
    private var loaderTasks: [Int: Task<Void, Never>] = [:]
    private var loaderTaskSeq = 0
    // build 19 P2-2：loaderTasks / loaderTaskSeq 被 loader 队列与 Task 闭包并发读写，
    // Dictionary 并发写是未定义行为——统一经 NSLock 保护（只动容器，不改 seq 比对语义）。
    private let loaderLock = NSLock()
    private var timeObserver: Any?
    @ObservationIgnored private var analysis: Task<Void, Never>?
    @ObservationIgnored private var profile: ChapterProfile?
    @ObservationIgnored private var cachedAudio: URL?
    @ObservationIgnored private var fadeGain: Float = 1 {
        didSet { player.volume = fadeGain * (profile?.gain ?? 1) }
    }
    func refreshAudioOptions() {
        analysis?.cancel()
        profile = nil
        player.volume = fadeGain
        let normalize = UserDefaults.standard.bool(forKey: "level_cached_audio")
        let trim = UserDefaults.standard.bool(forKey: "trim_cached_silence")
        guard let url = cachedAudio, normalize || trim else { return }
        analysis = Task.detached(priority: .utility) { [weak self] in
            guard let result = try? ChapterProfile.measure(url, normalize: normalize, trim: trim) else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.cachedAudio == url else { return }
                self.profile = result
                self.player.volume = result.gain * self.fadeGain
            }
        }
    }
    private var itemObserver: NSKeyValueObservation?
    private var statusObserver: NSKeyValueObservation?
    private var _speed: Float = 1.0
    private var sleepTimer: Timer?
    private(set) var sleepDeadline: Date?
    private var lastPause: Int64?
    var queueHistory: (@MainActor (Album) -> HistorySnapshot?)?
    var queueLoader: ((Album) async throws -> [Chapter])?
    private(set) var sleepStart: ListeningMark?
    private(set) var sleepAlbum: String?
    func temporaryRate(_ enabled: Bool) {
        if isPlaying { player.rate = enabled ? max(2, speed) : speed }
    }
    private func advanceBook() {
        guard let book = ListeningLibrary.shared.queue.first, let queueLoader else { return }
        let origin = currentAlbum?.listeningKey
        let idx = currentChapterIdx
        Task { @MainActor [weak self] in
            let chapters = try? await queueLoader(book)
            guard let self, !self.isPlaying, self.currentAlbum?.listeningKey == origin,
                  self.currentChapterIdx == idx, ListeningLibrary.shared.queue.first?.listeningKey == book.listeningKey else { return }
            guard let chapters, !chapters.isEmpty else {
                self.playbackError = "下一本书暂时无法播放，请检查音源"
                return
            }
            var position = 0
            var offset: Int64 = 0
            if let history = self.queueHistory?(book) {
                guard let index = ListeningLibrary.verifiedPosition(in: chapters, index: history.chapterIdx, title: history.chapterTitle) else {
                    self.playbackError = "下一本书的目录已变化，请手动选择章节"
                    return
                }
                position = index
                offset = ListeningLibrary.resume(history.positionMs, since: history.updatedAt)
            }
            ListeningLibrary.shared.queue.removeFirst()
            self.playQueue(album: book, chapters: chapters, startArrayPosition: position, startPosMs: offset)
        }
    }
    private var fadeTimer: Timer?
    /// v2.0.10：定时淡出——到期前 30 秒线性降音量到 0（纯函数供单测）。
    static let fadeOutSeconds: TimeInterval = 30
    static func fadeVolume(elapsed: TimeInterval, duration: TimeInterval = fadeOutSeconds) -> Float {
        guard duration > 0 else { return 0 }
        let p = min(max(elapsed / duration, 0), 1)
        return Float(1 - p)
    }
    /// build 20 必修 4：定点睡眠接线单测断言用（对外只读）。
    private(set) var sleepConfig = SleepTimerConfig()
    /// build 57 · 复检 P2-1（deinit 注释与代码自相矛盾）：**收听计时起点**是纯内部
    /// 记账属性（UI 从不读它，需要「已听时长」一律读 `ListeningTimeStore`），
    /// 故显式 `@ObservationIgnored`——与 deinit 注释「@Observable 属性在 deinit 中
    /// mutation 会触发 observation registrar，对象已在析构、无观察者可通知」自洽：
    /// 该属性不再登记 observation，deinit 里清零也就不会触碰 registrar。
    /// 结算（`listeningTimeStore.addSession`）仍在清零**之前**完成，时长口径不变。
    @ObservationIgnored private var listenStartMs: Int64 = 0
    private let listeningTimeStore = ListeningTimeStore()
    private let skipStore: SkipSettingsStore
    private var cancellables = Set<AnyCancellable>()

    /// v1.4.3 · P0（取证 D）：播放失败不再静默——AVPlayerItem .failed 时置人话文案，
    /// PlayerScreen 显示非阻断提示（含重试）；切章/重试时清空。
    private(set) var playbackError: String?
    /// build 45 · 反馈 1a（错误透传）：loader 层（resolve 解析 / play 取流）失败
    /// 原文暂存——statusObserver .failed 时与 AVPlayerItem error 组合成完整
    /// 诊断文案。切章/重试时清空（见 playbackError = nil 处）。
    /// NSLock 保护：loader 队列并发写、主线程读。
    private let failureRecordLock = NSLock()
    private var loaderFailureRecord: String?
    /// build 46 · 反馈 1 增强：loader 元信息（成功路径也记，见 recordLoaderMeta）
    private var loaderMetaRecord: String?
    /// build 58 · 修复 4：403 自愈留痕——**独立槽**，不被 `clearLoaderFailureRecord()`
    /// 清掉（自愈会经 `loadCurrentChapter` 触发该清理；若共用 loaderMetaRecord，
    /// 自愈说明会在下一次 `.failed` 诊断组装前被抹掉，用户截图就看不到
    /// 「这是过期直链自愈，不是网络故障」）。
    private var selfHealNote: String?

    /// v2.1.7 · 蜻蜓FM付费章节：PaidError 若直接交给 AVPlayer，会被改写成
    /// AVFoundationErrorDomain -11800（"unknown error"），叠加通用「B站取证」
    /// 标签后用户看到误导性播放失败。解析层识别付费后把人话提示写此槽，
    /// statusObserver .failed 优先消费，不再拼装 AVFoundation 诊断。
    private let paidErrorLock = NSLock()
    private var paidErrorNotice: String?
    private func recordPaidError(_ message: String) {
        paidErrorLock.lock()
        paidErrorNotice = message
        paidErrorLock.unlock()
    }
    private func takePaidErrorNotice() -> String? {
        paidErrorLock.lock()
        defer { paidErrorLock.unlock() }
        let notice = paidErrorNotice
        paidErrorNotice = nil
        return notice
    }

    /// build 45 · 反馈 1a（错误透传）：loader 层失败原文写入（NSLock 保护）。
    /// 供 ProxyStreamSessionDelegate 的 recorder 闭包调用（loader 队列）。
    private func recordLoaderFailure(_ message: String) {
        failureRecordLock.lock()
        loaderFailureRecord = message
        failureRecordLock.unlock()
    }

    /// build 45 · 反馈 1a（错误透传）：读取并清空 loader 层失败原文
    ///（statusObserver .failed 消费；线程安全读出后清槽防重复消费）。
    private func takeLoaderFailureRecord() -> String? {
        failureRecordLock.lock()
        defer { failureRecordLock.unlock() }
        let record = loaderFailureRecord
        loaderFailureRecord = nil
        return record
    }

    /// build 45 · 反馈 1a（错误透传）：切章/重试入口清空记录槽
    ///（与 playbackError = nil 同点位调用）。
    private func clearLoaderFailureRecord() {
        failureRecordLock.lock()
        loaderFailureRecord = nil
        loaderMetaRecord = nil
        failureRecordLock.unlock()
        // v2.1.7：付费提示槽同点位清空，防上一章的付费提示误报进新章。
        paidErrorLock.lock()
        paidErrorNotice = nil
        paidErrorLock.unlock()
    }

    /// build 46 · 反馈 1 增强：loader 层元信息槽（HTTP 状态 + Content-Type +
    /// 域名；resolve 直链域名也入此槽）——失败/超时诊断时拼出「喂的是什么」。
    private func recordLoaderMeta(_ message: String) {
        failureRecordLock.lock()
        loaderMetaRecord = message
        failureRecordLock.unlock()
    }

    private func takeLoaderMetaRecord() -> String? {
        failureRecordLock.lock()
        defer { failureRecordLock.unlock() }
        return loaderMetaRecord
    }

    /// build 58 · 修复 4：自愈留痕写入 / 读取（同一把锁，独立槽）。
    private func recordSelfHealNote(_ message: String) {
        failureRecordLock.lock()
        selfHealNote = message
        failureRecordLock.unlock()
    }

    private func takeSelfHealNote() -> String? {
        failureRecordLock.lock()
        defer { failureRecordLock.unlock() }
        return selfHealNote
    }

    /// build 45 · CI 第一轮（反馈 2a）：章节加载中间态——点章到 readyToPlay
    /// 之间的可感知反馈（PlayerScreen「加载中…」）。CI 用例 H 30 秒空窗的
    /// 一半根因：既无播放态也无错误文案的静默区间，现在至少有中间态或超时诊断。
    private(set) var isChapterLoading = false
    /// build 45 · CI 第一轮（反馈 2b）：取流看门狗——20s 内条目未 readyToPlay
    /// 且未 .failed，按失败透传处理（「取流超时」+ [诊断] loader 原文）。
    /// AVFoundation 缓冲挂起不主动报错，这是 H 空窗的另一半根因。
    /// readyToPlay / .failed / 切章 / 重试 四处取消。
    private var playbackWatchdog: DispatchWorkItem?

    /// build 48 · 需求 4（B站取流超时 · 镜像重试）：当前章的镜像候选链
    ///（getPlayUrlCandidates 返回主选 + backup_url 镜像，主选已服务，
    /// 此处存剩余备选）与已切换次数。watchdog 判定「零字节 / 中途停滞」
    /// 挂起形态时自动取下一候选重建条目（storeResolved 重定向占位 URI
    /// 缓存 → loadCurrentChapter 缓存命中直接服务新镜像）；链耗尽或达
    /// 上限才向用户报错。loader Task（后台）与 watchdog（main asyncAfter）
    /// 并发访问，统一经 mirrorLock。
    private var mirrorCandidates: [String] = []
    private var mirrorAttempts = 0
    private let mirrorLock = NSLock()
    /// build 48 · 需求 4：watchdog 慢速延长观察的采样基线与延长轮次——
    /// 到点采样 totalForwardedBytes，增量 ≥ streamProgressFloorBytes 视为
    /// 「数据在缓慢到达」延长观察（不掐可恢复的缓冲），否则按挂起处理。
    private var watchdogByteBaseline: Int64 = 0
    private var watchdogExtensions = 0

    /// v1.4.3 · P0（取证 A）+ build 33 · P0-2：B站 CDN 代理取流专用 session——
    /// 带 Referer/UA（B站 CDN 实测裸请求一律 403）；证书固定 fail-closed
    /// （bilivideo.com 等已在 PinnedDomainAllowlist 后缀白名单内，取证 C 核实）。
    /// build 33：delegate 升级为 ProxyStreamSessionDelegate（内部转发质询给
    /// PinningURLSessionDelegate，挂载口径不变），dataTask 按块回调转发。
    /// 在 init 装配：存储属性初始化器不能引用其它实例属性。
    /// build 45 · 反馈 1a：构造时传入错误透传 recorder（loader 层失败原文回写）。
    private var proxyStreamDelegate: ProxyStreamSessionDelegate!
    /// build 45 · 反馈 1a：session 与 delegate 都改为 var + 隐式解包——delegate
    /// 闭包捕获 self，只能在 super.init() 之后构造（Swift 两阶段初始化），
    /// session 挂 delegate 故同批次赋值；init 尾部即完成，运行时非空。
    private var proxySession: URLSession!

    // MARK: - Bug 2 播放历史落库 + 增强 5.3 下一章预取

    /// 历史落库出口（AppContainer 注入 AlbumRepository；单测可注入假实现）
    var historyRecorder: (any PlaybackHistoryRecording)? = nil
    private static let historyThrottleMs: Int64 = 5_000
    private var lastHistoryWriteMs: Int64 = 0
    // build 19 P1-2：原实现 `Task { await recorder.recordHistory(...) }` 无序并发，
    // 快速切章时旧章节的写任务可能后到后写，历史回跳旧章。
    // 改为「串行排水 + 只保留最新」：写入任务严格串行，同一时刻只保留最新一次待写数据——
    // 旧章节数据要么被新章节数据覆盖掉（从未落库），要么先于新数据写入（最终值=新章节）。
    private struct PendingHistoryWrite: Sendable {
        let album: Album
        let chapter: Chapter
        let positionMs: Int64
        let durationMs: Int64
        let sessionStartedAt: ContinuousClock.Instant
    }
    @ObservationIgnored private var historySessionStartedAt: ContinuousClock.Instant = .now
    private var pendingHistoryWrite: PendingHistoryWrite?
    private var historyDrainTask: Task<Void, Never>?
    private let historyLock = NSLock()

    // MARK: - build 55 · P1-2：静默装载期的写历史抑制（状态机）

    /// 静默装载（打开详情页定位 / 启动恢复）之后、用户真正开始播放之前，
    /// **所有自动落历史通道**一律抑制：装载瞬间（原有 silentWrite 两点）、
    /// 暂停 `pause()`、退页 `deinit`（末行调 pause()）、周期观察器（每秒一拍）、
    /// 章末自动落库——它们此前都不看 silentWrite（b54 复检 3b：三通道漏守卫）。
    ///
    /// 后果不可接受的原因（复检反向推演，比研发自述更重一层）：落一条旧位置历史
    /// 会走 `AlbumRepository.recordHistory` 把 `updatedAt` 顶成 now，覆盖用户上次
    /// 真实收听的位置——静默装载只是「看一眼」，不该改写续播进度；下次打开书
    /// 就会定位到本次装载点而非用户上次听到的位置。
    ///
    /// 状态机（唯一事实源 = 本标志，读写都在主线程/装载入口）：
    /// * 置真：`loadCurrentChapter(silentWrite: true)`（`prepareQueue` 静默分支透传）
    /// * 置假：① `play()` —— 用户按下播放（即便条目尚未就绪，收听意图已成立）；
    ///        ② 任何 `loadCurrentChapter(silentWrite: false)` —— 非静默装载本身就是
    ///           收听行为（用户点章 / 继续收听 / 切章 / 重试 / 镜像重试 / 章末连播）。
    /// * 不会长期粘滞：静默装载 `autoPlay: false` 不自动起播，故解除点只在用户动作上。
    private(set) var historyWriteSuppressed = false

    private func suppressHistoryWrites() { historyWriteSuppressed = true }
    private func releaseHistorySuppression() {
        historyWriteSuppressed = false
        historySessionStartedAt = .now
    }

    /// 测试可观测（build 55 · P1-2）：抑制态下被闸门拦下的写历史尝试。
    ///
    /// 为什么需要这个同步回调（而不是只看 recorder 调用次数）：`deinit` 通道经
    /// `deinit` 末行 → `pause()` → `recordHistory` 触发，而落库走的是
    /// `Task { [weak self] in await self?.drainHistoryQueue() }`——deinit 期间对
    /// 正在析构对象的 weak 引用**立即解引用为 nil**，排水任务根本不会执行，
    /// 因此 recorder 侧「零调用」在有无闸门两种实现下都成立，不能作为证据。
    /// 本回调在闸门处**同步**触发，使 deinit 通道可被真实构造、真实驱动、同步取证。
    /// 生产恒为 nil。
    var onSuppressedHistoryWriteForTesting: (() -> Void)?

    /// 下一章直链预取任务（每次换章重建）
    private var prefetchTask: Task<Void, Never>?
    /// 已解析直链缓存条目（build 58 · 修复 1）：直链 + **解析时刻**（毫秒）。
    ///
    /// 为什么必须带时刻：v1.4.4 之前的缓存只有「占位 URI → 直链」一对值，没有
    /// 任何时效概念，也没有失败淘汰。锁屏长听（后台放几十分钟）之后切下一章，
    /// resourceLoader 命中的是**几十分钟前预取下来的 B站签名直链**——签名/CDN
    /// 侧已失效，代理取流 403（非 2xx 守卫）→ 非可重试错误 → 终局报错。
    struct ResolvedPlayUrlEntry {
        let url: String
        /// 该直链**由解析接口返回**的时刻（毫秒）。镜像重定向重写同一条目时取
        /// 重写时刻（镜像取自本次装载窗口内的同批解析结果，语义上是「本窗口内
        /// 仍在用」，见 storeResolved 注释）。
        let resolvedAtMs: Int64
    }

    /// 已解析直链缓存：占位 URI → 直链条目；resourceLoader 命中即秒回，切章零等待
    private var resolvedPlayUrls: [String: ResolvedPlayUrlEntry] = [:]
    /// 占位 URI → 该次解析得到的**剩余候选镜像** + **同批解析时刻**（build 58 · 修复 3）：
    /// 缓存命中时据此补镜像链（原先命中即服务、不补链，切章失败无镜像可换）。
    /// 带时刻的理由：镜像与主选同批解析、同批过期——若把过期镜像当新鲜链装回去，
    /// 切章失败时换到的是另一条同样 403 的地址，白白消耗一次切换额度。
    struct MirrorChainEntry {
        let candidates: [String]
        let resolvedAtMs: Int64
    }
    private var resolvedMirrorChains: [String: MirrorChainEntry] = [:]
    private let resolveLock = NSLock()
    private static let resolvedCacheLimit = 12

    /// 播放中预缓存的后续章节数（用户要求：后 5 章）。
    static let prefetchAheadCount = 5
    /// v2.4.2：弱网自适应——连续失败 ≥2 次视为弱网，预取降到 2 章，减少无效请求。
    static let weakNetworkFailureThreshold = 2
    static let weakNetworkPrefetchCount = 2
    static func prefetchAheadCount(consecutiveFailures: Int) -> Int {
        consecutiveFailures >= weakNetworkFailureThreshold
            ? weakNetworkPrefetchCount : prefetchAheadCount
    }
    /// v2.4.2：失败重试指数退避——delay = 0.5s * 2^(attempt-1)，上限 4s。
    static func retryDelayMs(attempt: Int) -> Int {
        let a = max(1, attempt)
        return min(4000, 500 * (1 << min(a - 1, 3)))
    }

    /// 纯函数：当前章之后的预取窗口，供实现与单测共用同一口径。
    /// v2.4.2：aheadCount 可注入，弱网时由调用方传 2 章。
    static func prefetchRange(currentIndex: Int, totalCount: Int,
                              aheadCount: Int = prefetchAheadCount) -> Range<Int>? {
        let start = currentIndex + 1
        guard start >= 0, start < totalCount else { return nil }
        let end = min(start + aheadCount, totalCount)
        return start..<end
    }

    /// build 58 · 修复 1：**B站签名直链缓存时效**（10 分钟）。
    ///
    /// 阈值依据：
    /// 1. B站 playurl 直链的 deadline 签名窗口是**小时级**（服务端给 2 小时量级），
    ///    10 分钟远小于签名有效期——不会把「还完全有效」的直链误判过期而白白重解析；
    /// 2. 但签名的理论窗口不是可用性保证：CDN 侧会按节点调度/资源迁移提前淘汰
    ///    （b48/b49 真机取证里主选 upos-sz-* 节点出现过 TLS 失败、镜像切换），
    ///    本层对「已失效」的唯一观测点就是取流被拒（HTTP 403）——所以只要留出
    ///    足够短的重解析周期，让**换章那一刻**尽可能拿到新签名即可；
    /// 3. 锁屏长听的真实间隔是「几分钟到几十分钟」，10 分钟覆盖「后台放置一段
    ///    时间后再切章」这一典型失效窗口（预取条目在下一次切章时必然已超阈值）；
    /// 4. 不取更短（如 60 秒）的理由：每章一次 playurl 已是既有成本（wbi 签名 +
    ///    playurl 请求，且服务端有 412 风控），缓存命中主要用于**同章 seek/重开**
    ///    这类秒级重复请求；阈值过短会把这类请求也推回解析接口，放大风控暴露面；
    /// 5. 与代理层约束无冲突：proxySession 的单请求超时 30s、资源级 6h，均远
    ///    大于本阈值，不存在「缓存未过期但代理层已放弃」的错配。
    ///
    /// **非 B站源不设 TTL**（判断与理由）：redirect 直链域（tingyou API / xmcdn
    /// 等）的播放地址不带 deadline 签名，天然没有「过期」语义；而且这些源走
    /// `serveResolved` 的 redirect 分支，取流由 AVPlayer 自行发起，我们**没有**
    /// 「取流被拒」的观测点来判定失效。给它们套一个时间阈值只会把完全可用的
    /// 直链判过期；它们真失效时的兜底是修复 2（item `.failed` 清掉该章缓存，
    /// 手动重试即现解析）。
    static let biliSignedUrlCacheTTLMs: Int64 = 10 * 60 * 1000

    /// build 58 · 修复 1：缓存时刻来源（毫秒）。生产读系统时间；用例注入可推进
    /// 的时钟，从而对「过期」这条纯时间判据做行为级取证（不必真等 10 分钟）。
    @ObservationIgnored var resolveClockMsProvider: () -> Int64 = {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// build 58 · 修复 4：**本轮装载内已自愈过的章节**（防 403 风暴）。
    /// 用户主动装载（非 keepMirrorChain）时清空——所以「手动重试」仍可获得一次
    /// 新的自愈机会，而一次自愈链内部的二级 403 直接终局。
    ///
    /// build 59 · P1-1：**记账口径 = 「真的为当前章执行过自愈」才记账**。
    /// 依据三条：
    /// 1. 键是**该章的占位 URI**（`src + albumId + chapter_idx`），额度天然按章归属，
    ///    不存在「A 的额度被 B 消耗」的通道——集合里没有别的章的键，B 的自愈判定
    ///    只看 B 自己的键是否在内。
    /// 2. **跨章迟到的 403 不记账**（`isCurrentChapterOwnerKey` 不通过就直接返回）：
    ///    那一刻并没有执行自愈，若照记，该章等真成为当前章时会发现「自己已经自愈过」
    ///    而拿不到机会——这正是复检指出的「A 期间到达的 403 让 B 失去机会」的镜像形态
    ///    （B 与 A 同源同书不同章时，两个键不同，但若在 A 的 403 上笼统「记一次」，
    ///    就会把额度记到错的地方）。
    /// 3. **额度按装载轮次重置**（`loadCurrentChapter` 的 `!keepMirrorChain` 分支
    ///    `removeAll()`）：迟到 403 的那一章再次成为当前章，必然经过一次用户主动装载
    ///    （点章 / 切章 / 重试 / 章末连播），那一轮额度清空 → 该章重新获得一次自愈机会。
    ///    这不是「漏网」，而是原设计（手动重试必须能救回该章，否则一次失败即永久终局）。
    ///    镜像重建（keepMirrorChain）不清账——同一轮内不会靠换镜像反复骗取自愈。
    private var forbiddenSelfHealKeys: Set<String> = []
    /// build 58 · 修复 4：自愈累计次数（诊断与用例只读）。
    private var forbiddenSelfHealCountStorage = 0

    /// build 59 · P1-1 测试接缝：`loadCurrentChapter` 的累计调用次数。
    ///
    /// 用途（行为级取证，不是源码文本扫描）：复检指出修复 4 的既有四条用例
    /// 全部把「失败章」与「当前章」设为同一章，跨章场景零覆盖；而「跨章迟到 403
    /// 有没有偷偷重载当前章」只能靠**重载次数**确定，不能靠镜像链条数间接推断
    /// （链被清后又装回、条目被拆又重建都可能让条数看起来一样）。
    /// 仅一个 Int 自增，不触碰播放机器 / 闸门 / 缓存，生产行为零影响；
    /// `@ObservationIgnored` 保证自增不触发 SwiftUI 重渲染。
    @ObservationIgnored private var chapterLoadCountStorage = 0
    var chapterLoadCountForTesting: Int { chapterLoadCountStorage }

    var isPlaying: Bool = false
    // 锁屏与耳机的播放命令不经过 SwiftUI 页面，必须和主界面使用相同的强更状态。
    private let updateLock = NSLock()
    @ObservationIgnored private var updateRequired = false
    private var playbackBlocked: Bool { updateLock.withLock { updateRequired } }

    func setUpdateRequired(_ blocked: Bool) {
        updateLock.withLock { updateRequired = blocked }
        if blocked && isPlaying { pause() }
    }

    var currentPositionMs: Int64 = 0
    /// build 57 · 复检 P2-2：本次装载传入的**目标起播位置**（毫秒，`chapterStartMs`
    /// 的原始入参：历史进度 / 0）。镜像重建按抑制态决定是否沿用它——见
    /// `mirrorRebuildStartMs(suppressed:livePositionMs:launchStartPosMs:)`。
    /// 为什么必须记下来：静默装载 `autoPlay: false` 不会产生时钟拍，
    /// `currentPositionMs` 在抑制态下没有意义，不能当「历史位置」用。
    private(set) var launchStartPosMs: Int64 = 0
    var durationMs: Int64 = 0
    var speed: Float {
        get { _speed }
        set {
            _speed = newValue
            // build 27：统一走 applyRate（倍速间歇性失效加固——见 applyRate 注释）
            applyRate()
            if let album = currentAlbum {
                UserDefaults.standard.set(newValue, forKey: "speed_" + album.listeningKey)
            } else {
                UserDefaults.standard.set(newValue, forKey: "playback_speed")
            }
        }
    }

    /// build 27（倍速间歇性失效加固）：统一速率重放入口。
    /// AVPlayer 的实际播放速率会在系统事件后被静默重置回默认（1.0 或暂停）：
    /// 播放条目替换（replaceCurrentItem / 自动切章新条目）、音频会话中断结束
    /// （来电、耳机拔插）、缓冲卡顿恢复、status 重新 readyToPlay——
    /// 用户在这类状态附近改倍速后，播放即呈现「选了没效果」的间歇性失效。
    /// 修复：所有此类事件汇聚到本入口，按当前 speed 与播放态重放 player.rate；
    /// 暂停态不强制起播（guard isPlaying）。
    private func applyRate() {
        guard isPlaying else { return }
        player.rate = speed
    }

    /// build 27：音频会话中断结束是否应恢复播放并重放速率（纯函数供单测）。
    /// AVAudioSession.interruptionOptions.shouldResume 语义：可恢复（多数音频场景 true）。
    static func shouldResumeAfterInterruption(typeRaw: Int, optionsRaw: Int) -> Bool {
        // ended：中断结束；shouldResume 位：系统建议恢复播放
        typeRaw == AVAudioSession.InterruptionType.ended.rawValue
            && (optionsRaw & Int(AVAudioSession.InterruptionOptions.shouldResume.rawValue)) != 0
    }
    var currentChapterTitle: String = ""
    var currentAlbumTitle: String = ""
    var coverUrl: String? = nil
    /// build 21 · 反馈 1：播放模式（顺序/单曲循环/列表循环），UserDefaults 持久化。
    private(set) var playMode: PlayMode = PlayMode(rawValue: UserDefaults.standard.integer(forKey: "play_mode")) ?? .sequence
    private static let playModeKey = "play_mode"

    // MARK: - build 25 · 片头/片尾跳过（对齐安卓 v1.3.0 item 8）

    /// 当前书片头跳过秒数（默认 0 = 关闭；设置面板 Binding 读）。
    var introSkipSeconds: Int {
        guard let album = currentAlbum else { return 0 }
        return skipStore.intro(for: album.source, albumId: album.albumId)
    }
    /// 当前书片尾跳过秒数（默认 0 = 关闭）。
    var outroSkipSeconds: Int {
        guard let album = currentAlbum else { return 0 }
        return skipStore.outro(for: album.source, albumId: album.albumId)
    }

    /// 起播位置决策（纯函数供单测）：恢复进度优先，其次片头跳过秒数。
    /// 对齐安卓 PlaybackService.applyIntroSkip（新章起播 seek 到指定秒），
    /// 但恢复播放场景保留用户上次进度，不被片头跳过覆盖。
    static func chapterStartMs(startPosMs: Int64, introSec: Int) -> Int64 {
        if startPosMs > 0 { return startPosMs }
        return Int64(max(0, introSec)) * 1000
    }

    /// build 57 · 复检 P2-2：镜像重建的起播位置决策（纯函数供单测）。
    ///
    /// 背景：`rebuildForMirrorRetry()` 此前不传 `startPosMs`，取缺省 0——真实收听中
    /// （第 8 分钟）网络失败切镜像，位置被 seek 回章首，是明确的体验退化。
    ///
    /// 但两个场景的位置来源**必须分开**，否则会打坏静默闸门的既定语义：
    /// * **抑制态**（静默装载、用户尚未真正收听）：重建只是同一装载过程的内部换源，
    ///   必须仍定位到 `applyPlan` 给出的目标历史位置（`launchStartPosMs`）。
    ///   此时 `currentPositionMs` 不可用（`autoPlay: false` 无时钟拍），
    ///   若拿它当位置源等于把定位打回章首。
    /// * **非抑制态**（真实收听中换镜像）：保留实时播放位置 `currentPositionMs` 续播。
    ///   若该值为 0（刚装载、尚未产生时钟拍，位置未知），退回本次装载的目标位置，
    ///   避免「已知历史进度」被一次换镜像抹成 0。
    static func mirrorRebuildStartMs(suppressed: Bool, livePositionMs: Int64,
                                     launchStartPosMs: Int64) -> Int64 {
        if suppressed { return launchStartPosMs }
        if livePositionMs > 0 { return livePositionMs }
        return launchStartPosMs
    }

    /// 片尾跳过判定（纯函数供单测）：剩余时长 ≤ 指定秒（且确实在播放中）时触发。
    /// 对齐安卓 startOutroSkipWatcher：`remainingMs <= outroMs` 切下一章。
    static func shouldSkipOutro(positionMs: Int64, durationMs: Int64, outroSec: Int) -> Bool {
        guard outroSec > 0, durationMs > 0 else { return false }
        let remaining = durationMs - positionMs
        return remaining > 0 && remaining <= Int64(outroSec) * 1000
    }

    /// 设置当前书片头跳过秒数（对齐安卓 PlayerViewModel.setIntroSkip）。
    func setIntroSkip(_ seconds: Int) {
        guard let album = currentAlbum else { return }
        skipStore.setIntro(seconds, src: album.source, albumId: album.albumId)
    }

    /// 设置当前书片尾跳过秒数（对齐安卓 PlayerViewModel.setOutroSkip）。
    func setOutroSkip(_ seconds: Int) {
        guard let album = currentAlbum else { return }
        skipStore.setOutro(seconds, src: album.source, albumId: album.albumId)
    }

    /// build 21 · 反馈 1：章节自然播完后的动作决策（纯函数供单测）。
    /// 顺序播放到尾即停（与旧行为一致）；单曲循环重播本章；列表循环尾章后回第一章。
    enum ChapterFinishedAction: Equatable {
        case advance          // 进下一章
        case stop             // 到尾即停（顺序模式）
        case replayCurrent    // 重播本章（单曲循环）
        case wrapToFirst      // 回第一章（列表循环到尾）
    }

    static func chapterFinishedAction(playMode: PlayMode, currentIdx: Int, chapterCount: Int) -> ChapterFinishedAction {
        let isLast = currentIdx + 1 >= chapterCount
        switch playMode {
        case .sequence:
            return isLast ? .stop : .advance
        case .repeatOne:
            return .replayCurrent
        case .repeatAll:
            return isLast ? .wrapToFirst : .advance
        }
    }

    func setPlayMode(_ mode: PlayMode) {
        playMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.playModeKey)
    }

    init(playbackRepository: PlaybackRepository? = nil, skipStore: SkipSettingsStore = SkipSettingsStore()) {
        self.playbackRepository = playbackRepository
        self.skipStore = skipStore
        // build 33 · P0-2：代理流 session 构造器装配（配置与 build 32 完全一致：
        // Referer/UA/Origin 头 + 30s 请求超时 / 6h 资源超时；delegate 为
        // ProxyStreamSessionDelegate——证书固定转发 + dataTask 按块转发）
        let proxyConfig = URLSessionConfiguration.default
        proxyConfig.timeoutIntervalForRequest = 30
        proxyConfig.timeoutIntervalForResource = 60 * 60 * 6 // 长音频流式，资源级放宽
        proxyConfig.httpAdditionalHeaders = [
            "User-Agent": BiliAdapter.USER_AGENT,
            "Referer": BiliAdapter.REFERER,
            "Origin": BiliAdapter.REFERER,
        ]
        // build 45 · 反馈 1a（错误透传）：先构造 delegate（recorder 闭包把
        // 取流层失败原文写入 loaderFailureRecord），再构造 session——
        // 属性已改为 var + 隐式解包。注意：delegate 构造含 self 捕获，
        // 必须放在 super.init() 之后（Swift 两阶段初始化：super.init 前
        // 不允许读取 self）。
        super.init()
        let proxyDelegate = ProxyStreamSessionDelegate(
            failureRecorder: { [weak self] message in
                self?.recordLoaderFailure(message)
            },
            metaRecorder: { [weak self] message in
                self?.recordLoaderMeta(message)
            },
            denialRecorder: { [weak self] status, host, ownerKey in
                // build 58 · 修复 2/4：取流被拒（非 2xx）→ 清该章缓存；B站 403
                // 另走一次性自愈。闭包跑在代理 session 的 delegate 队列（后台线程），
                // handleChapterLoadFailure 内部只碰锁与状态 + 自愈经
                // rebuildForMirrorRetry() 自带「非主线程切主队列」的线程适配。
                self?.handleChapterLoadFailure(ownerKey: ownerKey,
                                               statusCode: status, sourceHost: host)
            })
        self.proxyStreamDelegate = proxyDelegate
        self.proxySession = URLSession(configuration: proxyConfig,
                                       delegate: proxyDelegate,
                                       delegateQueue: nil)
        _speed = UserDefaults.standard.float(forKey: "playback_speed")
        if _speed < 0.5 || _speed > 4.0 { _speed = 1.0 }
        setupAudioSession()
        setupNowPlaying()
        addPeriodicTimeObserver()
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .sink { [weak self] note in
                // build 57 · 复检 P2-3（防误触发误写）：章末动作只对**当前条目**成立。
                // 切章 / 镜像重建会拆掉旧条目，旧条目迟到的「播完」通知不得触发章末
                // 动作（否则会按旧章序号写一条历史）——与 statusObserver `.failed`
                // 分支的 `item === player.currentItem` 同口径。
                guard let finished = note.object as? AVPlayerItem,
                      finished === self?.player.currentItem else { return }
                self?.onChapterFinished()
            }
            .store(in: &cancellables)
        // build 27（倍速加固）：音频会话中断结束（来电/耳机拔插）后，
        // AVPlayer 可能不恢复或恢复到默认速率——统一 applyRate 重放当前 speed。
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self = self,
                      let info = note.userInfo,
                      let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt
                else { return }
                if Self.shouldResumeAfterInterruption(typeRaw: Int(typeRaw), optionsRaw: Int(optionsRaw)) {
                    self.applyRate()
                }
            }
            .store(in: &cancellables)
    }

    private func setupAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetooth])
            try session.setActive(true)
        } catch {
            print("AudioSession setup error: \(error)")
        }
    }

    private func setupNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = currentChapterTitle
        info[MPMediaItemPropertyArtist] = currentAlbumTitle
        if let url = coverUrl, let imgURL = URL(string: url) {
            // async load handled separately
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? speed : 0.0
        info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000.0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(currentPositionMs) / 1000.0
        center.nowPlayingInfo = info

        let cmdCenter = MPRemoteCommandCenter.shared()
        cmdCenter.playCommand.addTarget { [weak self] _ in
            self?.play(); return .success
        }
        cmdCenter.pauseCommand.addTarget { [weak self] _ in
            self?.pause(); return .success
        }
        // 锁屏/耳机/车机 3 键显式启用：上一章 / 播放暂停 / 下一章。
        // v2.5.9：移除 15 秒跳转按钮；系统进度条拖动（changePlaybackPosition）保留。
        cmdCenter.previousTrackCommand.isEnabled = true
        cmdCenter.nextTrackCommand.isEnabled = true
        cmdCenter.nextTrackCommand.addTarget { [weak self] _ in
            self?.nextChapter(); return .success
        }
        cmdCenter.previousTrackCommand.addTarget { [weak self] _ in
            self?.previousChapter(); return .success
        }
        cmdCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let ev = event as? MPChangePlaybackPositionCommandEvent {
                self?.seek(to: Int64(ev.positionTime * 1000))
            }
            return .success
        }
        // v2.5.9：15 秒跳转按钮不再暴露在锁屏/车机，App 内按钮不受影响。
        cmdCenter.skipForwardCommand.isEnabled = false
        cmdCenter.skipBackwardCommand.isEnabled = false
    }

    private func addPeriodicTimeObserver() {
        let interval = CMTime(seconds: 1, preferredTimescale: 1)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self = self else { return }
            // build 36 返修（CI #6 进程崩溃根因）：条目 .failed / replaceCurrentItem
            // 替换瞬间，periodic observer 会对无效 CMTime（seconds = NaN/Inf）回调——
            // Int64(NaN * 1000) 是致命转换错误（"Double value cannot be converted to
            // Int because it is either infinite or NaN"），直接杀死进程。CI 铁证：
            // testHistoryWriteSerializedLatestChapterWins 是全进程唯一「repository
            // == nil 且 play() 激活时钟」的用例——占位 URI 必然解析失败、item 必
            // .failed，即崩（三轮 0.000s + app 进程实例 12316→12874，b35 已复现、
            // 排除 b36 回归）；真机 repository 非 nil 正常加载、CMTime 有效不触发。
            // 防御：NaN/Inf 拍直接跳过，位置保持上一拍值，等条目就绪后恢复。
            guard time.seconds.isFinite else { return }
            self.currentPositionMs = Int64(time.seconds * 1000)
            if self.isPlaying, let target = self.profile?.skipTarget(at: self.currentPositionMs) {
                self.seek(to: target)
                return
            }
            self.updateNowPlaying()
            self.checkOutroSkip()
            self.recordHistory() // Bug 2：进度节流落库（~5s 一次）
        }
    }

    private func updateNowPlaying() {
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = currentChapterTitle
        info[MPMediaItemPropertyArtist] = currentAlbumTitle
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? speed : 0.0
        info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000.0
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(currentPositionMs) / 1000.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 起始章语义（build 54 · 需求 a/c：把 b36 的「双语义靠 index 优先匹配蒙混」显式化）。
    ///
    /// 为什么必须显式：`startIdx` 历史上被两种口径共用——
    /// * AlbumScreen 点章传的是 **`ch.index`（源原生章号）**；
    /// * 恢复链路（启动恢复 / 书架恢复 / build 54 打开书定位）传的是
    ///   `HistoryResumePlanner.locate` 输出的 **数组位置（0 基）**。
    /// 两者在 1 基源（tingyou）上**相差 1**：`locate` 给出位置 k-1（k 是章号），
    /// 而 `firstIndex(where: { $0.index == k-1 })` 正好命中章号 k-1 —— 早一章。
    /// b36 注释声称「index 0 基连续的源两种语义重合」，只对 0 基源成立，
    /// 1 基主力源（听友FM）恢复稳定早一章，跨端续播（需求 c）在主力源不可用。
    /// 现改为显式枚举，两种口径各自走各自的解析，不再靠「先按 index 猜一次」。
    enum ChapterStart: Equatable, Sendable {
        /// 章 index 值（源原生章号，UI 点章用）
        case indexValue(Int)
        /// 章节数组位置（0 基，恢复 / 定位链路用）
        case arrayPosition(Int)
    }

    /// `silentWrite`（build 54 · 需求 c）：静默装载（打开详情页定位）**不得写历史**。
    /// 装载内部会 `recordHistory(force: true)` 落一条起播记录——若照写，打开一次详情页
    /// 就会把本书 `updatedAt` 顶成「现在」，覆盖用户上次真实收听的位置，
    /// 下次打开会定位到本次装载点而非上次收听点。故定位装载走 silent。
    func prepareQueue(album: Album, chapters: [Chapter], start: ChapterStart,
                      startPosMs: Int64 = 0, silentWrite: Bool = false) {
        lastPause = nil
        currentAlbum = album
        let saved = UserDefaults.standard.float(forKey: "speed_" + album.listeningKey)
        let fallback = UserDefaults.standard.float(forKey: "playback_speed")
        _speed = (0.5...4.0).contains(saved) ? saved : ((0.5...4.0).contains(fallback) ? fallback : 1)
        currentChapters = chapters
        switch start {
        case .indexValue(let idx):
            // 章号值：精确 index 匹配优先；源重排 / 乱序时夹取兜底（旧行为不变）
            currentChapterIdx = chapters.firstIndex(where: { $0.index == idx })
                ?? min(max(0, idx), max(chapters.count - 1, 0))
        case .arrayPosition(let pos):
            // 数组位置：直接夹取到有效范围。**不得再按 index 值二次猜测**——
            // 那正是 1 基源早一章的来源。
            currentChapterIdx = min(max(0, pos), max(chapters.count - 1, 0))
        }
        currentAlbumTitle = album.title
        coverUrl = album.coverUrl
        loadCurrentChapter(startPosMs: startPosMs, autoPlay: false, silentWrite: silentWrite)
    }

    /// 兼容重载：默认按「章 index 值」解释（既有 AlbumScreen / 单测调用点口径）。
    func prepareQueue(album: Album, chapters: [Chapter], startIdx: Int, startPosMs: Int64 = 0) {
        prepareQueue(album: album, chapters: chapters,
                     start: .indexValue(startIdx), startPosMs: startPosMs)
    }

    func playQueue(album: Album, chapters: [Chapter], startIdx: Int, startPosMs: Int64 = 0) {
        prepareQueue(album: album, chapters: chapters, startIdx: startIdx, startPosMs: startPosMs)
        play()
    }

    /// 恢复 / 定位链路专用：按数组位置起播（build 54 需求 a/b）。
    func playQueue(album: Album, chapters: [Chapter], startArrayPosition pos: Int,
                   startPosMs: Int64 = 0) {
        prepareQueue(album: album, chapters: chapters,
                     start: .arrayPosition(pos), startPosMs: startPosMs)
        play()
    }

    private func loadCurrentChapter(startPosMs: Int64 = 0, autoPlay: Bool = true,
                                    keepMirrorChain: Bool = false, silentWrite: Bool = false) {
        guard !autoPlay || !playbackBlocked else { return }
        guard currentChapterIdx < currentChapters.count else { return }
        // build 59 · P1-1：重载次数计数（测试接缝，见 `chapterLoadCountForTesting`）。
        chapterLoadCountStorage += 1
        // build 57 · 复检 P2-2：记下本次装载的目标起播位置（早退分支同样生效），
        // 供镜像重建在抑制态下沿用——保住 applyPlan 的「定位到历史进度」语义。
        launchStartPosMs = startPosMs
        // build 55 · P1-2（状态机）：静默装载 → 进入抑制态；**真正进入播放态**或
        // **用户动作触发的非静默装载** → 退出抑制态（点章 / 继续收听 / 切章 / 重试 /
        // 章末连播本身就是收听行为）。
        // 例外：镜像重试（keepMirrorChain）是**同一装载过程的内部重建**（取流失败后
        // 换 backup 镜像重建条目），**不改变本次装载的静默/非静默性质**——不得借它
        // 解除抑制（否则静默装载 + 20s 看门狗换镜像即可绕过闸门写历史）。
        //
        // build 56 · P1-A（复检：实现与上述意图不自洽）：b55 此分支写成
        // `else if autoPlay || !keepMirrorChain`，而两处镜像重建调用点
        //（statusObserver `.failed` 的 `.retry` 分支 / 流式看门狗切镜像）都传的是
        // `loadCurrentChapter(autoPlay: true, keepMirrorChain: true)` —— 抑制态被
        // autoPlay 直接解除，落历史 + 顶 updatedAt，闸门可被「静默装载后切镜像」绕过
        //（与 b54 P1-2 同一失败模式：静默装载后换镜像绕过闸门，写历史污染真实续播位置）。
        // 现改为：**镜像重建（keepMirrorChain）一律由调用方透传当前抑制态**
        //（silentWrite 语义 = 本次装载是否静默），抑制期重建既不解除抑制、也不落历史；
        // 非镜像装载维持原状（autoPlay 或用户动作 ⇒ 解除并照写）。
        // 标志在函数**入口**置位，早退分支同样生效。
        if silentWrite {
            suppressHistoryWrites()
        } else if !keepMirrorChain {
            releaseHistorySuppression()
        }
        // v1.4.3 · P0（取证 D）：新章加载即清上次播放失败提示（切章/重试共用）
        playbackError = nil
        // build 45 · 反馈 1a（错误透传）：同步清 loader 层失败记录槽
        //（防上一章的旧诊断原文拼进本章错误文案）。
        clearLoaderFailureRecord()
        // build 45 · CI 第一轮（反馈 2a/2b）：新章加载置中间态 + 重置看门狗
        //（切章/重试共用入口，旧看门狗必须作废——否则上一章的超时会误报进新章）。
        playbackWatchdog?.cancel()
        playbackWatchdog = nil
        // build 48 · 需求 4：watchdog 超时形态采样归零（新条目从 0 计）；
        // 镜像链默认随新条目失效（切章/用户重试），仅镜像重试自身
        // （keepMirrorChain=true）保留剩余候选与已切次数，链不中断。
        proxyStreamDelegate?.resetForwardedBytes()
        watchdogByteBaseline = 0
        watchdogExtensions = 0
        if !keepMirrorChain {
            mirrorLock.lock()
            mirrorCandidates = []
            mirrorAttempts = 0
            mirrorLock.unlock()
            // build 58 · 修复 4：用户主动装载（点章 / 切章 / 重试）开启新的一轮，
            // 上一轮的自愈记账随之作废——手动重试仍能拿到一次自愈机会。
            resolveLock.lock()
            forbiddenSelfHealKeys.removeAll()
            resolveLock.unlock()
        }
        isChapterLoading = true
        let ch = currentChapters[currentChapterIdx]
        if let album = currentAlbum {
            let window = currentChapters.dropFirst(currentChapterIdx).prefix(Self.prefetchAheadCount + 1)
            ChapterAudioCache.shared.prioritize(source: album.source, albumId: album.albumId,
                                               chapters: window.map(\.index))
        }
        currentChapterTitle = ch.title
        currentChapterIdx = currentChapters.firstIndex(where: { $0.chapterId == ch.chapterId }) ?? currentChapterIdx

        // build 36 返修（r4 · CI 失败 1+3 进程击杀收口）：nil repository（单测/预览配置，
        // 生产经 AppContainer 恒注入非 nil）下不再构造 AVAsset/AVPlayerItem/
        // resourceLoader/statusObserver 播放机器。取证：r4 两条 0.000s 失败 + 两次 PID
        // 更替；受害者之一 testChapterStartUsesIntroWhenNoResume 是纯静态函数用例（无
        // PM 实例、无 play()，源码可证）——崩点不在受害用例自身，而是异步余震随机砸中
        // 后续用例，按受害者画像归因不可靠。全部命中用例的共同点只有一个：占位 URI 的
        // AVAsset 必然加载失败（nil repo → loader Task 立即 finishLoading(.unsupportedURL)
        // → item .failed），AVFoundation 异步加载/取消机器全程跑在注定失败的条目上，且
        // 用例收尾时 PM 随即释放——崩溃藏在该机器与我们对象生命周期的竞态区（deinit 撤
        // observer、replaceCurrentItem 取消在途请求、KVO token 重赋值并发失效、deleg非
        // 持有引用等），属 EXC 级内存事故而非 Swift trap：play→prepare→load→loader 全链
        // 静态审计无强解包、无 try!/as!、数值转换已全部设防（周期观察器与 duration 的
        // isFinite 守卫）。CI 并行测试模式断言消息不进 test.log、xcresult 未上传、崩溃
        // 回溯不可得，沙箱无 Swift 工具链无法复现，无法指认到具体 trap 行——按约定采用
        // 「nil repository 优雅失败」收口：历史照记（含片头跳过位置）、章节标题照设、
        // 预取自守卫，播放机器整体不建，isPlaying 维持 false（play() 对空条目本就早退）。
        // 生产路径（repository 非 nil）行为完全不变。
        guard playbackRepository != nil else {
            let albumSource = currentAlbum?.source ?? "tingyou"
            let albumId = currentAlbum?.albumId ?? 0
            let startMs = Self.chapterStartMs(startPosMs: startPosMs,
                                               introSec: skipStore.intro(for: albumSource, albumId: albumId))
            // build 57 · 复检 P2-2：装载即把「当前位置」对齐到本次装载落点——
            // 否则切章后到首个时钟拍之前，`currentPositionMs` 仍是**上一章**的位置，
            // 镜像重建会拿它当续播点（跨章错位 seek）。
            currentPositionMs = startMs
            if !silentWrite { recordHistory(force: true, positionMs: startMs) }
            scheduleNextChapterPrefetch()
            return
        }

        // v1.4.3 · P0（取证 D）：statusObserver 须能引用当前源（ting59 失效文案特化用）
        let failedSource = currentAlbum?.source ?? ""
        // P0-1：构建占位 URI，经 AVAssetResourceLoaderDelegate 在 AVPlayer 打开资源时
        // 惰性解析为真实音频直链（对等安卓 PlayUri + PlayUrlResolver + ResolvingDataSource）
        let uri = PlayUri.build(src: currentAlbum?.source ?? "tingyou",
                                albumId: currentAlbum?.albumId ?? 0,
                                chapterIdx: ch.index)
        guard let url = URL(string: uri) else { return }
        // 预缓存命中直接走本地文件，不经过占位 URI / resourceLoader——
        // 换章时无需重新解析签名直链，也无 CDN 抖动窗口。
        let cachedFile = ChapterAudioCache.shared.cachedFileURL(forKey: uri)
        let asset = AVURLAsset(url: cachedFile ?? url)
        if cachedFile == nil {
            asset.resourceLoader.setDelegate(self, queue: .global(qos: .userInitiated))
        }
        let item = AVPlayerItem(asset: asset)
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .readyToPlay {
                // build 36 返修（r4 · 崩溃面加固）：流式/异常资源在 readyToPlay 瞬间
                // duration 可为 indefinite（seconds = NaN）——与周期观察器同口径先验
                // finite 再转换；Int64(NaN) 是进程击杀级致命转换错误。
                let durSec = item.duration.seconds
                self?.durationMs = durSec.isFinite ? Int64(durSec * 1000) : 0
                self?.updateNowPlaying()
                // build 45 · CI 第一轮（反馈 2a/2b）：就绪即清中间态 + 撤看门狗
                self?.playbackWatchdog?.cancel()
                self?.playbackWatchdog = nil
                self?.isChapterLoading = false
                // build 27（倍速加固）：条目替换后 AVFoundation 将 rate 归零——
                // 新条目就绪时按当前 speed 与播放态重放（暂停态不起播）。
                self?.applyRate()
            } else if item.status == .failed {
                // v2.1.7 · 付费章节优先：loader catch 已识别 PaidError 并置人话提示，
                // 此处直接消费专用槽返回，不让 AVPlayer 的 -11800 诊断（含通用
                // 「B站取证」标签）覆盖。清理看门狗与 loading 中间态后退出。
                if let paidNotice = self?.takePaidErrorNotice() {
                    self?.playbackWatchdog?.cancel()
                    self?.playbackWatchdog = nil
                    self?.isChapterLoading = false
                    Task { @MainActor [weak self] in
                        self?.playbackError = paidNotice
                    }
                    return
                }
                // v1.4.3 · P0（取证 D）：此前 .failed 完全静默——点章失败用户无感知。
                // 现透出人话错误（URLError 常见项映射 + ting59 站点失效特化文案），
                // Task { @MainActor } 包裹（观察回调线程不定，UI 状态须主线程更新）。
                // build 45 · 反馈 1a（错误透传）：B站 Cannot Open 三轮未解的根因之一
                // 是错误被 AVFoundation 吞成黑盒——item.error 只剩「Cannot Open」级
                // 描述，取流层（ProxyStreamSessionDelegate）/解析层（loader catch）
                // 的原始失败（HTTP 状态/OSStatus/NSURLError 原文）全部丢失。此处把
                // loader 层记录槽原文拼进 playbackError：格式「人话 + [诊断] 阶段原文」，
                // 用户截图即可直接定位坏在哪一层（resolve 解析 / play 取流）。
                self?.playbackWatchdog?.cancel()
                self?.playbackWatchdog = nil
                self?.isChapterLoading = false
                // build 49 · 问题 1（TLS/网络错误未走镜像重试）：b48 的镜像
                // 重试链只在 watchdog「取流停滞」形态触发；TLS 握手失败
                //（NSURLErrorDomain -1200，真机《超清〈水-浒-传〉全86集》
                // upos-sz-mirrorcos 取证）等网络层立即失败走本分支直接报了
                // 终局错——「大部分节点正常、个别节点 TLS 失败即终局」。
                // 修复：可重试网络错误与 watchdog 停滞共用同一 mirrorCandidates
                // 链与 mirrorAttempts 计数（总预算 mirrorRetryLimit 次），有候选
                // 即 storeResolved 重定向 + loadCurrentChapter(keepMirrorChain:)
                // 重建条目（与 watchdog 切换同机制——同一 loadingRequest 只能
                // finishLoading 一次，不能在原请求上换 URL）；链耗尽才报错，
                // 诊断标注「网络错误 → 已换镜像 N 次仍失败」。
                // 4xx/5xx（服务器拒绝，含 412 风控）不属网络层错误——分类
                // 函数只认 NSURLErrorDomain 可重试码集，HTTP 状态透传维持
                // 现行为不盲换。item === player.currentItem：仅当前条目的失败
                // 才触发重试（切章拆旧条目的迟到 .failed 不重试；-999 取消
                // 态在分类函数里排除）。
                // build 58 · 修复 2：**失败即淘汰缓存**——本条目失败说明这条直链
                // 已不可用（锁屏长听后过期 403 / CDN 拒绝 / 网络层失败都可能）。
                // 不清缓存的话，用户点「重试」→ resourceLoader 命中同一条坏地址
                // → 再失败，形成「重试永远不过」的死锁（用户只能杀进程重进）。
                // 只在**当前条目**失败时清（切章拆旧条目的迟到 .failed 不清，
                // 与镜像重试同口径）。
                if item === self?.player.currentItem {
                    self?.handleChapterLoadFailure(ownerKey: uri, statusCode: nil, sourceHost: nil)
                }
                var networkMirrorNote: String? = nil
                // build 53 · A3（复检：条件④用例全是文本扫描、非行为级）：
                // 把「这条错误能不能/要不要换镜像」抽成 `mirrorRetryDecision(for:)`，
                // 生产分支与用例**共用同一份实现**——用例真跑分类函数、真出队候选、
                // 真读计数与上限，不再是「源码里有这行字」的字符串扫描。
                if let error = item.error, item === self?.player.currentItem {
                    switch self?.mirrorRetryDecision(for: error) ?? .notRetryable {
                    case .notRetryable:
                        break
                    case .retry(let next, let attempt):
                        let ns = error as NSError
                        let host = URL(string: next)?.host ?? "?"
                        self?.recordLoaderMeta("网络错误 \(ns.domain) \(ns.code) → 自动切换镜像第 \(attempt) 次 → \(host)")
                        // build 58：镜像与主选同批解析——重写条目沿用**同批时刻**，
                        // 不为它伪造「刚解析」的新鲜度（过期镜像照旧会被 TTL 判掉）。
                        self?.storeResolved(key: uri, url: next,
                                            resolvedAtMs: self?.resolvedWindowMs(forKey: uri))
                        // build 56 · P1-A：**不再在此直接重建**——统一走
                        // `rebuildForMirrorRetry()`（无参，生产唯一实现；抑制态
                        // 由产品内部事实源 historyWriteSuppressed 透传，调用方
                        // 无从绕过）。
                        self?.rebuildForMirrorRetry()
                        return
                    case .exhausted(let attempts):
                        networkMirrorNote = Self.networkMirrorNote(forAttempts: attempts)
                    }
                }
                let loaderRecord = self?.takeLoaderFailureRecord()
                // build 45 · 反馈 1a：player 层 NSError 原文（OSStatus domain/code +
                // userInfo）一并透出——AVFoundation 会把取流错误改写成黑盒
                // 「Cannot Open」描述，原文必须在拿到 item.error 的第一现场留存。
                let playerRecord = item.error.map { error -> String in
                    let ns = error as NSError
                    let userInfoText = ns.userInfo
                        .map { "\(String(describing: $0.key))=\(String(describing: $0.value))" }
                        .joined(separator: "; ")
                    return "player · \(ns.domain) \(ns.code)：\(ns.localizedDescription)"
                        + (userInfoText.isEmpty ? "" : " {\(userInfoText)}")
                }
                let message = item.error.map {
                    PlaybackManager.describePlaybackError($0, source: failedSource)
                } ?? "播放失败，请稍后重试"
                var diagnostic = [playerRecord, loaderRecord].compactMap { $0 }
                // v2.2.5：B站取证标记仅用于 B站音源；此前无条件插入导致喜马拉雅/
                // 蜻蜓等音源播放失败时串出「B站取证」误导文案。
                if !diagnostic.isEmpty, failedSource == SourceRegistry.BILI {
                    diagnostic.insert("B站取证：截图反馈此段", at: 0)
                }
                // build 46 · 反馈 1 增强：loader 元信息（HTTP 状态/Content-Type/
                // 域名 + resolve 直链域）一并拼进诊断——失败时直接可见
                //「喂给 AVPlayer 的是什么、从哪个域拿的」。
                if let meta = self?.takeLoaderMetaRecord() {
                    diagnostic.append(meta)
                }
                // build 58 · 修复 4：403 自愈留痕（独立槽，不被装载清槽抹掉）——
                // 让用户/复检一眼分清「过期直链自愈」与「真网络故障」。
                if let heal = self?.takeSelfHealNote() {
                    diagnostic.append(heal)
                }
                // build 49 · 问题 1：可重试网络错误且镜像链耗尽——诊断标注
                // 已换镜像次数（TLS/网络错误 → 已换镜像 N 次仍失败）。
                if let networkMirrorNote {
                    diagnostic.append(networkMirrorNote)
                }
                let fullMessage = message + (diagnostic.isEmpty ? "" : " [诊断] " + diagnostic.joined(separator: " | "))
                Task { @MainActor [weak self] in
                    self?.playbackError = fullMessage
                }
            }
        }
        player.replaceCurrentItem(with: item)
        cachedAudio = cachedFile
        refreshAudioOptions()
        // build 25（对齐安卓 v1.3.0 item 8 applyIntroSkip）：新章起播应用片头跳过秒数；
        // 恢复播放（startPosMs > 0）保留用户上次进度，不被片头跳过覆盖。
        let albumSource = currentAlbum?.source ?? "tingyou"
        let albumId = currentAlbum?.albumId ?? 0
        let startMs = Self.chapterStartMs(startPosMs: startPosMs,
                                           introSec: skipStore.intro(for: albumSource, albumId: albumId))
        if startMs > 0 {
            player.seek(to: CMTime(seconds: Double(startMs) / 1000.0, preferredTimescale: 1000))
        }
        // build 57 · 复检 P2-2：同上——当前位置对齐本次装载落点（含 0），
        // 使镜像重建的「实时位置」只可能是本章位置。进度条也从落点起显示。
        currentPositionMs = startMs
        if autoPlay {
            isPlaying = true
            // build 27：isPlaying 先置位，applyRate 内 guard 通过（条目尚在加载时
            // 由 statusObserver readyToPlay 再重放一次，双保险）
            applyRate()
            listenStartMs = Int64(Date().timeIntervalSince1970 * 1000)
        }
        updateNowPlaying()
        // Bug 2：起播/切章立即落一次历史（记录新章节起点；build 25：含片头跳过后的位置）
        // build 54：静默定位装载不写（silentWrite），避免把 updatedAt 顶成「现在」
        if !silentWrite { recordHistory(force: true, positionMs: startMs) }
        // 增强 5.3：预取下一章直链（提前解析 + AVFoundation 预热），切章零等待
        scheduleNextChapterPrefetch()
        // build 45 · CI 第一轮（反馈 2b）：取流看门狗——20s 未就绪且未报错，
        // 视为取流挂起（缓冲态 AVFoundation 不主动 .failed），按失败透传：
        // 「取流超时」+ [诊断] loader 层原文 + 取证指引（H 判定窗口 30s 内必达）。
        // build 48 · 需求 4（B站取流超时二分 + 镜像重试，真机《择日飞升》
        // 49:38 卡 00:05 · HTTP 206 video/mp4 @ upos-sz-estgcos 取证）：
        // 到点先采样代理层净转发字节，按 streamStallVerdict 二分——
        // ① 数据缓慢到达（增量 ≥ 16KB）：不掐可恢复的缓冲，重挂 20s 延长观察
        //    （诊断留痕「缓慢到达 + 增量」），readyToPlay 到达即自动撤；
        // ② 零字节到达 / 数据中途停滞：真挂起——自动取 backup_url 候选链
        //    下一镜像重建条目（storeResolved 重定向占位 URI 缓存，
        //    loadCurrentChapter 缓存命中直接服务新镜像，进度/记账干净重来），
        //    最多 mirrorRetryLimit 次；镜像耗尽仍停滞才向用户报错，文案按
        //    「零字节到达 / 中途停滞」区分标注。
        let watchdogUri = uri
        let watchdog = DispatchWorkItem { [weak self] in
            self?.handleStreamWatchdogFired(uri: watchdogUri, extended: false)
        }
        playbackWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: watchdog)
    }

    /// build 48 · 需求 4：watchdog 重挂（慢速延长观察轮次共用同一闭包语义）。
    private func scheduleStreamWatchdog(uri: String) {
        let watchdog = DispatchWorkItem { [weak self] in
            self?.handleStreamWatchdogFired(uri: uri, extended: true)
        }
        playbackWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: watchdog)
    }

    /// build 48 · 需求 4：watchdog 到点的统一处理——采样代理层净转发字节，
    /// 按 streamStallVerdict 二分：progressing 延长观察（重挂 20s，readyToPlay
    /// 到达即自动撤）；停滞（零字节 / 中途停滞）先自动切 backup 镜像重建条目
    /// （takeNextMirrorCandidate 原子出队，storeResolved 重定向占位 URI 缓存后
    /// loadCurrentChapter 缓存命中直接服务新镜像——不重走 playurl 解析，同一
    /// 解析结果只会拿到同一主选），链耗尽 / 达上限才报错，文案区分两种停滞
    /// 形态并标注已切镜像次数。extended=true 仅诊断文案区分首轮 / 延长轮。
    private func handleStreamWatchdogFired(uri: String, extended: Bool) {
        guard playbackError == nil else { return }
        let forwarded = proxyStreamDelegate?.totalForwardedBytes ?? 0
        let verdict = Self.streamStallVerdict(previousBytes: watchdogByteBaseline,
                                              currentBytes: forwarded)
        let shapeText: String
        switch verdict {
        case .progressing(let delta):
            watchdogByteBaseline = forwarded
            watchdogExtensions += 1
            recordLoaderMeta("watchdog · 数据缓慢到达（20s 增量 \(delta) 字节，累计 \(forwarded)），延长观察第 \(watchdogExtensions) 轮")
            scheduleStreamWatchdog(uri: uri)
            return
        case .stalledNoData:
            shapeText = "零字节到达"
        case .stalledAfterData(let bytes):
            shapeText = "数据中途停滞（先到达 \(bytes) 字节后停止）"
        }
        // 真挂起：优先自动切镜像（至少 1 次），链耗尽才报错。
        if let next = takeNextMirrorCandidate() {
            let host = URL(string: next)?.host ?? "?"
            recordLoaderMeta("watchdog · \(extended ? "延长观察后" : "")\(shapeText)，自动切换镜像第 \(currentMirrorAttempts()) 次 → \(host)")
            storeResolved(key: uri, url: next, resolvedAtMs: resolvedWindowMs(forKey: uri))
            // build 56 · P1-A：与 statusObserver 网络错误分支**同一份实现**
            //（抑制态由产品内部事实源透传，不在此重复判断）。
            rebuildForMirrorRetry()
            return
        }
        let attempts = currentMirrorAttempts()
        let attemptsText = attempts > 0
            ? "，已自动换镜像 \(attempts) 次仍无进展"
            : "，无可用 backup 镜像"
        let windowText = extended
            ? "慢速延长观察后仍\(shapeText)（累计观察 \(20 * (watchdogExtensions + 1)) 秒无就绪"
            : "20 秒观察窗内\(shapeText)"
        let loaderRecord = takeLoaderFailureRecord()
        var diagnostic = [
            "取流超时 · \(windowText)（缓冲挂起，AVFoundation 未报 .failed\(attemptsText)）",
        ]
        if let loaderRecord { diagnostic.append(loaderRecord) }
        if let meta = takeLoaderMetaRecord() { diagnostic.append(meta) }
        // v2.2.5：同 statusObserver 分支，B站取证标记限定 B站音源。
        if currentAlbum?.source == SourceRegistry.BILI {
            diagnostic.insert("B站取证：截图反馈此段", at: 0)
        }
        let fullMessage = "加载超时，请重试 [诊断] " + diagnostic.joined(separator: " | ")
        playbackWatchdog = nil
        Task { @MainActor [weak self] in
            self?.isChapterLoading = false
            self?.playbackError = fullMessage
        }
    }

    /// build 48 · 需求 4：取下一镜像候选（nil = 链耗尽或达 mirrorRetryLimit）。
    /// mirrorLock 内完成「取出即出队 + 计数递增」，watchdog 调用侧原子。
    private func takeNextMirrorCandidate() -> String? {
        mirrorLock.lock()
        defer { mirrorLock.unlock() }
        guard mirrorAttempts < Self.mirrorRetryLimit, !mirrorCandidates.isEmpty else {
            return nil
        }
        mirrorAttempts += 1
        return mirrorCandidates.removeFirst()
    }

    /// build 56 · P1-A（复检）：**镜像重试的唯一重建入口**——网络错误分支
    /// （statusObserver `.failed` → `.retry`）与流式看门狗切镜像分支共用这一份实现，
    /// 行为级用例也驱动同一份实现（而不是用例里复制一份调用逻辑）。
    ///
    /// 为什么要收口成一个函数：b55 的两个调用点各自写
    /// `loadCurrentChapter(autoPlay: true, keepMirrorChain: true)`（**不传 silentWrite**），
    /// 于是走 `else if autoPlay || !keepMirrorChain` 直接 `releaseHistorySuppression()` +
    /// 末尾落历史 → 静默装载后只要触发一次换镜像，闸门就被绕过（写历史覆盖用户
    /// 真实续播位置，与 b54 P1-2 同一失败模式）。抑制态改由**产品内部唯一事实源**
    /// `historyWriteSuppressed` 在此处透传：调用方**无从**传入错误值，也就不存在
    /// 「某个调用点漏传」的通道——修的是缺陷的**可复发形态**，不只是当下两处。
    ///
    /// 语义：抑制期（静默装载、用户尚未真正收听）的重建 = 同一装载过程的内部换源，
    /// **不解除抑制、不落历史**；非抑制态（真实收听中的换镜像）照非静默装载写历史，
    /// 用户可观察行为不变。
    ///
    /// 线程：statusObserver 是 KVO 回调（线程不定），看门狗跑在主队列。`loadCurrentChapter`
    /// 触达 `@Observable` 状态与 AVPlayer，必须主线程执行；已在主线程则同步执行
    /// （保持原「分支后立即 return、看门狗不再走链路耗尽文案」的时序），否则切主队列。
    func rebuildForMirrorRetry() {
        let rebuild = { [weak self] in
            guard let self else { return }
            // build 57 · 复检 P2-2：重建保留播放位置，但位置来源按抑制态分——
            // 抑制态沿用本次装载的目标历史位置（applyPlan 语义不变），
            // 非抑制态用实时位置续播（不再退回章首）。判定收在纯函数里，
            // 生产与用例共用同一份实现。
            let resumeMs = Self.mirrorRebuildStartMs(
                suppressed: self.historyWriteSuppressed,
                livePositionMs: self.currentPositionMs,
                launchStartPosMs: self.launchStartPosMs)
            self.loadCurrentChapter(startPosMs: resumeMs, autoPlay: true, keepMirrorChain: true,
                                    silentWrite: self.historyWriteSuppressed)
        }
        if Thread.isMainThread {
            rebuild()
        } else {
            DispatchQueue.main.async(execute: rebuild)
        }
    }

    // MARK: - build 53 · A3：网络错误 → 镜像重试的**单一决策点**（生产与用例共用）

    /// 一次 `.failed` 之后要做什么。抽成枚举是为了让用例能断言「行为」而不是
    /// 「源码里有某行字符串」——复检明确指出 b49/b52 的
    /// `testTLSFailureWiredIntoMirrorRetryChain` 15 条断言全是文本扫描。
    enum MirrorRetryDecision: Equatable {
        /// 不属可重试网络错误（4xx/5xx、取消、黑盒错误）→ 直接报错，不换镜像
        case notRetryable
        /// 换下一个候选：`next` 为要 redirect 的直链，`attempt` 为第几次切换（1 基）
        case retry(next: String, attempt: Int)
        /// 可重试但没有候选了 / 次数用尽：`attempts` 为本轮已换次数（0 = 无可用 backup）
        case exhausted(attempts: Int)
    }

    /// 生产 `.failed` 分支的唯一判据。`item === player.currentItem` 的守卫留在调用点
    /// （它与"这条错误怎么处理"无关，是"这条失败还算不算当前条目"）。
    func mirrorRetryDecision(for error: Error) -> MirrorRetryDecision {
        guard Self.isMirrorRetryableNetworkError(error) else { return .notRetryable }
        if let next = takeNextMirrorCandidate() {
            return .retry(next: next, attempt: currentMirrorAttempts())
        }
        return .exhausted(attempts: currentMirrorAttempts())
    }

    /// 链耗尽时的诊断文案（唯一事实源，界面与用例共用）。
    static func networkMirrorNote(forAttempts attempts: Int) -> String {
        attempts > 0 ? "网络错误 → 已换镜像 \(attempts) 次仍失败" : "网络错误 → 无可用 backup 镜像"
    }

    /// 测试接缝：供用例直接装一条镜像链（生产路径由 `storeMirrorChain` 在 resolve 后写入）。
    func setMirrorChainForTesting(_ candidates: [String]) {
        storeMirrorChain(candidates)
    }

    /// 测试接缝：本轮已切换次数。
    var mirrorAttemptsForTesting: Int { currentMirrorAttempts() }

    /// build 58 · 修复 3 测试接缝：当前镜像链剩余候选条数（缓存命中补链的判据）。
    var mirrorCandidatesCountForTesting: Int {
        mirrorLock.lock()
        defer { mirrorLock.unlock() }
        return mirrorCandidates.count
    }

    /// build 58 测试接缝：直接写入一条解析缓存（含解析时刻与剩余候选镜像），
    /// 使「过期判定 / 补链 / 失败淘汰」三条用例能驱动**生产同一份**读取实现
    ///（`prepareCachedServe`），而不是用例里复制一份缓存语义。
    func seedResolvedCacheForTesting(key: String, url: String,
                                     mirrors: [String]? = nil,
                                     resolvedAtMs: Int64? = nil) {
        storeResolved(key: key, url: url, mirrors: mirrors, resolvedAtMs: resolvedAtMs)
    }

    /// build 48 · 需求 4：当前已自动切换的镜像次数（诊断文案用）。
    private func currentMirrorAttempts() -> Int {
        mirrorLock.lock()
        defer { mirrorLock.unlock() }
        return mirrorAttempts
    }

    /// build 48 · 需求 4：resolve 完成时存档镜像候选链（主选已在服务，
    /// 存剩余备选）并清零切换计数。
    private func storeMirrorChain(_ candidates: [String]) {
        mirrorLock.lock()
        defer { mirrorLock.unlock() }
        mirrorCandidates = candidates
        mirrorAttempts = 0
    }

    // MARK: - AVAssetResourceLoaderDelegate（P0-1 真实解析）

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let url = loadingRequest.request.url,
              url.scheme == "tingyou-chapter",
              let parsed = PlayUri.parse(url.absoluteString) else {
            return false // 非本 scheme 的请求不拦截
        }
        // 增强 5.3：预取命中 → 直接服务，省一次网络解析（切章零等待）。
        // v1.4.3 · P0：命中后不总是 redirect——按直链域名分流（代理 / redirect），
        // B站 CDN 必须代理（裸请求 403，见 ProxiedCdnHosts 注释）。
        // build 58 · 修复 1：命中前先判时效——B站签名直链超阈值即视为过期，
        // `resolvedPlayUrl` 返回 nil 并清除条目，落到下面的现解析分支。
        // build 58 · 修复 3：命中时补装镜像链（原先命中即服务、跳过
        // storeMirrorChain，切章失败无镜像可换）。
        if let cached = prepareCachedServe(forKey: url.absoluteString) {
            return serveResolved(LoadingRequestBox(request: loadingRequest), playUrl: cached,
                                 ownerKey: url.absoluteString)
        }
        loaderLock.lock()
        let seq = loaderTaskSeq
        loaderTaskSeq += 1
        loaderLock.unlock()
        // Swift 6 并发装箱：AVAssetResourceLoadingRequest 非 Sendable，
        // 显式声明跨隔离域传递（finishLoading 允许任意线程调用，AVFoundation 线程安全）
        let box = LoadingRequestBox(request: loadingRequest)
        let cacheKey = url.absoluteString
        let task = Task { [weak self] in
            do {
                guard let repository = self?.playbackRepository else {
                    box.request.finishLoading(with: URLError(.unsupportedURL))
                    return
                }
                // build 48 · 需求 4：resolve 走候选链接口——主选（首位）照旧
                // 入缓存服务，剩余 backup 镜像存档（storeMirrorChain）供
                // watchdog 零数据超时自动切换；非 B站源恒为单元素链，行为不变。
                let playUrls = try await repository.getPlayUrlCandidates(
                    src: parsed.src, albumId: parsed.albumId, chapterIdx: parsed.chapterIdx,
                    detailPath: self?.currentAlbum?.detailPath)
                guard let playUrl = playUrls.first, !playUrl.isEmpty else {
                    throw URLError(.badServerResponse)
                }
                // 解析结果顺手入缓存（同一章 seek/重开不再重复解析）
                // build 58 · 修复 3：剩余候选镜像**随条目一起入缓存**——缓存命中
                // 时（`restoreMirrorChainFromCache`）才装得出镜像链。此前只存直链，
                // 命中路径无链可补。
                self?.storeResolved(key: cacheKey, url: playUrl,
                                    mirrors: Array(playUrls.dropFirst()))
                self?.storeMirrorChain(Array(playUrls.dropFirst()))
                // build 46 · 反馈 1 增强：resolve 出的直链域名入元信息槽——
                // 失败诊断可见「resolve 到了哪个域」（cn-sh-cc-*/upos-*/akamaized）。
                if let host = URL(string: playUrl)?.host {
                    self?.recordLoaderMeta("resolve · 直链域名 \(host)")
                }
                guard let resolvedSelf = self else { return }
                // v1.4.3 · P0：解析完成同样按域名分流服务
                if !resolvedSelf.serveResolved(box, playUrl: playUrl, ownerKey: cacheKey) {
                    box.request.finishLoading(with: URLError(.badURL))
                }
            } catch let paid as QingtingAdapter.PaidError {
                // v2.1.7 · 付费章节提示修正：PaidError 不交给 AVPlayer——它会被
                // 改写为 AVFoundationErrorDomain -11800，用户看到误导性「播放失败」
                // 而非「请在蜻蜓FM App 内收听」。直接置人话提示，并记录专用槽供
                // statusObserver 优先消费；cancelled 结束 loadingRequest 避免二次报错。
                let notice = paid.localizedDescription
                self?.recordPaidError(notice)
                Task { @MainActor [weak self] in
                    self?.playbackError = notice
                }
                box.request.finishLoading(with: URLError(.cancelled))
            } catch let paid as XimalayaAdapter.PaidError {
                // v2.2.7 · 喜马付费提示修正：此前只特判蜻蜓 PaidError，喜马的
                // XimalayaAdapter.PaidError 掉进通用 catch 被 AVPlayer 改写成
                // -11800「Operation could not be completed」——即用户截图所见。
                // 与蜻蜓同源处理：直接置人话提示，不交给 AVPlayer。
                let notice = paid.localizedDescription
                self?.recordPaidError(notice)
                Task { @MainActor [weak self] in
                    self?.playbackError = notice
                }
                box.request.finishLoading(with: URLError(.cancelled))
            } catch let gw as GatewayError {
                // v2.2.7 · 网关授权错误（无授权码/已过期）同样不能交给 AVPlayer，
                // 否则也被改写成 -11800。透传人话，引导去建议反馈重新粘贴授权码。
                let notice = gw.localizedDescription
                self?.recordPaidError(notice)
                Task { @MainActor [weak self] in
                    self?.playbackError = notice
                }
                box.request.finishLoading(with: URLError(.cancelled))
            } catch {
                // build 45 · 反馈 1a（错误透传）：resolve 阶段失败原文先入记录槽
                //（HTTP 状态/NSURLError 原文 + 阶段标记），供 statusObserver .failed
                // 组合输出——否则 AVFoundation 会把它吞成黑盒 Cannot Open。
                let ns = error as NSError
                self?.recordLoaderFailure("resolve · 解析失败 \(ns.domain) \(ns.code)：\(ns.localizedDescription)")
                box.request.finishLoading(with: error)
            }
            self?.removeLoaderTask(seq)
        }
        loaderLock.lock()
        loaderTasks[seq] = task
        loaderLock.unlock()
        return true // 已异步接管，等待 finishLoading
    }

    /// v1.4.3 · P0（取证 A）：按直链域名分流服务 AVFoundation——
    /// - B站 CDN 域（ProxiedCdnHosts）：代理取流（带 Referer/UA 由 proxySession 请求，
    ///   响应数据喂给 loadingRequest；AVPlayer 自行请求必 403，不能 redirect）；
    /// - 其余源：维持既有 redirect 语义（build 29 起线上验证可行，不动）。
    /// 返回 false 仅当直链 URL 不合法（调用方兜底 finishLoading）。
    @discardableResult
    private func serveResolved(_ box: LoadingRequestBox, playUrl: String, ownerKey: String) -> Bool {
        guard let redirectURL = URL(string: playUrl) else { return false }
        guard let host = redirectURL.host, ProxiedCdnHosts.needsProxy(host) else {
            // 非代理域：原 redirect 语义（AVPlayer 自行取流）
            box.request.redirect = URLRequest(url: redirectURL)
            box.request.response = HTTPURLResponse(
                url: redirectURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
            box.request.finishLoading()
            return true
        }
        // 代理域：接管数据流（loaderTasks 复用既有取消管理）
        loaderLock.lock()
        let seq = loaderTaskSeq
        loaderTaskSeq += 1
        loaderLock.unlock()
        let task = Task { [weak self] in
            await self?.proxyMedia(box: box, url: redirectURL, ownerKey: ownerKey)
            self?.removeLoaderTask(seq)
        }
        loaderLock.lock()
        loaderTasks[seq] = task
        loaderLock.unlock()
        return true
    }

    /// v1.4.3 · P0（取证 A）：代理取流——用 proxySession（Referer/UA + 证书固定）
    /// 请求直链，喂给 AVAssetResourceLoadingRequest。支持 Range（AVFoundation
    /// 对自定义 scheme 资源会发分段请求：信息请求 + 多段数据请求，每次各自走本代理）。
    /// build 33 · P0-2：转发由逐字节 for-await 改为 dataTask + delegate 按块回调
    /// （ProxyStreamSessionDelegate 直接把网络读取块 respond 给 AVFoundation），
    /// 消除每字节一次的异步挂起开销——真机上 build 32 表现为长时间缓冲不播。
    /// Range 拼装、元信息回填、取消检查（loadingRequest.isCancelled / 外层 Task
    /// 取消经 withTaskCancellationHandler 连带取消网络任务）、证书固定口径全部不变。
    /// build 36 · 反馈 2（B 站播放 cannot open）：bilivideo.com 音频 CDN 强制校验
    /// Referer——裸请求/仅 Cookie 均 403，仅加 `Referer: https://www.bilibili.com`
    /// 即 206（沙箱分离实验实测）。proxySession 虽有 session 级 httpAdditionalHeaders，
    /// 但真机证据显示 session 级头未可靠生效，故对代理 CDN 域出站请求**请求级**
    /// 逐请求 setValue 双保险：Referer + 与 BiliAdapter 一致的 User-Agent。
    /// 仅对 B 站代理域（ProxiedCdnHosts，本函数只服务这些域）注入，其余域头保持原样。
    /// 纯静态函数，供单测直接构造 URLRequest 校验头注入逻辑。
    static func applyBiliCdnHeaders(to req: inout URLRequest, url: URL) {
        guard let host = url.host, ProxiedCdnHosts.needsProxy(host) else { return }
        req.setValue(BiliAdapter.REFERER, forHTTPHeaderField: "Referer")
        req.setValue(BiliAdapter.USER_AGENT, forHTTPHeaderField: "User-Agent")
    }

    /// build 47 · 真机取证闭环（B站 octet-stream 修复）：B站 CDN 镜像节点对
    /// DASH 音轨回 Content-Type: application/octet-stream（真机 2026-10-28
    /// 证据：play · HTTP 206 application/octet-stream @ upos-sz-mirrorbd.
    /// bilivideo.com），AVPlayer 的 contentInformationRequest 拿到 octet-stream
    /// 按不支持格式拒收 → -12847；沙箱出口拿到的是 video/mp4（云端绿真机红
    /// 的分水岭，沙箱无法复现该形态）。本函数对代理流的原始 MIME 做 B站
    /// CDN 域改写：octet-stream 时按 URL 路径线索映射（.m4s/.m4a → audio/mp4，
    /// .mp4 → video/mp4）；非 B站代理域、非 octet-stream 一律原样返回不越权
    /// 重写。无路径线索时返回原值，由首块数据 ftyp 嗅探兜底
    /// （sniffedBiliMp4Mime，ProxyStreamSessionDelegate.didReceive data）。
    /// 纯静态函数，供单测直接校验改写逻辑（BiliContentTypeRewriteTests）。
    static func rewrittenBiliContentType(originalMime: String?, url: URL?) -> String? {
        guard let original = originalMime,
              original.lowercased() == "application/octet-stream" else { return originalMime }
        guard let url, let host = url.host, ProxiedCdnHosts.needsProxy(host) else { return originalMime }
        let path = url.path.lowercased()
        if path.contains(".m4s") || path.contains(".m4a") { return "audio/mp4" }
        if path.contains(".mp4") { return "video/mp4" }
        return originalMime
    }

    /// build 47 · Content-Type 嗅探兜底：响应期无路径线索的 B站 octet-stream 流，
    /// 首个覆盖流内偏移 4..<8 的数据块若为「ftyp」盒标签即判 fMP4 → audio/mp4
    /// （本 App 仅代理 B站 DASH 音轨，音轨分段一律 audio/mp4）。streamOffset
    /// 为本块首字节的流内偏移（206 按 Content-Range 对齐后），块起点已越过
    /// ftyp 位置（如 moov 段请求自 36 起）则不再嗅探。纯静态函数，供单测
    /// 直接构造 Data 校验嗅探逻辑。
    static func sniffedBiliMp4Mime(data: Data, streamOffset: Int64) -> String? {
        guard streamOffset >= 0, streamOffset <= 4 else { return nil }
        let start = Int(4 - streamOffset)
        guard data.count >= start + 4 else { return nil }
        return data.subdata(in: start..<(start + 4)) == Data("ftyp".utf8) ? "audio/mp4" : nil
    }

    // MARK: - build 48 · 需求 4：watchdog 超时形态判定（纯静态，单测直调）

    /// watchdog 观察窗内视为「有实质进度」的最小转发增量——低于该值说明
    /// 这 20s 内数据实质未前进（≤16KB/20s ≈ 800B/s，该速率下长音频
    /// 《择日飞升》49:38 的初始缓冲永远就绪不了），按挂起处理；
    /// ≥ 该值说明数据在缓慢到达，延长观察（AVFoundation 拿到数据终会
    /// readyToPlay，主动掐掉反而误伤可恢复的缓冲）。16KB ≈ fMP4 init
    /// segment（ftyp+moov）量级——拿到它条目才有就绪的可能。
    static let streamProgressFloorBytes: Int64 = 16 * 1024

    /// 镜像自动重试上限（主选之外最多再试 3 个 backup 镜像；B站 playurl
    /// backup_url 通常 2~3 条，覆盖全部链的同时防异常长链拖播放）。
    static let mirrorRetryLimit = 3

    /// watchdog 到点采样的超时形态判定。纯静态函数（PlaybackManagerTests
    /// 直调），判据与文案口径：
    /// - `progressing`：本观察窗增量 ≥ streamProgressFloorBytes——数据在
    ///   缓慢到达，**不报错不切镜像**，重挂 watchdog 延长观察；
    /// - `stalledNoData`：累计转发为零——「20 秒内零字节到达」真挂起
    ///   （镜像节点死/极慢），首选切 backup_url 镜像重试；
    /// - `stalledAfterData`：先到达部分数据后停滞——「数据中途停滞」，
    ///   同样切镜像（对条目就绪而言停滞与零数据等价，仅诊断文案区分）。
    enum StreamStallVerdict: Equatable {
        case progressing(deltaBytes: Int64)
        case stalledNoData
        case stalledAfterData(forwardedBytes: Int64)
    }

    static func streamStallVerdict(previousBytes: Int64, currentBytes: Int64) -> StreamStallVerdict {
        if currentBytes - previousBytes >= streamProgressFloorBytes {
            return .progressing(deltaBytes: currentBytes - previousBytes)
        }
        return currentBytes <= 0 ? .stalledNoData : .stalledAfterData(forwardedBytes: currentBytes)
    }

    // MARK: - build 49 · 问题 1：网络层错误的镜像重试判定（纯静态，单测直调）

    /// 网络层「换节点大概率可恢复」错误族——TLS 握手失败 / 证书错误 /
    /// SecureTransport 遗留 TLS 族 / DNS 解析 / 连接超时 / 连接失败与重置 /
    /// 资源不可达。真机取证（b49《超清〈水-浒-传〉全86集》）：主选
    /// upos-sz-mirrorcos 节点 NSURLErrorDomain -1200（A TLS error caused
    /// the secure connection to fail）秒败，同书其他镜像节点正常——个别
    /// CDN 节点的 TLS 层故障换镜像即可绕开，b48 只覆盖了 watchdog 停滞
    /// 形态，这类立即失败直接报了终局错误。
    ///
    /// 明确排除（返回 false）：
    /// - -999 cancelled：切章/停止播放拆旧条目的**正常**取消形态，重试会
    ///   和正常拆装流程打架；
    /// - -1009 断网：换镜像无用（所有节点都到不了）；
    /// - -1000/-1002 URL 畸形：程序错误，换节点不解决；
    /// - -1011 badServerResponse 与一切 4xx/5xx：服务器拒绝类。代理层对
    ///   HTTP 状态码是透传记录（412 风控等维持现行为），不以
    ///   NSURLErrorDomain 形态出现在 item.error——本函数只认
    ///   NSURLErrorDomain，非该 domain（含 AVFoundation 黑盒错误）一律
    ///   不重试，即「4xx/5xx 不盲换镜像」的结构性保证。
    static func isMirrorRetryableNetworkError(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        switch ns.code {
        // build 52（#140 复检外新发现，P0）：这两段原先写成 `-1200 ... -1213`
        // 与 `-9800 ... -9808`——下界大于上界，ClosedRange 构造即触发
        // 「Range requires lowerBound <= upperBound」运行期 trap。
        // 后果有二：①真机 B站播放命中任一网络错误时进程直接崩（不是走镜像重试）；
        // ②build 49 的 testMirrorRetryableNetworkErrorClassification 一调用就
        // 0.000s 崩溃且无断言消息——这正是「三次 attempt 本用例 0.000s 崩溃」的真因，
        // 与用例体无关，因此被误判成「用例体问题」而整体注释掉。
        // 数值顺序：码值越负越小，区间必须写成 `小 ... 大`。
        case -1213 ... -1200,   // TLS / 证书族（-1200 secureConnectionFailed … -1213）
             -9808 ... -9800,   // SecureTransport 遗留 TLS 族
             -1001,             // timedOut 连接超时
             -1003,             // cannotFindHost
             -1004,             // cannotConnectToHost
             -1005,             // networkConnectionLost 连接重置
             -1006,             // dnsLookupFailed
             -1008:             // resourceUnavailable
            return true
        default:
            return false
        }
    }

    private func proxyMedia(box: LoadingRequestBox, url: URL, ownerKey: String) async {
        let request = box.request
        var req = URLRequest(url: url)
        // 按本 loadingRequest 的数据区间组装 Range（requestsAllDataToEndOfResource = 开区间）
        if let dataRequest = request.dataRequest {
            if dataRequest.requestsAllDataToEndOfResource {
                req.setValue("bytes=\(dataRequest.requestedOffset)-", forHTTPHeaderField: "Range")
            } else {
                let end = dataRequest.requestedOffset + Int64(dataRequest.requestedLength) - 1
                req.setValue("bytes=\(dataRequest.requestedOffset)-\(max(end, dataRequest.requestedOffset))",
                             forHTTPHeaderField: "Range")
            }
        }
        Self.applyBiliCdnHeaders(to: &req, url: url)
        let task = proxySession.dataTask(with: req)
        proxyStreamDelegate.attach(request, to: task, ownerKey: ownerKey)
        // 挂起至网络任务完成；外层 loader Task 被取消（切章/停止播放）时连带取消网络任务。
        // resume 放进 operation 块：确保取消 handler 先于网络启动装好（resume 在 handler
        // 挂载前调用会有取消竞态），且 dataTask 不 resume 不发请求。
        await withTaskCancellationHandler {
            task.resume()
            await proxyStreamDelegate.awaitCompletion(of: task)
        } onCancel: {
            task.cancel()
        }
    }

    /// build 19 P2-2：loaderTasks 字典的并发访问统一经锁收口。
    private func removeLoaderTask(_ seq: Int) {
        loaderLock.lock()
        defer { loaderLock.unlock() }
        loaderTasks.removeValue(forKey: seq)
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        // AVPlayer 取消等待：不中断已发起的解析任务（结果幂等，finishLoading 后无效调用安全）
    }

    /// 章节列表页直接跳章（PlayerScreen 的 ChapterListSheet 接线）
    func playChapter(at index: Int) {
        guard index >= 0, index < currentChapters.count else { return }
        pause()
        currentChapterIdx = index
        loadCurrentChapter(autoPlay: true)
    }

    /// v1.4.3 · P0（取证 D）：播放失败重试——重走当前章加载（清错误后重建
    /// AVPlayerItem，解析缓存若在则直接分流服务）。PlayerScreen 提示区接线。
    func retryCurrentChapter() {
        guard currentChapters.indices.contains(currentChapterIdx) else { return }
        loadCurrentChapter(autoPlay: true)
    }

    /// v1.4.3 · P0（取证 D）：播放失败人话文案——URLError 常见项映射；
    /// ting59 特化：非客户端网络错误的失败按站点侧源失效提示（取证 B 实测：
    /// xmcdn 直链已全组合 403/404，带 Referer+cookie 的"正确"请求同样被拒，
    /// 站点自身网页播放器裸用同一 URL，非 App 可修，如实告知换源）。
    static func describePlaybackError(_ error: Error, source: String) -> String {
        // v2.2.7：网关授权错误透传——无授权码/授权码过期直接显示人话，
        // 不再被吞成笼统「播放失败」（用户需要知道去「建议反馈」重新粘贴授权码）。
        if let gw = error as? GatewayError {
            return gw.localizedDescription
        }
        let isClientNetworkIssue: (URLError) -> Bool = { ue in
            switch ue.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .cancelled:
                return true
            default:
                return false
            }
        }
        // build 38：SourceRegistry.TING59 常量已删（音源下架），存量书 kind
        // 兼容保留人话报错——指引换源收听。
        if source == "ting59", let ue = error as? URLError, isClientNetworkIssue(ue) {
            return "网络连接异常，请检查网络后重试"
        }
        if source == "ting59" {
            return "59听书网音频源当前不可用（站点侧变更，2026-10-24 实测其音频直链已被 CDN 全面拒绝），请换用其他音源收听本书"
        }
        // v2.0.2 · 悦听（ytysxs）重新接入后，本兜底仅处理「站点侧暂不可用」的失败：
        // 验证拦截 / 章节为空 / 直链失效等由适配器抛 YtysxsUnavailableError 或 URLError，
        // 统一给可理解的降级提示（不阻断存量书架 book，引导重试或换源）。
        if source == "ytysxs" {
            return "悦听音源暂时不可用（站点验证或网络原因），请稍后重试或切换其他音源"
        }
        if let ue = error as? URLError {
            switch ue.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "网络连接不可用，请检查网络后重试"
            case .timedOut:
                return "连接音频服务器超时，请稍后重试"
            case .badServerResponse:
                return "音频服务器响应异常，请稍后重试"
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return "无法连接音频服务器，请稍后重试"
            default:
                return "播放失败，请稍后重试"
            }
        }
        return "播放失败，请稍后重试（\(error.localizedDescription)）"
    }

    func play() {
        guard !playbackBlocked else { return }
        // v2.4.6：匿名音源使用分布（起播记 source，不上报章节/内容）。
        if let source = currentAlbum?.source, !source.isEmpty {
            UsageTracker.shared.recordSourcePlay(source)
        }
        // build 55 · P1-2（状态机解除点）：用户按下播放即视为「真正开始收听」——
        // 解除静默装载期的写历史抑制（放在 guard 之前：即便条目尚未就绪，收听意图已成立，
        // 之后的暂停 / 退页 / 周期拍都属真实收听，应当落历史）。
        releaseHistorySuppression()
        guard player.currentItem != nil else { return }
        if let lastPause, durationMs > 0 {
            let offset = ListeningLibrary.resume(currentPositionMs, since: lastPause)
            if offset != currentPositionMs { seek(to: offset) }
        }
        lastPause = nil
        isPlaying = true
        // build 27：先置播放态再 applyRate（guard isPlaying 语义要求）
        applyRate()
        listenStartMs = Int64(Date().timeIntervalSince1970 * 1000)
    }

    func pause() {
        if isPlaying { lastPause = Int64(Date().timeIntervalSince1970 * 1000) }
        player.pause()
        isPlaying = false
        settleListeningSession()
        // Bug 2：暂停立即落一次历史（保住最后进度）
        // build 55 · P1-2：不再在此处判 silentWrite——统一由 recordHistory 入口的
        // `historyWriteSuppressed` 闸门收口（静默装载后未真正收听 → 拦住；已收听 → 照写）。
        // 本通道正是 b54 漏掉的三通道之一（复检 3b 第 1549 行）。
        recordHistory(force: true)
    }

    /// build 57 · 复检 P2-1：收听时长结算的**唯一实现**（`pause()` 与 `deinit`
    /// 共用）。顺序不变、口径不变：先 `addSession(elapsed)` 结算，再清零起点；
    /// 起点已置 0（未在收听）时直接返回，不产生 0 时长会话。
    ///
    /// 与 `@ObservationIgnored listenStartMs` 配套：清零不再触碰 observation
    /// registrar，deinit 中的调用因此既保留结算职责、又消除原先注释所指的风险。
    private func settleListeningSession() {
        guard listenStartMs > 0 else { return }
        let elapsed = Int64(Date().timeIntervalSince1970 * 1000) - listenStartMs
        if elapsed > 0 { listeningTimeStore.addSession(elapsed) }
        listenStartMs = 0
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func nextChapter() {
        guard !playbackBlocked else { return }
        guard currentChapterIdx + 1 < currentChapters.count else { return }
        pause()
        currentChapterIdx += 1
        loadCurrentChapter(autoPlay: true)
    }

    func previousChapter() {
        guard !playbackBlocked else { return }
        guard currentChapterIdx > 0 else {
            seek(to: 0)
            return
        }
        pause()
        currentChapterIdx -= 1
        loadCurrentChapter(autoPlay: true)
    }

    func seek(to positionMs: Int64) {
        lastPause = nil
        let clamped = max(0, min(positionMs, durationMs))
        player.seek(to: CMTime(seconds: Double(clamped) / 1000.0, preferredTimescale: 1000))
        currentPositionMs = clamped
        updateNowPlaying()
    }

    func seekRelative(_ deltaMs: Int64) {
        seek(to: currentPositionMs + deltaMs)
    }

    func playBookmark(_ mark: ListeningMark) {
        let matches = currentChapters.indices.filter {
            currentChapters[$0].chapterId == mark.chapter && currentChapters[$0].title == mark.title
        }
        guard matches.count == 1, let n = matches.first else { return }
        pause()
        currentChapterIdx = n
        loadCurrentChapter(startPosMs: mark.position, autoPlay: true)
    }

    private func onChapterFinished() {
        if !historyWriteSuppressed, let album = currentAlbum, currentChapters.indices.contains(currentChapterIdx) {
            ListeningLibrary.shared.finish(currentChapters[currentChapterIdx].chapterId, in: album.listeningKey)
        }
        if sleepConfig.mode == .endOfChapter {
            sleepConfig.chapters -= 1
            if sleepConfig.chapters > 0 && currentChapterIdx + 1 < currentChapters.count {
                nextChapter()
                return
            }
            pause()
            sleepConfig.mode = .off
            return
        }
        // build 21 · 反馈 1：按播放模式决定播完后的动作（决策逻辑抽成纯函数供单测）
        switch Self.chapterFinishedAction(playMode: playMode,
                                          currentIdx: currentChapterIdx,
                                          chapterCount: currentChapters.count) {
        case .advance:
            nextChapter()
        case .stop:
            // 到尾即停（保持章节不动，用户可手动续播）
            isPlaying = false
            // 位置与落库值保持单一来源：章已播完 → 当前位置就是章尾（进度条 100%）。
            if durationMs > 0 { currentPositionMs = durationMs }
            // 播放确实已停止（不是暂停），收听会话在此结算，避免「章末到退出」这段
            // 静默时间继续计入收听时长。
            settleListeningSession()
            // build 57 · 复检 P2-3：章末必须落一次历史。此前只有 `isPlaying = false`，
            // 听完一章就退出时该章末位置不入库，只能靠 1s 周期拍 + 5s 节流兜底
            //（最坏丢约 5 秒），与「主动暂停必落库」语义不一致。
            // 落点 = 章尾 `durationMs`（时长未知时退回实时位置，即上面刚对齐的值）。
            // **必须过 `recordHistory` 入口的静默闸门**：静默装载不会真播放、
            // 理论上不触发 `.stop`；镜像链拆条目、迟到通知等异常路径若误触发，
            // 闸门在这里拦住——不写历史、不顶 `updatedAt`。
            recordHistory(force: true, positionMs: currentPositionMs)
            if !historyWriteSuppressed { advanceBook() }
        case .replayCurrent:
            pause()
            loadCurrentChapter(startPosMs: 0, autoPlay: true)
        case .wrapToFirst:
            pause()
            currentChapterIdx = 0
            loadCurrentChapter(startPosMs: 0, autoPlay: true)
        }
    }

    private func checkOutroSkip() {
        guard let album = currentAlbum else { return }
        let outro = skipStore.outro(for: album.source, albumId: album.albumId)
        // build 25：判定抽成纯函数 shouldSkipOutro（供单测）；
        // 触发切下一章（与自动连播同入口 nextChapter，末章不越界——对齐安卓 seekToNextMediaItem）
        if Self.shouldSkipOutro(positionMs: currentPositionMs, durationMs: durationMs, outroSec: outro) {
            nextChapter()
        }
    }

    /// build 20 必修 4：定点睡眠的目标时刻计算（抽成纯函数供单测）。
    /// minuteOfDay 为当日分钟数（0..1439）；当日时刻未到 → 今天，已到（含恰好等于现在）→ 明天同一时刻。
    /// Asia/Shanghai 与应用其余时区口径一致。
    static func scheduledSleepTarget(minuteOfDay: Int, now: Date = Date(),
                                     timeZone: TimeZone = TimeZone(identifier: "Asia/Shanghai")!) -> Date {
        var cal = Calendar.current
        cal.timeZone = timeZone
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = minuteOfDay / 60
        comps.minute = minuteOfDay % 60
        let today = cal.date(from: comps) ?? now
        if today > now { return today }
        return cal.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
    }

    func applySleepTimer(config: SleepTimerConfig) {
        sleepTimer?.invalidate()
        fadeTimer?.invalidate()
        fadeTimer = nil
        fadeGain = 1.0
        sleepConfig = config
        sleepDeadline = nil
        if config.mode != .off, currentChapters.indices.contains(currentChapterIdx) {
            let chapter = currentChapters[currentChapterIdx]
            sleepStart = ListeningMark(chapter: chapter.chapterId, title: chapter.title, position: currentPositionMs)
            sleepAlbum = currentAlbum?.listeningKey
            UserDefaults.standard.set(try? JSONEncoder().encode(sleepStart), forKey: "sleep_mark")
            UserDefaults.standard.set(sleepAlbum, forKey: "sleep_album")
        }
        // v2.0.10：定时淡出——倒计时/定点模式在到期前 fadeOutSeconds 内线性降音量。
        func scheduleFade(totalSeconds: TimeInterval) {
            guard totalSeconds > Self.fadeOutSeconds else { return }
            let start = totalSeconds - Self.fadeOutSeconds
            fadeTimer = Timer.scheduledTimer(withTimeInterval: start, repeats: false) { [weak self] _ in
                guard let self else { return }
                let steps = 30
                var i = 0
                self.fadeTimer = Timer.scheduledTimer(withTimeInterval: Self.fadeOutSeconds / Double(steps), repeats: true) { [weak self] t in
                    guard let self else { t.invalidate(); return }
                    i += 1
                    self.fadeGain = Self.fadeVolume(elapsed: Double(i) * Self.fadeOutSeconds / Double(steps))
                    if i >= steps { t.invalidate(); self.fadeTimer = nil }
                }
            }
        }
        switch config.mode {
        case .off: break
        case .endOfChapter:
            // 章节播完即停：由章节结束回调处理，无需定时器
            break
        case .countdown:
            let total = TimeInterval(config.minutes * 60)
            sleepDeadline = Date().addingTimeInterval(total)
            scheduleFade(totalSeconds: total)
            sleepTimer = Timer.scheduledTimer(withTimeInterval: total, repeats: false) { [weak self] _ in
                self?.finishSleepTimer()
            }
        case .scheduledTime:
            // build 20 必修 4 + v2.0.10：算出目标时刻（已过则顺延明天），到期前淡出。
            let target = Self.scheduledSleepTarget(minuteOfDay: config.minuteOfDay)
            let total = max(0, target.timeIntervalSinceNow)
            sleepDeadline = Date().addingTimeInterval(total)
            scheduleFade(totalSeconds: total)
            sleepTimer = Timer.scheduledTimer(withTimeInterval: total, repeats: false) { [weak self] _ in
                self?.finishSleepTimer()
            }
        }
    }

    /// v2.0.10：定时结束统一出口——暂停、复位音量与模式。
    private func finishSleepTimer() {
        sleepDeadline = nil
        fadeTimer?.invalidate(); fadeTimer = nil
        fadeGain = 1.0
        pause()
        sleepConfig.mode = .off
    }

    // build 25：原 setSkipSettings(intro:outro:src:albumId:) 无调用方（UI 从未接线），
    // 被 setIntroSkip / setOutroSkip（对齐安卓 VM 命名、按 currentAlbum 定位书）替代后删除。

    // MARK: - Bug 2 历史落库 + 增强 5.3 预取实现

    /// 历史落库：force=true 立即写（起播/切章/暂停）；否则按 ~5s 节流（进度观察器 1s 调用）
    private func recordHistory(force: Bool = false, positionMs: Int64? = nil) {
        // build 55 · P1-2：**唯一闸门**。静默装载后（用户还没真正开始播放）所有自动
        // 落历史通道都在这里被拦下：装载瞬间两点（force:true）、pause()、deinit、
        // 周期观察器、章末自动落库。b54 的 silentWrite 只包住了装载两点，三通道裸奔
        // （复检 3b）。状态机见 `historyWriteSuppressed` 注释。
        guard !historyWriteSuppressed else {
            onSuppressedHistoryWriteForTesting?()
            return
        }
        guard let recorder = historyRecorder, let album = currentAlbum,
              currentChapterIdx >= 0, currentChapterIdx < currentChapters.count else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if !force, now - lastHistoryWriteMs < Self.historyThrottleMs { return }
        lastHistoryWriteMs = now
        let ch = currentChapters[currentChapterIdx]
        let pos = positionMs ?? currentPositionMs
        let dur = durationMs
        // build 19 P1-2：不再直接 spawn 无序 Task，改为入队串行排水（只保留最新）
        enqueueHistory(PendingHistoryWrite(album: album, chapter: ch, positionMs: pos, durationMs: dur,
                                           sessionStartedAt: historySessionStartedAt))
    }

    /// 历史写入入队：待写槽位只保留最新一次（旧章节未落库前被覆盖即丢弃），
    /// 无排水任务时启动一个（同一时刻最多一个排水任务，写入严格串行）。
    private func enqueueHistory(_ write: PendingHistoryWrite) {
        historyLock.lock()
        pendingHistoryWrite = write
        let needDrain = historyDrainTask == nil
        if needDrain {
            historyDrainTask = Task { [weak self] in
                await self?.drainHistoryQueue()
            }
        }
        historyLock.unlock()
    }

    /// 串行排水循环：逐条取最新待写数据落库，取空后自退场。
    private func drainHistoryQueue() async {
        while true {
            historyLock.lock()
            let next = pendingHistoryWrite
            pendingHistoryWrite = nil
            if next == nil {
                historyDrainTask = nil
                historyLock.unlock()
                return
            }
            historyLock.unlock()
            if let recorder = historyRecorder, let w = next {
                await recorder.recordHistory(album: w.album, chapter: w.chapter,
                                             positionMs: w.positionMs, durationMs: w.durationMs,
                                             sessionStartedAt: w.sessionStartedAt)
            }
        }
    }

    /// 测试可观测：历史落库排水是否已空闲（无待写、无在途排水任务）。
    var isHistoryWriteIdle: Bool {
        historyLock.lock()
        defer { historyLock.unlock() }
        return pendingHistoryWrite == nil && historyDrainTask == nil
    }

    /// build 53 · 专项（复检 C1）：历史串行排水的**可独立驱动**接缝。
    ///
    /// 为什么需要它：`testHistoryWriteSerializedLatestChapterWins` 从 b45 起 0.000s
    /// **进程崩溃**（非断言失败，三轮复现、app 进程实例多次更替）。它当时通过
    /// `playQueue` → `play()` 走完整播放机器，把「历史串行」这条纯队列语义与
    /// AVPlayer / AVAudioSession / MPRemoteCommandCenter / 周期观察器的生命周期
    /// 绑死在一起——崩溃一旦落在那半边，这条语义就**永远拿不到守卫**（整进程被杀，
    /// 断言根本不执行）。
    ///
    /// 该接缝只驱动真正的生产代码 `enqueueHistory` → `drainHistoryQueue`（同一份
    /// 实现、同一把锁、同一个单任务排水器），不构建任何 AVFoundation 对象，
    /// 于是「严格串行 + 最新章胜出」可以独立可重复地验证。
    /// 生产路径完全不使用它（`recordHistory` 才是生产入口）。
    func enqueueHistoryForTesting(album: Album, chapter: Chapter,
                                  positionMs: Int64, durationMs: Int64) {
        enqueueHistory(PendingHistoryWrite(album: album, chapter: chapter, positionMs: positionMs,
                                           durationMs: durationMs, sessionStartedAt: historySessionStartedAt))
    }

    /// build 55 · P1-2：落历史**入口**的可独立驱动接缝（周期观察器 / pause / deinit
    /// 三通道共同的入口 `recordHistory`）。
    ///
    /// 为什么需要：周期观察器（`addPeriodicTimeObserver` 每秒一拍，`force: false`
    /// 走 5s 节流）的回调由 AVPlayer 时钟驱动，必须条目 readyToPlay 且在播才回调；
    /// 单测沙箱里 `playbackRepository: nil` 不建播放机器、条目永不 ready，那段闭包
    /// 无法自然触发（伪造 CMTime 也只是打到同一个私有闭包，不是真通道）。三通道走的
    /// 是**同一个**入口与**同一道**闸门，故在此直接驱动该入口即可等价取证。
    /// `force: false` 保持节流语义（闸门在节流**之前**，故抑制期的空跑不会吃掉窗口）。
    /// 生产路径不使用它。
    func recordHistoryForTesting() {
        recordHistory(force: false)
    }

    /// build 57 · 复检 P2-1：收听计时起点的**可独立驱动**接缝。
    ///
    /// 为什么需要：`play()` 在 `guard player.currentItem != nil` 处早退（nil repository
    /// 的单测沙箱里条目恒为 nil），`listenStartMs` 因此无法自然置位——deinit 的结算
    /// 分支（`addSession` + 清零）也就无从取证。start / 结算都是纯记账，与播放机器
    /// 无关，故在此直接驱动起点，让 deinit 走**生产同一份**结算代码。
    /// 生产路径不使用它。
    func startListeningSessionForTesting(at ms: Int64) {
        listenStartMs = ms
    }

    /// build 57 · 复检 P2-1：收听时长累计的只读接缝（`settleListeningSession`
    /// 的结算结果可被断言；`listeningTimeStore` 为私有且落 UserDefaults）。
    /// 生产路径不使用它。
    var listeningTotalMsForTesting: Int64 { listeningTimeStore.totalMs }

    /// build 57 · 复检 P2-1：`listenStartMs` 的只读接缝，供 `withObservationTracking`
    /// 取证「该属性的变更是否会进入 observation registrar」。生产路径不使用。
    ///
    /// 为什么必须由生产侧提供读取口：属性本身是 `private`，用例若在自己的副本里读
    /// 同名变量，取证就落在副本上、与生产实现无关（正是复检批评的「文本扫描式断言」）。
    /// 本属性读的是**同一个**存储属性——已标 `@ObservationIgnored` 时读取不注册、
    /// 变更不通知；未标时读取即注册、变更即通知。
    var readListenStartMsForTesting: Int64 { listenStartMs }

    /// build 57 · 复检 P2-3：章末动作的**可独立驱动**接缝（生产由
    /// `.AVPlayerItemDidPlayToEndTime` 通知触发，且已加当前条目身份守卫）。
    ///
    /// 为什么需要：真实「播完」要求条目 readyToPlay 且时钟推进到末尾，单测沙箱
    /// 不建播放机器（nil repository）无法自然到达。`.stop` 分支要验的是
    /// 「落库走哪一个入口、落点取什么位置、静默闸门是否仍然生效」——直接驱动
    /// 该入口即可等价取证。生产路径不使用它。
    func simulateChapterFinishedForTesting() {
        onChapterFinished()
    }

    /// build 58 · 修复 1 + 修复 3：缓存命中的**唯一生产入口**（`resourceLoader`
    /// 首行调用；用例也驱动同一份实现，不在用例里复制调用逻辑）。
    ///
    /// 职责三件：
    /// 1. 判时效（修复 1）：`resolvedPlayUrl` 内含 B站签名直链 TTL 判定，过期即
    ///    清条目并返回 nil → 调用方落到现解析；
    /// 2. 补镜像链（修复 3）：命中后从缓存里的剩余候选装回 `mirrorCandidates`；
    /// 3. 返回可服务直链（nil = 未命中/已过期，需现解析）。
    ///
    /// 语义保护：只读缓存 + 只动镜像链状态，不改 `historyWriteSuppressed`、不写历史。
    func prepareCachedServe(forKey key: String) -> String? {
        guard let cached = resolvedPlayUrl(forKey: key) else { return nil }
        restoreMirrorChainFromCache(forKey: key)
        return cached
    }

    /// build 58 · 修复 2：**失败即淘汰**——item `.failed` 与取流被拒两条路径共用。
    ///
    /// 为什么必须清：用户锁屏长听后切章失败，界面上有「重试」；若缓存不清，
    /// `retryCurrentChapter()` → `loadCurrentChapter()` → resourceLoader 命中同一条
    /// 已失效直链 → 再 403 → 永远重试不过去（用户唯一能做的只有杀进程重进）。
    func handleChapterLoadFailure(ownerKey: String, statusCode: Int?, sourceHost: String?) {
        guard !ownerKey.isEmpty else { return }
        invalidateResolvedUrl(forKey: ownerKey)
        // 修复 4：B站 403 = 过期信号 → 一次性自愈（清缓存已在上面完成）。
        if let statusCode, statusCode == 403, isBiliOwnerKey(ownerKey) {
            requestForbiddenSelfHeal(ownerKey: ownerKey, sourceHost: sourceHost)
        }
    }

    /// build 58 · 修复 4：该占位 URI 是否属于 B站源（自愈只在 B站开启）。
    /// build 58 · 修复 4：自愈累计次数的只读接缝（用例据此断言「只自愈一次」）。
    var forbiddenSelfHealCountForTesting: Int {
        resolveLock.lock()
        defer { resolveLock.unlock() }
        return forbiddenSelfHealCountStorage
    }

    private func isBiliOwnerKey(_ key: String) -> Bool {
        (PlayUri.parse(key)?.src ?? "") == SourceRegistry.BILI
    }

    /// build 58 · 修复 4：**403 过期自愈**（B站源，仅一次）。
    ///
    /// 路径：清缓存（由 `handleChapterLoadFailure` 完成，必先于本函数）→ 现解析
    /// （走 `rebuildForMirrorRetry()` 同一份重建实现 → `loadCurrentChapter` →
    /// resourceLoader 未命中缓存 → playurl 现解析拿新签名）→ 重装载。
    ///
    /// 为什么复用 `rebuildForMirrorRetry()` 而不自己写一套：它是镜像/重载的**唯一
    /// 生产入口**，内部透传 `silentWrite: self.historyWriteSuppressed`——静默装载态
    /// 下自愈不会解除抑制、不会误写历史（硬约束）。另写一套就有「漏传 silentWrite」
    /// 的可复发形态（正是 b55/b56 复检反复踩的坑）。
    ///
    /// 只自愈一次：`forbiddenSelfHealKeys` 记录已自愈过的 key，同一章第二次 403
    /// 直接走终局报错（防 403 风暴：签名若整体失效，无限自愈会打出 playurl 请求风暴，
    /// 且触发 B站 412 风控）。
    ///
    /// build 59 · P1-1（复检必修）：**当前章守卫**——403 是**异步迟到**信号（`.failed`
    /// 的 KVO 回调、代理 session delegate 队列、看门狗都可能晚于一次切章到达），
    /// 而 `rebuildForMirrorRetry()` 重载的是 **`currentChapterIdx` 那一章**，不是
    /// `ownerKey` 那一章。b58 只按 `ownerKey` 记账便无条件重建，于是「A 起播 →
    /// 用户切到 B → A 的 403 迟到」会把**属于 B 的**镜像链清空并重建 B：①B 被拆条
    /// 重建、播放中断 ②修复 3 刚补好的镜像保护被击穿（B 下次 403 只能 exhausted 0
    /// 终局）③自愈额度记在 A 名下，B 失去自己的机会。
    ///
    /// 因此：**只有 ownerKey 就是当前章时才允许清镜像链并重载**；否则视为「旧章迟到
    /// 信号」，只保留 `handleChapterLoadFailure` 已做的「清该章过期缓存」，不重载、
    /// 不动当前章镜像链、不记账（详见 `forbiddenSelfHealKeys` 记账口径注释）。
    ///
    /// 线程：状态比对（`currentChapterIdx` / `currentChapters` 是 `@Observable`
    /// 主线程状态）与「清链 + 重载」必须在**同一主线程时点原子完成**，否则守卫与
    /// 重载之间仍可被一次切章插队——那正是本缺陷的形态。故判定与执行收在同一个
    /// 闭包里，整体投递到主线程（与 `rebuildForMirrorRetry()` 同一套主线程适配）。
    func requestForbiddenSelfHeal(ownerKey: String, sourceHost: String?) {
        let heal: () -> Void = { [weak self] in
            guard let self else { return }
            // ① 防风暴：本轮该 key 已自愈过 → 终局，不再重复请求 playurl。
            self.resolveLock.lock()
            let alreadyHealed = self.forbiddenSelfHealKeys.contains(ownerKey)
            let count = self.forbiddenSelfHealCountStorage
            self.resolveLock.unlock()
            if alreadyHealed {
                self.recordSelfHealNote("403 自愈 · 该章此前已自愈 \(count) 次，本次不再自愈（仅自愈一次，防 403 风暴）")
                return
            }
            // ② build 59 · P1-1 跨章守卫：迟到的旧章 403 不得重载当前章。
            //    不通过时**不记账**——该章并未用掉自愈机会，只是信号与当前章无关；
            //    其过期缓存已由 handleChapterLoadFailure 清掉（正确且必要）。
            guard self.isCurrentChapterOwnerKey(ownerKey) else {
                self.recordSelfHealNote("403 自愈 · 该章已不是当前章（迟到信号）→ 仅清其过期缓存，不重载、不动当前章镜像链")
                return
            }
            // ③ 当前章 403：记账 + 清本批镜像链 + 现解析重装载。
            self.resolveLock.lock()
            self.forbiddenSelfHealKeys.insert(ownerKey)
            self.forbiddenSelfHealCountStorage += 1
            self.resolveLock.unlock()
            self.recordSelfHealNote("403 自愈 · B站签名直链已过期（\(sourceHost ?? "?")）→ 已清缓存并现解析重装载（本章仅自愈一次）")
            // 旧镜像链与主选同批解析，同样已过期——清掉，等现解析重新装链，
            // 避免把一次自愈额度浪费在另一条过期镜像上。
            self.mirrorLock.lock()
            self.mirrorCandidates = []
            self.mirrorAttempts = 0
            self.mirrorLock.unlock()
            self.rebuildForMirrorRetry()
        }
        if Thread.isMainThread {
            heal()
        } else {
            DispatchQueue.main.async(execute: heal)
        }
    }

    /// build 59 · P1-1：该占位 URI 是否指向**当前正在播放的那一章**。
    ///
    /// 比对口径：占位 URI 的 `chapter_idx` 与当前章 `Chapter.index` 对齐
    ///（`loadCurrentChapter` 构造 URI 时写的正是 `ch.index`，见 `PlayUri.build`
    /// 调用点，故两者同一口径、无需换算）；并同时校验 `src` 与 `albumId`，
    /// 防「同章号不同书 / 不同源」被误判为同一章（B站的 403 判定前置条件 `src`
    /// 已限定 B站，此处再守一次是纵深防御）。
    ///
    /// 为什么不用 `currentChapterIdx` 数组位置比对：`Chapter.index` 是源原生章号
    ///（乱序 / 重排时与数组位置不等），URI 里存的也是它；用数组位置反而会在乱序
    /// 源上误判。
    private func isCurrentChapterOwnerKey(_ key: String) -> Bool {
        guard let parsed = PlayUri.parse(key),
              let album = currentAlbum,
              parsed.src == album.source,
              parsed.albumId == album.albumId,
              currentChapters.indices.contains(currentChapterIdx) else { return false }
        return currentChapters[currentChapterIdx].index == parsed.chapterIdx
    }

    /// build 58 · 修复 1：**带时效**的缓存读取——命中前先判该条目是否仍可用。
    ///
    /// 判据：直链域名属代理域（B站签名直链，`ProxiedCdnHosts`）且解析时刻距今
    /// 超过 `biliSignedUrlCacheTTLMs` → 视为失效，**本次不服务缓存**并顺手清除
    /// 该条目（下次走现解析）。非 B站源一律不限时（见 TTL 注释：无 deadline 语义、
    /// 且 redirect 分支没有取流拒绝的观测点）。
    ///
    /// 注意：这里**只判时间**，不做网络探测——判定成本必须为常数级（本函数在
    /// AVFoundation loader 回调里同步调用）。
    private func resolvedPlayUrl(forKey key: String) -> String? {
        let now = resolveClockMsProvider()
        var expired = false
        resolveLock.lock()
        let entry = resolvedPlayUrls[key]
        if let entry {
            expired = Self.isCacheEntryExpired(entry, nowMs: now)
            if expired {
                resolvedPlayUrls.removeValue(forKey: key)
                resolvedMirrorChains.removeValue(forKey: key)
            }
        }
        resolveLock.unlock()
        guard let entry, !expired else { return nil }
        return entry.url
    }

    /// build 58 · 修复 1：缓存条目是否已超出时效（纯静态，生产与用例共用）。
    static func isCacheEntryExpired(_ entry: ResolvedPlayUrlEntry, nowMs: Int64) -> Bool {
        guard ProxiedCdnHosts.needsProxy(URL(string: entry.url)?.host ?? "") else { return false }
        return nowMs - entry.resolvedAtMs > biliSignedUrlCacheTTLMs
    }

    /// build 58 · 修复 2：**清除某章的解析缓存**（失败即淘汰）。
    ///
    /// 调用点两处：① item `.failed`（`statusObserver`）② 取流被拒（代理层非 2xx
    /// 守卫）。此前缓存无失败淘汰，`retryCurrentChapter()` 会再次命中同一条
    /// 已失效直链——用户手动重试等于重踩同一个 403。清掉后重试走现解析。
    func invalidateResolvedUrl(forKey key: String) {
        resolveLock.lock()
        resolvedPlayUrls.removeValue(forKey: key)
        resolvedMirrorChains.removeValue(forKey: key)
        resolveLock.unlock()
    }

    /// build 58 · 修复 3：缓存命中路径的**镜像链补装**——从 `resolvedMirrorChains`
    /// 取出同一次解析得到的剩余候选，装进 `mirrorCandidates`（并清零切换次数）。
    ///
    /// 为什么必须补：`serveResolved` 的缓存命中分支（`resourceLoader` 首行命中）
    /// 直接服务缓存直链，原先**跳过** `storeMirrorChain`——于是「缓存命中的这一章」
    /// 在取流失败时 `mirrorCandidates` 为空，`mirrorRetryDecision` 只能给
    /// `.exhausted(attempts: 0)`，用户看到「无可用 backup 镜像」直接终局。
    /// 缓存链只在**命中且确有候选**时才装：无候选（非 B站源恒单元素链）时保持空，
    /// 与既有「单元素链 = 无镜像语义」一致，不改变非 B站源的失败语义。
    ///
    /// 语义保护：本函数只动 `mirrorCandidates` / `mirrorAttempts`，不触碰
    /// `historyWriteSuppressed`、不写历史——静默装载下「零历史写入」不受影响。
    private func restoreMirrorChainFromCache(forKey key: String) {
        resolveLock.lock()
        let chain = resolvedMirrorChains[key]
        resolveLock.unlock()
        guard let chain, !chain.candidates.isEmpty else { return }
        guard !Self.isMirrorChainExpired(chain, nowMs: resolveClockMsProvider()) else { return }
        storeMirrorChain(chain.candidates)
    }

    /// build 58 · 修复 3：镜像链是否已过期（口径与直链缓存 TTL 一致：只对 B站
    /// 代理域签名链限时——链里只要有代理域候选，就按同批解析时刻判时效）。
    static func isMirrorChainExpired(_ chain: MirrorChainEntry, nowMs: Int64) -> Bool {
        let hasProxied = chain.candidates.contains {
            ProxiedCdnHosts.needsProxy(URL(string: $0)?.host ?? "")
        }
        guard hasProxied else { return false }
        return nowMs - chain.resolvedAtMs > biliSignedUrlCacheTTLMs
    }

    /// build 58 · 修复 3：该章本条目的解析窗口时刻（镜像重写条目时沿用，使
    /// 「重写」不会把一条同批过期的镜像伪装成新鲜地址）。条目不存在时返回 nil
    /// （调用方退回当前时钟）。
    private func resolvedWindowMs(forKey key: String) -> Int64? {
        resolveLock.lock()
        defer { resolveLock.unlock() }
        return resolvedPlayUrls[key]?.resolvedAtMs ?? resolvedMirrorChains[key]?.resolvedAtMs
    }

    /// 写入解析结果（附带解析时刻 + 剩余候选镜像）。
    /// - Parameter resolvedAtMs: 解析时刻；缺省取当前时钟（镜像重写本条目的场景
    ///   由调用方传入重写时刻）。
    private func storeResolved(key: String, url: String,
                               mirrors: [String]? = nil,
                               resolvedAtMs: Int64? = nil) {
        resolveLock.lock()
        resolvedPlayUrls[key] = ResolvedPlayUrlEntry(
            url: url, resolvedAtMs: resolvedAtMs ?? resolveClockMsProvider())
        if let mirrors {
            if mirrors.isEmpty {
                resolvedMirrorChains.removeValue(forKey: key)
            } else {
                resolvedMirrorChains[key] = MirrorChainEntry(
                    candidates: mirrors, resolvedAtMs: resolvedAtMs ?? resolveClockMsProvider())
            }
        }
        // 大小控制：超过上限淘汰最早写入的条目（镜像链随条目一起淘汰）
        while resolvedPlayUrls.count > Self.resolvedCacheLimit, let first = resolvedPlayUrls.keys.first {
            resolvedPlayUrls.removeValue(forKey: first)
            resolvedMirrorChains.removeValue(forKey: first)
        }
        resolveLock.unlock()
    }

    /// 启动追更只预取可用的免费章节，不影响播放状态。
    func cacheUpdate(_ album: Album, chapter: Chapter) async {
        let key = PlayUri.build(src: album.source, albumId: album.albumId, chapterIdx: chapter.index)
        guard ChapterAudioCache.shared.cachedFileURL(forKey: key) == nil,
              let repository = playbackRepository,
              let candidates = try? await repository.getPlayUrlCandidates(src: album.source, albumId: album.albumId, chapterIdx: chapter.index, detailPath: album.detailPath, markPaid: false),
              let first = candidates.first, let url = URL(string: first) else { return }
        var request = URLRequest(url: url)
        request.allowsCellularAccess = true
        Self.applyBiliCdnHeaders(to: &request, url: url)
        _ = await ChapterAudioCache.shared.prefetch(key: key, request: request, session: proxySession)
    }

    private func scheduleNextChapterPrefetch() {
        prefetchTask?.cancel()
        // v2.4.2：弱网自适应——按当前镜像重试次数收缩预取窗口。
        let ahead = Self.prefetchAheadCount(
            consecutiveFailures: currentMirrorAttempts())
        guard let album = currentAlbum,
              let repository = playbackRepository,
              let range = Self.prefetchRange(currentIndex: currentChapterIdx,
                                             totalCount: currentChapters.count,
                                             aheadCount: ahead) else { return }
        let snapshot = currentChapters
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            for idx in range {
                guard !Task.isCancelled else { return }
                let next = snapshot[idx]
                let key = PlayUri.build(src: album.source, albumId: album.albumId,
                                        chapterIdx: next.index)
                if ChapterAudioCache.shared.cachedFileURL(forKey: key) != nil { continue }

                // 直链口径与播放主路径一致：detailPath 必传，候选镜像随条目入缓存。
                let resolved: String
                if let cached = self.resolvedPlayUrl(forKey: key) {
                    resolved = cached
                } else {
                    guard let candidates = try? await repository.getPlayUrlCandidates(
                        src: album.source, albumId: album.albumId, chapterIdx: next.index,
                        detailPath: album.detailPath, markPaid: false),
                        let first = candidates.first, !first.isEmpty else { continue }
                    self.storeResolved(key: key, url: first,
                                       mirrors: Array(candidates.dropFirst()))
                    resolved = first
                }
                guard !Task.isCancelled, let remote = URL(string: resolved) else { continue }
                var request = URLRequest(url: remote)
                Self.applyBiliCdnHeaders(to: &request, url: remote)
                _ = await ChapterAudioCache.shared.prefetch(
                    key: key, request: request, session: self.proxySession)
            }
        }
    }

    deinit {
        analysis?.cancel()
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        // build 56 · P1-B（四轮 CI 0.000s 进程崩溃根因修复）：deinit 不再调 pause()。
        // pause() 末行无条件 recordHistory(force: true)，PM 处于「已装载专辑 + 非抑制态」
        // 且无在途排水任务时，会经 enqueueHistory 在**析构栈内** spawn 捕获 [weak self]
        // 的排水 Task——对象内存随即回收，Task 执行即悬垂访问，进程级崩溃。
        // 取证（b56-r4 阶梯哨兵，run 41316648209）：A0-A2 绿（未装载专辑，deinit 经
        // pause()→recordHistory 在 album guard 处 return，不 spawn），A3 起全崩（首条
        // 「装载后释放」的用例）；历轮通过用例（SkipSettingsTests / Build54 反向对照段）
        // 的幸存机制 = 用例体内最近一次 enqueue 的排水 Task 尚在执行器队列未退场
        //（historyDrainTask != nil → needDrain=false），属竞态侥幸而非免疫——凡
        // waitForHistoryIdle 等排水退场后再释放 PM 的用例必崩（四条闸门用例全部如此）。
        // deinit 收尾职责拆解（pause() 的非写历史部分保留；isPlaying 不再置位——
        // @Observable 属性在 deinit 中 mutation 会触发 observation registrar，
        // 对象已在析构，无观察者可通知，置位无意义且有风险）：
        player.pause()
        settleListeningSession()
        // b55 P1-2 三通道闸门的 deinit 通道取证语义保留：静默装载未收听就退页的写
        // 尝试仍触发同步探针（与 recordHistory 入口同一判定口径）。非抑制态的 deinit
        // 不再 enqueue——旧实现里该写入要么崩进程、要么对已析构对象空转，从未真正
        // 落库，丢弃无功能损失；退页前的最后进度由用户操作触发的 pause() 与周期拍
        //（1s 拍 / 5s 节流）保障，二者不变。
        if historyWriteSuppressed {
            onSuppressedHistoryWriteForTesting?()
        }
    }
}
