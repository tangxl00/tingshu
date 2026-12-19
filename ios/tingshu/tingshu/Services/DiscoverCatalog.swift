import Foundation

/// build 21 · 反馈 4/6（增强 2/3）：发现页按原始音源拉取分类。
/// v2.4.7 · 三段式：每个音源的分类按语义分三段（一级分段 + 二级 chip），
/// 听友FM 的「story=评书」假分类删除——上游 rank 的 story 实测返回有声小说，
/// 与 new 数据完全相同；评书改走 category=1 真分类。
struct DiscoverCategory: Sendable, Identifiable, Equatable {
    /// 分类 id（tingyou section 名 / category 编码 / HTML 源分类路径段）
    let id: String
    /// 显示名（站点原始名称）
    let name: String
}

/// v2.4.7 · 发现页一级分段（二级为段内 categories）。
struct DiscoverGroup: Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let categories: [DiscoverCategory]
}

enum DiscoverCatalog {
    /// 发现页可选音源（含不支持源——UI 如实标注，不硬造数据）
    static let sourceOptions: [(id: String, name: String)] = [
        (SourceRegistry.TINGYOU, "听友FM"),
        (SourceRegistry.BILI, "B站"),
        (SourceRegistry.YTYSXS, "悦听"),
        // v2.3.9：唔语解析源已从清单移除（代码保留）；听友FM 分离的喜马/蜻蜓接替其位置。
        (SourceRegistry.CHILDREN, "儿童"),
        (SourceRegistry.QINGTING, "蜻蜓FM"),
    ]

    /// 不支持发现页的源（UI 显示提示而非空列表）
    static let unsupportedSources: Set<String> = []

