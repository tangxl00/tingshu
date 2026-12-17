import Foundation

/// build 21 · 反馈 4/6（增强 2/3）：发现页按原始音源拉取分类。
/// 不再硬套 tingyou 的 6 个 section——每个源用自己的原始分类结构：
/// - tingyou：rank API 的 5 个 section（recommend/new/hot/serial/story）；
/// build 37 · 反馈 1：听十五（ting15）/ 书音FM（mekui）下架——可选音源与
/// 分类清单摘除（同 build 36 删听吧 ting08 的模式）。
/// build 45 · 反馈 3：悦听（ytysxs）全链摘除——可选音源/不支持集一并删除
///（悦听发现页本来就不支持，删除后 sourceOptions 只剩实测可用的源）。
struct DiscoverCategory: Sendable, Identifiable, Equatable {
    /// 分类 id（tingyou section 名 / HTML 源分类路径段）
    let id: String
    /// 显示名（站点原始名称）
    let name: String
}

enum DiscoverCatalog {
    /// 发现页可选音源（含不支持源——UI 如实标注，不硬造数据）
    static let sourceOptions: [(id: String, name: String)] = [
        (SourceRegistry.TINGYOU, "听友FM"),
        (SourceRegistry.BILI, "B站"),
        (SourceRegistry.YTYSXS, "悦听"),
        // v2.3.9：唔语解析源已从清单移除（代码保留）；听友FM 分离的喜马/蜻蜓接替其位置。
        (SourceRegistry.CHILDREN, "儿童"),
        (SourceRegistry.TINGYOU_XIMALAYA, "喜马拉雅"),
        (SourceRegistry.TINGYOU_QINGTING, "蜻蜓FM"),
    ]

    /// 不支持发现页的源（UI 显示提示而非空列表）
    static let unsupportedSources: Set<String> = []

