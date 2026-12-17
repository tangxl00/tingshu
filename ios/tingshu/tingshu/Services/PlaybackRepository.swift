import Foundation

/// 播放地址解析仓库（安卓 PlaybackRepository.kt 对等）：按 src 路由 getPlayUrl。
/// - tingyou → API play 端点；
/// build 37 · 反馈 1：ting15（听十五）/ mekui（书音FM）下架（同 build 36 删
/// ting08 模式）——播放路由 case 与适配器装配摘除。
/// build 38 · 反馈 1：ting59（59听书网）下架（第 4 次）——适配器整体删除，
/// 播放路由 case 摘除；init 4 → 3 参数。
/// build 45 · 反馈 3：悦听有声书（ytysxs）下架（第 5 次同类下架，用户点名）——
/// 适配器整体删除、播放路由 case 摘除、init 3 → 2 参数。存量 ytysxs 书走
/// default 抛 unsupportedURL（describePlaybackError 字符串兼容报「源已下架」）。
final class PlaybackRepository: Sendable {
    private let apiClient: APIClient
    private let biliAdapter: BiliAdapter
    private let ytysxsAdapter: YtysxsAdapter
    private let wuyuGateway: WuyuGateway

    /// v2.0.2 · 悦听重新接入：init 2 → 3 参数（新增 ytysxsAdapter，默认内部构造以兼容测试调用）。
    /// v2.2.6：新增 wuyuGateway（默认内部构造以兼容既有测试调用点）。
    init(apiClient: APIClient,
         biliAdapter: BiliAdapter,
         ytysxsAdapter: YtysxsAdapter? = nil,
         wuyuGateway: WuyuGateway? = nil) {
        self.apiClient = apiClient
        self.biliAdapter = biliAdapter
        self.ytysxsAdapter = ytysxsAdapter ?? YtysxsAdapter(apiClient: apiClient)
        self.wuyuGateway = wuyuGateway ?? WuyuGateway()
    }

    /// 解析占位 URI 为真实音频直链（AVAssetResourceLoaderDelegate 惰性调用）。
    func getPlayUrl(src: String, albumId: Int64, chapterIdx: Int, detailPath: String? = nil) async throws -> String {
        try await getPlayUrl(src: src, albumId: albumId, chapterIdx: chapterIdx, detailPath: detailPath, markPaid: true)
    }

    /// build 48 · 需求 4（B站取流超时 · 镜像重试）：解析占位 URI 为「主选直链
    /// + backup 镜像」候选链（首位为主选，语义上即 getPlayUrl 的返回值）。
    /// - B站：playurl 响应的 baseUrl + backup_url/backupUrl/backupUrls 全链
    ///   （白名单内去重）——真机《择日飞升》取证：主选镜像
    ///   upos-sz-estgcos.bilivideo.com 206 video/mp4 但 20s 零字节到达
    ///   （缓冲挂起），watchdog 据此自动换下一镜像重试；
    /// - 其它源：单元素链（无镜像语义，行为与 getPlayUrl 一致）。
    /// build 58 · 修复 3（预取补链）：新增 `markPaid`——预取路径要拿到完整候选链
    /// （缓存命中时才有镜像可补），又不能像正常播放那样打付费标；
    /// 非 B站源据此把 `markPaid` 透传给 getPlayUrl，与 b57 预取口径一致
    ///（此前预取走单 URL 的 markPaid:false，若改走本接口而不透传会误打付费标）。
    func getPlayUrlCandidates(src: String, albumId: Int64, chapterIdx: Int,
                              detailPath: String? = nil,
                              markPaid: Bool = true) async throws -> [String] {
        guard src == SourceRegistry.BILI else {
            return [try await getPlayUrl(src: src, albumId: albumId, chapterIdx: chapterIdx,
                                         detailPath: detailPath, markPaid: markPaid)]
        }
        guard let bvid = detailPath, !bvid.isEmpty else {
            throw URLError(.badURL)
        }
        let pagesResult = await biliAdapter.playablePages(bvid: bvid)
        let pages = try pagesResult.get()
        guard let page = pages.first(where: { $0.page == chapterIdx + 1 }) else {
            throw URLError(.resourceUnavailable)
        }
        let streamResult = await biliAdapter.audioStreamUrlCandidates(bvid: bvid, cid: page.cid)
        let candidates = try streamResult.get()
        guard !candidates.isEmpty else { throw URLError(.badServerResponse) }
        return candidates
    }