    /// 各源分类三段（顺序 = 站点导航顺序；展平后顺序与既有 categories 一致）。
    /// 听友FM：榜单走 rank；评书/小说走 category(id 编码 c<cat>[t<type>])。
    static func groups(for src: String) -> [DiscoverGroup] {
        switch src {
        case SourceRegistry.TINGYOU:
            return [
                DiscoverGroup(id: "rank", name: "榜单", categories: [
                    DiscoverCategory(id: "recommend", name: "推荐"),
                    DiscoverCategory(id: "new", name: "最新"),
                    DiscoverCategory(id: "hot", name: "热门"),
                    DiscoverCategory(id: "serial", name: "连载"),
                ]),
                DiscoverGroup(id: "pingshu", name: "评书", categories: [
                    DiscoverCategory(id: "c1", name: "全部评书"),
                    DiscoverCategory(id: "c1t1", name: "单田芳"),
                    DiscoverCategory(id: "c1t2", name: "刘兰芳"),
                    DiscoverCategory(id: "c1t3", name: "田连元"),
                    DiscoverCategory(id: "c1t4", name: "袁阔成"),
                    DiscoverCategory(id: "c1t12", name: "粤语评书"),
                    DiscoverCategory(id: "c1t13", name: "其他评书"),
                ]),
                DiscoverGroup(id: "novel", name: "小说", categories: [
                    DiscoverCategory(id: "c2", name: "全部小说"),
                    DiscoverCategory(id: "c2t46", name: "玄幻奇幻"),
                    DiscoverCategory(id: "c2t11", name: "武侠小说"),
                    DiscoverCategory(id: "c2t19", name: "言情通俗"),
                    DiscoverCategory(id: "c2t14", name: "恐怖惊悚"),
                    DiscoverCategory(id: "c2t15", name: "历史军事"),
                    DiscoverCategory(id: "c2t48", name: "悬疑灵异"),
                    DiscoverCategory(id: "c2t49", name: "都市现代"),
                    DiscoverCategory(id: "c2t50", name: "仙侠修仙"),
                    DiscoverCategory(id: "c2t51", name: "科幻"),
                    DiscoverCategory(id: "c2t36", name: "广播剧"),
                ]),
            ]
        case SourceRegistry.BILI:
            return [
                DiscoverGroup(id: "recommend", name: "推荐", categories: [
                    DiscoverCategory(id: "hot", name: "热门推荐"),
                ]),
                DiscoverGroup(id: "quyi", name: "曲艺", categories: [
                    DiscoverCategory(id: "radio", name: "广播剧"),
                    DiscoverCategory(id: "pingshu", name: "评书相声"),
                ]),
                DiscoverGroup(id: "novel", name: "小说", categories: [
                    DiscoverCategory(id: "mystery", name: "悬疑推理"),
                    DiscoverCategory(id: "xuanhuan", name: "玄幻仙侠"),
                    DiscoverCategory(id: "classic", name: "名著悦读"),
                ]),
            ]
        case SourceRegistry.YTYSXS:
            return [
                DiscoverGroup(id: "romance", name: "言情仙侠", categories: [
                    DiscoverCategory(id: "yanqing", name: "言情"),
                    DiscoverCategory(id: "xianxia", name: "仙侠"),
                    DiscoverCategory(id: "xuanhuan", name: "玄幻"),
                ]),
                DiscoverGroup(id: "history", name: "历史都市", categories: [
                    DiscoverCategory(id: "lishi", name: "历史"),
                    DiscoverCategory(id: "dushi", name: "都市"),
                    DiscoverCategory(id: "qihuan", name: "奇幻"),
                ]),
                DiscoverGroup(id: "other", name: "武侠科幻", categories: [
                    DiscoverCategory(id: "wuxia", name: "武侠"),
                    DiscoverCategory(id: "kehuan", name: "科幻"),
                    DiscoverCategory(id: "junshi", name: "军事"),
                    DiscoverCategory(id: "kbly", name: "恐怖灵异"),
                ]),
            ]
        case SourceRegistry.QINGTING, SourceRegistry.WUYU_QINGTING:
            let cats = [
                DiscoverCategory(id: "521", name: "小说"),
                DiscoverCategory(id: "1599", name: "儿童故事"),
                DiscoverCategory(id: "3613", name: "文化"),
                DiscoverCategory(id: "529", name: "情感故事"),
                DiscoverCategory(id: "537", name: "教育"),
                DiscoverCategory(id: "531", name: "历史"),
                DiscoverCategory(id: "3251", name: "脱口秀"),
                DiscoverCategory(id: "3496", name: "评书"),
            ]
            return [
                DiscoverGroup(id: "novel", name: "小说", categories: Array(cats[0...1])),
                DiscoverGroup(id: "culture", name: "文化", categories: Array(cats[2...5])),
                DiscoverGroup(id: "quyi", name: "曲艺", categories: Array(cats[6...7])),
            ]
        case SourceRegistry.XIMALAYA:
            let cats = [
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
            return [
                DiscoverGroup(id: "hot", name: "热门", categories: Array(cats[0...3])),
                DiscoverGroup(id: "story", name: "故事", categories: Array(cats[4...8])),
                DiscoverGroup(id: "life", name: "生活", categories: Array(cats[9...15])),
            ]
        case SourceRegistry.CHILDREN:
            return [
                DiscoverGroup(id: "recommend", name: "推荐", categories: [
                    DiscoverCategory(id: "recommend", name: "推荐"),
                ]),
                DiscoverGroup(id: "story", name: "故事", categories: [
                    DiscoverCategory(id: "tonghua", name: "童话"),
                    DiscoverCategory(id: "shuqian", name: "睡前故事"),
                    DiscoverCategory(id: "shaoner", name: "少儿"),
                    DiscoverCategory(id: "yuyan", name: "寓言"),
                    DiscoverCategory(id: "huiben", name: "绘本"),
                ]),
                DiscoverGroup(id: "enlighten", name: "启蒙", categories: [
                    DiscoverCategory(id: "erge", name: "儿歌"),
                    DiscoverCategory(id: "qinzi", name: "亲子"),
                    DiscoverCategory(id: "qimeng", name: "启蒙"),
                    DiscoverCategory(id: "yingyu", name: "少儿英语"),
                ]),
            ]
        case SourceRegistry.TINGYOU_WEB:
            let cats = [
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
            return [
                DiscoverGroup(id: "novel", name: "小说", categories: Array(cats[0...3])),
                DiscoverGroup(id: "fantasy", name: "幻想", categories: Array(cats[4...6])),
                DiscoverGroup(id: "other", name: "其他", categories: Array(cats[7...9])),
            ]
        case SourceRegistry.TINGYOU_XIMALAYA:
            let cats = [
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
            return [
                DiscoverGroup(id: "rank", name: "榜单", categories: Array(cats[0...1])),
                DiscoverGroup(id: "fantasy", name: "都市幻想", categories: Array(cats[2...5])),
                DiscoverGroup(id: "humanity", name: "人文", categories: Array(cats[6...12])),
            ]
        case SourceRegistry.TINGYOU_QINGTING:
            let cats = [
                DiscoverCategory(id: "recommend", name: "推荐"),
                DiscoverCategory(id: "new", name: "最新"),
                DiscoverCategory(id: "fantasy", name: "玄幻"),
                DiscoverCategory(id: "love", name: "言情"),
                DiscoverCategory(id: "other", name: "其它"),
            ]
            return [
                DiscoverGroup(id: "rank", name: "榜单", categories: Array(cats[0...1])),
                DiscoverGroup(id: "novel", name: "小说", categories: Array(cats[2...3])),
                DiscoverGroup(id: "other", name: "其他", categories: Array(cats[4...4])),
            ]
        default:
            return []
        }
    }

    /// 各源的原始分类清单（展平三段，顺序与站点导航一致）。
    static func categories(for src: String) -> [DiscoverCategory] {
        groups(for: src).flatMap { $0.categories }
    }

    /// 解析听友FM 分类 id：c<cat>[t<type>] → (catId, typeId)。榜单 section 返回 nil。
    static func parseTingyouCategory(_ id: String) -> (cat: Int, type: Int?)? {
        guard id.hasPrefix("c"), id.count > 1 else { return nil }
        let rest = String(id.dropFirst())
        let parts = rest.split(separator: "t", maxSplits: 1, omittingEmptySubsequences: false)
        guard let cat = Int(parts[0]) else { return nil }
        let type = parts.count > 1 ? Int(parts[1]) : nil
        return (cat, type)
    }

    /// HTML 源分类页 URL（第 page 页，1 基）。
    static func categoryPageURL(cfg: SourceRegistry.MsrcSourceConfig, categoryId: String, page: Int) -> String? {
        guard categoryId.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil else { return nil }
        guard cfg.id == "ting15" else { return nil }
        return "\(cfg.siteBase)/\(categoryId)/index\(max(1, page)).html"
    }
}
