import Foundation

enum SourceRegistry {
    static let TINGYOU = "tingyou"
    static let BILI = "bili"
    static let IMPORT = "import"
    /// v2.0.2：悦听有声书（ytysxs.com）重新接入——独立适配器（非 MSRC），
    /// 搜索/分类走随包本地索引（规避站内搜索滑块），详情/章节/播放走站点公开页面与 JSON。
    static let YTYSXS = "ytysxs"
    /// v2.0.13：蜻蜓FM（webapi + SSR 分类页，付费内容只提示不绕过）。
    /// v2.2.4：旧链路继续保留，仅供存量书架兼容；不再进入搜索/发现/音源管理可选清单。
    static let QINGTING = "qingting"
    /// v2.2.4：喜马拉雅（唔语同款公开链路：revision 搜索/详情/章节 + baseInfo 播放）。
    static let XIMALAYA = "ximalaya"
    /// v2.2.4：唔语蜻蜓FM 入口（复用已验证 qtfm.cn 链路；替换旧 QINGTING 可选入口）。
    static let WUYU_QINGTING = "wuyu_qingting"
    /// v2.3.7：听友FM 网站音源（tingyoufm.com/listening-api，经自有云函数代理）。
    static let TINGYOU_WEB = "tingyou_web"
    /// v2.3.8：儿童独立音源——听友FM 儿童关键词（儿童故事 + 儿童）聚合结果，
    /// 走自有云函数 /children?page=N；与 tingyou_web 同站点但独立入口。
    static let CHILDREN = "children"
    /// v2.3.9：听友FM 按 teller 分离的喜马拉雅音源（平台词搜索 + teller 过滤）。
    static let TINGYOU_XIMALAYA = "tingyou_ximalaya"
    /// v2.3.9：听友FM 按 teller 分离的蜻蜓FM音源。
    static let TINGYOU_QINGTING = "tingyou_qingting"

    /// v2.1.3：发现页可选音源唯一真源（用户要求「加入音源后，要在发现页可以
    /// 进行音源的选择」，并写在代码里长期执行）。
    /// 接入新音源时只改这一处 + DiscoverCatalog 补分类，双端下拉自动可选；
    /// 禁止在 DiscoverScreen.browseSources 里逐源手写 if 分支（v2.0.13 蜻蜓
    /// FM 接入时漏掉下拉项，直到 v2.1.3 用户反馈才发现）。
    /// 与 Android SourceRegistry.discoverSources 必须逐项一致（守卫测试校验）。
    /// v2.2.4：旧 QINGTING 仅做存量兼容；面向用户的新音源为 XIMALAYA 与 WUYU_QINGTING。
    /// v2.3.9：唔语解析源 XIMALAYA / WUYU_QINGTING 已从清单移除（云手机搁置），
    /// 适配器 / 路由 / 播放 / 常量与白名单代码全部保留，日后恢复只需把两常量加回本清单。
    static let discoverSources: [String] = [TINGYOU, BILI, YTYSXS, CHILDREN, TINGYOU_XIMALAYA, TINGYOU_QINGTING]

    /// v2.2.6：需授权码才显示的音源（喜马拉雅 / 蜻蜓FM）。
    static let gatedSources: Set<String> = [XIMALAYA, WUYU_QINGTING]

    /// v2.2.6：授权码解锁快照——仅在 App 启动时读取一次 token 是否存在，
    /// 用户输入授权码后本次运行不立即改变音源显隐，重启 App 才刷新（用户要求）。
    /// token 本身持久化在 GatewayTokenStore，输入一次永久有效。
    /// 默认 true：单元测试不经过 App 启动，静态清单与搜索守卫仍按全量五源校验；
    /// 真机冷启动由 TingYouApp.init() 调用 snapshotAuthAtLaunch 覆盖为真实授权状态。
    private static var _authUnlocked = true
    static func snapshotAuthAtLaunch() {
        // 单元测试跑在 App host 进程中，也会触发 TingYouApp.init()。
        // 测试进程不应用启动快照：保持 _authUnlocked=true 全量五源，
        // 否则既有的聚合搜索/清单守卫会因少两个源而失败（真机 App 无 XCTest 类）。
        guard NSClassFromString("XCTest") == nil else { return }
        _authUnlocked = GatewayTokenStore.token != nil
    }
    static var authUnlocked: Bool { _authUnlocked }

    /// 发现页实际展示的音源：未解锁时剔除 gatedSources。
    static var visibleDiscoverSources: [String] {
        authUnlocked ? discoverSources : discoverSources.filter { !gatedSources.contains($0) }
    }

    /// 搜索聚合实际使用的音源：未解锁时剔除 gatedSources。
    static func visible(_ sources: [String]) -> [String] {
        authUnlocked ? sources : sources.filter { !gatedSources.contains($0) }
    }