    /// 各源的原始分类清单（顺序 = 站点导航顺序）
    static func categories(for src: String) -> [DiscoverCategory] {
        switch src {
        case SourceRegistry.TINGYOU:
            return [
                DiscoverCategory(id: "recommend", name: "推荐"),
                DiscoverCategory(id: "new", name: "最新"),
                DiscoverCategory(id: "hot", name: "热门"),
                DiscoverCategory(id: "serial", name: "连载"),
                DiscoverCategory(id: "story", name: "评书"),
            ]
        case SourceRegistry.BILI:
            // v1.4.1 · B站 6 个分类（BiliCategories.ALL：关键词搜索口径，数据走
            // SourceRouter.discoverCategory 的 BILI case）
            return BiliCategories.ALL.map { DiscoverCategory(id: $0.key, name: $0.name) }
        case SourceRegistry.YTYSXS:
            // v2.0.2 · 悦听站点原始分类（分类数据走本地索引，零网络）
            return [
                DiscoverCategory(id: "yanqing", name: "言情"),
                DiscoverCategory(id: "xianxia", name: "仙侠"),
                DiscoverCategory(id: "xuanhuan", name: "玄幻"),
                DiscoverCategory(id: "lishi", name: "历史"),
                DiscoverCategory(id: "dushi", name: "都市"),
                DiscoverCategory(id: "qihuan", name: "奇幻"),
                DiscoverCategory(id: "wuxia", name: "武侠"),
                DiscoverCategory(id: "kehuan", name: "科幻"),
                DiscoverCategory(id: "junshi", name: "军事"),
                DiscoverCategory(id: "kbly", name: "恐怖灵异"),
            ]
        case SourceRegistry.QINGTING, SourceRegistry.WUYU_QINGTING:
            // v2.0.13 · 蜻蜓FM 站点原始分类（m.qtfm.cn 首页 SSR recSecList 实测 8 个）
            // v2.2.4：旧 qingting 分类保留仅供存量路由，UI 选择项已切到 wuyu_qingting。
            return [
                DiscoverCategory(id: "521", name: "小说"),
                DiscoverCategory(id: "1599", name: "儿童故事"),
                DiscoverCategory(id: "3613", name: "文化"),
                DiscoverCategory(id: "529", name: "情感故事"),
                DiscoverCategory(id: "537", name: "教育"),
                DiscoverCategory(id: "531", name: "历史"),
                DiscoverCategory(id: "3251", name: "脱口秀"),
                DiscoverCategory(id: "3496", name: "评书"),
            ]
        case SourceRegistry.XIMALAYA:
            // v2.2.4：按站点分类名搜索（免签名），与 Android DiscoverCatalog 逐项一致。
            // 发现页增强：扩至 16 类——新增 8 类均为实测搜索返回 10 条/页、
            // 字段齐全、付费占比 ≤30% 的分类名；关键词映射见 XimalayaAdapter.categoryKeywords。
            return [
                DiscoverCategory(id: "novel", name: "有声小说"),
                DiscoverCategory(id: "radio", name: "广播剧"),
                DiscoverCategory(id: "pingshu", name: "评书"),
                DiscoverCategory(id: "children", name: "儿童故事"),
                DiscoverCategory(id: "history", name: "历史"),
                DiscoverCategory(id: "mystery", name: "悬疑推理"),
                DiscoverCategory(id: "romance", name: "言情"),
                DiscoverCategory(id: "scifi", name: "科幻"),
                DiscoverCategory(id: "xiangsheng", name: "相声"),
                DiscoverCategory(id: "caijing", name: "财经"),
                DiscoverCategory(id: "xiqu", name: "戏曲"),
                DiscoverCategory(id: "yinyue", name: "音乐"),
                DiscoverCategory(id: "kepu", name: "科普"),
                DiscoverCategory(id: "guoxue", name: "国学"),
                DiscoverCategory(id: "lvyou", name: "旅游"),
                DiscoverCategory(id: "ertongyingyu", name: "儿童英语"),
            ]
        case SourceRegistry.CHILDREN:
            // v2.3.8 优化：儿童独立音源扩展为 10 个儿童分类，各自映射上游精准关键词。
            return [
                DiscoverCategory(id: "recommend", name: "推荐"),
                DiscoverCategory(id: "tonghua", name: "童话"),
                DiscoverCategory(id: "shuqian", name: "睡前故事"),
                DiscoverCategory(id: "shaoner", name: "少儿"),
                DiscoverCategory(id: "yuyan", name: "寓言"),
                DiscoverCategory(id: "huiben", name: "绘本"),
                DiscoverCategory(id: "erge", name: "儿歌"),
                DiscoverCategory(id: "qinzi", name: "亲子"),
                DiscoverCategory(id: "qimeng", name: "启蒙"),
                DiscoverCategory(id: "yingyu", name: "少儿英语"),
            ]
        case SourceRegistry.TINGYOU_WEB:
            // v2.3.8：上游 category/rank 的分类参数实测无效，分类走关键词搜索。
            return [
                DiscoverCategory(id: "novel", name: "有声小说"),
                DiscoverCategory(id: "children", name: "儿童故事"),
                DiscoverCategory(id: "history", name: "历史"),
                DiscoverCategory(id: "mystery", name: "悬疑推理"),
                DiscoverCategory(id: "xuanhuan", name: "玄幻"),
                DiscoverCategory(id: "wuxia", name: "武侠"),
                DiscoverCategory(id: "urban", name: "都市"),
                DiscoverCategory(id: "pingshu", name: "评书"),
                DiscoverCategory(id: "romance", name: "言情"),
                DiscoverCategory(id: "scifi", name: "科幻"),
            ]
        case SourceRegistry.TINGYOU_XIMALAYA:
            // v2.3.9+：按上游 category_type 真实分布扩展（组合词搜索返回 0，
            // 只能用平台词分页后客户端过滤；映射见 TingyouTellerAdapter.ximalayaCategoryTypes）。
            return [
                DiscoverCategory(id: "recommend", name: "推荐"),
                DiscoverCategory(id: "new", name: "最新"),
                DiscoverCategory(id: "urban", name: "都市"),
                DiscoverCategory(id: "fantasy", name: "玄幻"),
                DiscoverCategory(id: "mystery", name: "悬疑"),
                DiscoverCategory(id: "apocalypse", name: "末世"),
                DiscoverCategory(id: "history", name: "历史"),
                DiscoverCategory(id: "romance", name: "言情"),
                DiscoverCategory(id: "military", name: "军事"),
                DiscoverCategory(id: "female", name: "女生"),
                DiscoverCategory(id: "love", name: "爱情"),
                DiscoverCategory(id: "xianxia", name: "仙侠"),
                DiscoverCategory(id: "other", name: "其它"),
            ]
        case SourceRegistry.TINGYOU_QINGTING:
            // 蜻蜓 teller 命中仅 5 条（玄幻/言情/未分类），只列有数据的类，不摆空 tab。
            return [
                DiscoverCategory(id: "recommend", name: "推荐"),
                DiscoverCategory(id: "new", name: "最新"),
                DiscoverCategory(id: "fantasy", name: "玄幻"),
                DiscoverCategory(id: "love", name: "言情"),
                DiscoverCategory(id: "other", name: "其它"),
            ]
        default:
            return []
        }
    }

    /// HTML 源分类页 URL（第 page 页，1 基）。
    /// ting15 分页形态：/<分类>/index2.html（实测）。
    /// build 37 · 反馈 1：ting15 已下架（SourceRegistry 常量删除）；本函数保留供
    /// MsrcAdapter 编译（解析器与离线测试按 build 36 删 ting08 的同一模式保留），
    /// id 比较改为字面量，语义不变——已下架源永远走不进来。
    static func categoryPageURL(cfg: SourceRegistry.MsrcSourceConfig, categoryId: String, page: Int) -> String? {
        guard categoryId.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil else { return nil }
        guard cfg.id == "ting15" else { return nil }
        return "\(cfg.siteBase)/\(categoryId)/index\(max(1, page)).html"
    }
}