    /// 增强 5.3 预取入口：markPaid=false 时预取失败静默处理（不打标、不弹验证
    /// 流程），供下一章预取使用；正常播放路径仍走上面的默认入口。
    /// build 37：msrc 源下架后该参数暂无消费方，为保持 PlaybackManager 调用
    /// 接口稳定（markPaid:false 预取口径）而保留。
    func getPlayUrl(src: String, albumId: Int64, chapterIdx: Int, detailPath: String? = nil, markPaid: Bool) async throws -> String {
        switch src {
        case SourceRegistry.TINGYOU:
            let resp: PlayResponse = try await apiClient.postForm("play", fields: [
                "album_id": String(albumId),
                "chapter_idx": String(chapterIdx),
            ])
            guard let url = resp.playUrl, !url.isEmpty else {
                throw URLError(.badServerResponse)
            }
            return url
        case SourceRegistry.BILI:
            // B站播放：detailPath 即 bvid，章节 index 映射到分P cid
            guard let bvid = detailPath, !bvid.isEmpty else {
                throw URLError(.badURL)
            }
            // build 44 · 反馈 3（Cannot Open）：分P获取改走 playablePages
            //（缓存 → pagelist 轻接口 → view 兜底）。原先每章都拉 view：
            // 3 请求/章 + 预取放大触发 412 风控，resolve 失败后 AVFoundation
            // 吞掉错误显示 Cannot Open。沙箱取证：view 连续 3 次 412，
            // pagelist 连续 3 次 200（2026-10-27）。
            let pagesResult = await biliAdapter.playablePages(bvid: bvid)
            let pages = try pagesResult.get()
            guard let page = pages.first(where: { $0.page == chapterIdx + 1 }) else {
                throw URLError(.resourceUnavailable)
            }
            let streamResult = await biliAdapter.audioStreamUrl(bvid: bvid, cid: page.cid)
            return try streamResult.get()
        case SourceRegistry.YTYSXS:
            // v2.0.2：按 albumId + chapterIdx 从适配器取直链（章节内有进程缓存）；
            // 直链经白名单自检（仅 https + ytysxs.top 域）。
            return try await ytysxsAdapter.playUrl(albumId: albumId, chapterIdx: chapterIdx)
        case SourceRegistry.QINGTING, SourceRegistry.WUYU_QINGTING:
            // v2.0.13：按 chapterIdx 从站点节目列表取 programId + 收费状态。
            // v2.2.6：付费章节先尝试唔语网关（配置驱动 + Bearer token）；
            // 网关未配置/未授权/失败一律回落原 PaidError（提示到 App 内收听），
            // 行为与改前一致。v2.2.4 起同时服务 wuyu_qingting 新入口。
            let programs = try await QingtingAdapter.chapters(albumId: albumId)
            guard chapterIdx >= 0, chapterIdx < programs.count else {
                throw URLError(.resourceUnavailable)
            }
            let program = programs[chapterIdx]
            if QingtingAdapter.isPaid(program) {
                // v2.2.7：网关失败原因必须透传——此前 `try?` 把所有失败吞掉，
                // 无授权码/授权码过期/网络失败全部伪装成「付费内容请到 App 内收听」，
                // 用户无从判断是没配授权码还是站点真收费。仅「站点明确无直链」才回落付费提示。
                do {
                    return try await wuyuGateway.resolve(
                        source: src, albumId: albumId, chapterId: program.programId)
                } catch let gw as GatewayError {
                    switch gw {
                    case .resolveFailed:
                        // 解析失败可能是站点侧无此内容——回落付费提示（保持旧行为），
                        // 但其余（无 token/过期）一律透传人话，避免误导。
                        throw QingtingAdapter.PaidError(title: program.title)
                    default:
                        throw gw
                    }
                }
            }
            return try await QingtingAdapter.playUrl(
                channelId: albumId, programId: program.programId,
                programTitle: program.title,
                isPaid: false)
        case SourceRegistry.XIMALAYA:
            // v2.2.4：按 chapterIdx 取 trackId，baseInfo 带 reqId 后解密 AES 地址。
            // v2.2.6：付费章节先尝试网关，失败回落原 PaidError。
            let tracks = try await XimalayaAdapter.chapters(albumId: albumId)
            guard chapterIdx >= 0, chapterIdx < tracks.count else {
                throw URLError(.resourceUnavailable)
            }
            let track = tracks[chapterIdx]
            if XimalayaAdapter.isPaid(track) {
                // v2.2.7：同蜻蜓——网关的「无授权码/授权码过期」必须透传，
                // 不能再用 `try?` 吞成付费提示，否则用户以为站点收费其实只是没配授权码。
                do {
                    return try await wuyuGateway.resolve(
                        source: src, albumId: albumId, chapterId: track.trackId)
                } catch let gw as GatewayError {
                    switch gw {
                    case .resolveFailed:
                        throw XimalayaAdapter.PaidError(title: track.title)
                    default:
                        throw gw
                    }
                }
            }
            return try await XimalayaAdapter.playUrl(
                albumId: albumId, trackId: track.trackId, title: track.title)
        case SourceRegistry.CHILDREN:
            // v2.3.8：儿童音源与听友FM网站同源，播放链路一致。
            return try await ChildrenAdapter.playUrl(
                albumId: albumId, chapterIdx: chapterIdx + 1)
        case SourceRegistry.TINGYOU_WEB, SourceRegistry.TINGYOU_XIMALAYA, SourceRegistry.TINGYOU_QINGTING:
            // v2.3.7：chapterIdx 0-based → 上游 1-based；直链实时取不缓存。teller 分离源复用同源链路。
            return try await TingyouWebAdapter.playUrl(
                albumId: albumId, chapterIdx: chapterIdx + 1)
        default:
            throw URLError(.unsupportedURL)
        }
    }
}