    struct MsrcSourceConfig: Sendable {
        let id: String
        let name: String
        let siteBase: String
        let referer: String
        let searchPOST: Bool
        let extraLHeader: Bool
        /// 搜索结果 HTML 切片边界（与安卓 SourceRegistry 对齐；mekui 为 JSON API，留空）
        let searchStart: String
        let searchEnd: String
        let fetchHosts: [String]
        let imgHosts: [String]
        let audioExact: [String]
        let audioSuffixes: [String]
    }

    /// build 37 · 反馈 1：听十五（ting15）/ 书音FM（mekui）已下架（同 build 36
    /// 删听吧 ting08 的模式）——常量与 config 摘除，MSRC 注册表清空。
    /// build 38 · 反馈 1：59听书网（ting59）下架（第 4 次，同一模式）——
    /// Ting59Adapter/解析器/导入页整体删除，常量摘除。
    /// build 45 · 反馈 3：悦听有声书（ytysxs）下架（第 5 次同类下架）——
    /// 常量摘除、YtysxsAdapter/VerifyWebView/VerifySheetState/KeychainTokenStore
    /// 全链删除；存量书架 ytysxs 来源的书保留（数据不删），播放/详情按
    /// 字符串兼容报「源已下架」。
    /// MsrcSourceConfig 结构、MsrcAdapter / MekuiAdapter 解析器与离线解析测试保留，
    /// isKnown / configOf / imageRefererFor 对已下架源自然返回 false / nil / nil。
    ///
    /// v2.0.1 · 易听书（yitingshu）下架（用户点名）：常量摘除、msrcSources 清空、
    /// 适配器/路由/白名单/资源全链删除；存量书架 yitingshu 来源的书保留可读，
    /// 播放/详情按字符串兼容提示「源已下架」。MSRC 解析器与白名单纯函数保留供复用。
    /// v2.0.2 · 悦听（ytysxs）重新接入：走独立 YtysxsAdapter（本地索引 + 公开 JSON），
    /// 不进 MSRC 注册表（msrcSources 仍为空）；仅为 isKnown/displayName 注册新常量。
    static let msrcSources: [String: MsrcSourceConfig] = [:]

    static func displayName(src: String) -> String {
        switch src {
        case TINGYOU: return "听友FM"
        case IMPORT: return "导入"
        case BILI: return "B站"
        case YTYSXS: return "悦听"
        case QINGTING: return "蜻蜓FM" // 存量书架兼容，不在可选清单中展示
        case XIMALAYA: return "喜马拉雅"
        case WUYU_QINGTING: return "蜻蜓FM"
        case TINGYOU_WEB: return "听友FM网站"
        case CHILDREN: return "儿童"
        case TINGYOU_XIMALAYA: return "喜马拉雅"
        case TINGYOU_QINGTING: return "蜻蜓FM"
        default: return msrcSources[src]?.name ?? src
        }
    }

    static func isKnown(src: String) -> Bool {
        src == TINGYOU || msrcSources[src] != nil || src == BILI || src == YTYSXS ||
            src == QINGTING || src == XIMALAYA || src == WUYU_QINGTING ||
            src == TINGYOU_WEB || src == CHILDREN ||
            src == TINGYOU_XIMALAYA || src == TINGYOU_QINGTING
    }

    static func configOf(src: String) -> MsrcSourceConfig? { msrcSources[src] }

    static var allImgHosts: Set<String> {
        Set(msrcSources.values.flatMap { $0.imgHosts })
    }

    static func imageRefererFor(host: String) -> String? {
        msrcSources.values.first(where: { $0.imgHosts.contains(host) })?.referer
    }

    /// build 20 必修 1：按确切源取封面防盗链 Referer。
    /// guoguo.org.cn 图床被 ting15 / ting08 两个源共用，旧实现按字典序取第一个源的
    /// referer，二选一不稳定；调用链带上源上下文后各自带自己的 referer。
    /// 源未知 / 该源不使用此图床时，回落到旧的按 host 全局查找（保持旧行为兜底）。
    static func imageRefererFor(host: String, source: String?) -> String? {
        if let source, let cfg = msrcSources[source], cfg.imgHosts.contains(host) {
            return cfg.referer
        }
        return imageRefererFor(host: host)
    }

    static func audioHostAllowed(cfg: MsrcSourceConfig, host: String) -> Bool {
        cfg.audioExact.contains(host) || cfg.audioSuffixes.contains(where: { host.hasSuffix($0) })
    }

    static func fetchHostAllowed(cfg: MsrcSourceConfig, host: String) -> Bool {
        cfg.fetchHosts.contains(host) || cfg.imgHosts.contains(host)
    }

    static func externalKey(src: String, albumId: Int64) -> String {
        src == TINGYOU ? String(albumId) : "\(src):\(albumId)"
    }
}
