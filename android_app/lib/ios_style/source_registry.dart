/// 音源注册表：与 iOS SourceRegistry / DiscoverCatalog / BiliCategories 对齐。

class SourceRegistry {
  static const String tingyou = 'tingyou';
  static const String bili = 'bili';
  static const String importSource = 'import';
  /// v2.0.2：悦听有声书（ytysxs.com）重新接入——独立适配器 + 本地索引。
  static const String ytysxs = 'ytysxs';
  /// v2.0.13：蜻蜓FM（webapi + SSR 分类页，付费内容只提示不绕过）。
  /// v2.2.4：旧链路仅做存量书架兼容，不再进入搜索/发现/音源管理可选清单。
  static const String qingting = 'qingting';
  /// v2.2.4：喜马拉雅（唔语同款公开链路）。
  static const String ximalaya = 'ximalaya';
  /// v2.2.4：唔语蜻蜓FM 入口，复用已验证 qtfm.cn 链路。
  static const String wuyuQingting = 'wuyu_qingting';
  /// v2.3.8：听友FM 网站音源（tingyoufm.com/listening-api，经自有云函数代理）。
  static const String tingyouWeb = 'tingyou_web';
  /// v2.3.8：儿童独立音源（听友FM 儿童故事 + 儿童 双关键词聚合）。
  static const String children = 'children';
  /// v2.3.9：听友FM 按 teller 分离的喜马拉雅/蜻蜓FM 音源。
  static const String tingyouXimalaya = 'tingyou_ximalaya';
  static const String tingyouQingting = 'tingyou_qingting';

  /// v2.3.9：唔语解析源 ximalaya / wuyuQingting 已从清单移除（云手机搁置），
  /// 适配器 / 路由 / 播放 / 常量全部保留，日后恢复只需把两常量加回本清单。
  static const List<String> searchSources = [
    tingyou, bili, ytysxs, tingyouWeb, children, tingyouXimalaya, tingyouQingting
  ];

  /// v2.1.3：发现页可选音源唯一真源（用户要求「加入音源后，要在发现页可以
  /// 进行音源的选择」，写在代码里长期执行）。接入新音源时只改这一处 +
  /// DiscoverCatalog 补分类，双端下拉自动可选；禁止在 discover_screen.dart 的
  /// _browseSources 里逐源手写 if（蜻蜓FM v2.0.13 接入时漏掉下拉项的教训）。
  /// 与 iOS SourceRegistry.discoverSources 必须逐项一致（守卫测试校验）。
  static const List<String> discoverSources = [
    tingyou, bili, ytysxs, children, tingyouXimalaya, tingyouQingting
  ];

  /// v2.2.6：需授权码才显示的音源（喜马拉雅 / 蜻蜓FM）。
  static const Set<String> gatedSources = {ximalaya, wuyuQingting};

  /// v2.2.6：授权码解锁快照——仅在 App 启动时读取一次 token 是否存在，
  /// 用户粘贴授权码后本次运行不立即改变音源显隐，重启 App 才刷新（用户要求）。
  /// token 本身持久化在 GatewayTokenStore，输入一次永久有效。
  /// 默认 true：单元测试不经过 bootstrap，清单守卫仍按全量五源校验；
  /// 真机冷启动由 bootstrap 调用 snapshotAuthAtLaunch 覆盖为真实授权状态。
  static bool _authUnlocked = true;
  static void snapshotAuthAtLaunch(bool unlocked) => _authUnlocked = unlocked;
  static bool get authUnlocked => _authUnlocked;

  /// 发现页实际展示的音源：未解锁时剔除 gatedSources。
  static List<String> get visibleDiscoverSources => _authUnlocked
      ? discoverSources
      : discoverSources.where((s) => !gatedSources.contains(s)).toList();

  /// 搜索聚合实际使用的音源：未解锁时剔除 gatedSources。
  static List<String> visible(List<String> sources) => _authUnlocked
      ? sources
      : sources.where((s) => !gatedSources.contains(s)).toList();

  static String displayName(String src) {
    switch (src) {
      case tingyou:
        return '听友FM';
      case bili:
        return 'B站';
      case ytysxs:
        return '悦听';
      case qingting:
        return '蜻蜓FM'; // 存量书架兼容，不进入可选清单
      case ximalaya:
        return '喜马拉雅';
      case wuyuQingting:
        return '蜻蜓FM';
      case tingyouWeb:
        return '听友FM网站';
      case children:
        return '儿童';
      case tingyouXimalaya:
        return '喜马拉雅';
      case tingyouQingting:
        return '蜻蜓FM';
      case importSource:
        return '导入';
      default:
        return src;
    }
  }
}

class DiscoverCategory {
  final String id;
  final String name;
  final String? keyword;
  final String? order;

  const DiscoverCategory(this.id, this.name, {this.keyword, this.order});
}

class DiscoverCatalog {
  static const Map<String, List<DiscoverCategory>> _categories = {
    SourceRegistry.tingyou: [
      DiscoverCategory('recommend', '推荐'),
      DiscoverCategory('new', '最新'),
      DiscoverCategory('hot', '热门'),
      DiscoverCategory('serial', '连载'),
      DiscoverCategory('story', '评书'),
    ],
    SourceRegistry.bili: [
      DiscoverCategory('hot', '热门推荐', keyword: '有声小说', order: 'click'),
      DiscoverCategory('radio', '广播剧', keyword: '广播剧', order: 'totalrank'),
      DiscoverCategory('pingshu', '评书相声', keyword: '评书', order: 'totalrank'),
      DiscoverCategory('mystery', '悬疑推理', keyword: '悬疑推理有声小说', order: 'totalrank'),
      DiscoverCategory('xuanhuan', '玄幻仙侠', keyword: '玄幻仙侠有声小说', order: 'totalrank'),
      DiscoverCategory('classic', '名著悦读', keyword: '名著有声书', order: 'totalrank'),
    ],
    // v2.0.2 · 悦听站点原始分类（数据走本地索引，零网络）
    SourceRegistry.ytysxs: [
      DiscoverCategory('yanqing', '言情'),
      DiscoverCategory('xianxia', '仙侠'),
      DiscoverCategory('xuanhuan', '玄幻'),
      DiscoverCategory('lishi', '历史'),
      DiscoverCategory('dushi', '都市'),
      DiscoverCategory('qihuan', '奇幻'),
      DiscoverCategory('wuxia', '武侠'),
      DiscoverCategory('kehuan', '科幻'),
      DiscoverCategory('junshi', '军事'),
      DiscoverCategory('kbly', '恐怖灵异'),
    ],
    // v2.0.13 · 蜻蜓FM 站点原始分类（m.qtfm.cn 首页 SSR recSecList 实测 8 个）
    // v2.2.4：旧 qingting 保留仅供存量书架路由；可选入口切到 wuyuQingting。
    SourceRegistry.qingting: [
      DiscoverCategory('521', '小说'),
      DiscoverCategory('1599', '儿童故事'),
      DiscoverCategory('3613', '文化'),
      DiscoverCategory('529', '情感故事'),
      DiscoverCategory('537', '教育'),
      DiscoverCategory('531', '历史'),
      DiscoverCategory('3251', '脱口秀'),
      DiscoverCategory('3496', '评书'),
    ],
    // v2.3.9：唔语 wuyuQingting 入口已移除（保留 qingting 供存量书架路由）。
    // v2.3.9：唔语 ximalaya 分类入口已移除（适配器/路由保留）。
    // v2.3.8：上游 category/rank 的分类参数实测无效，分类走关键词搜索。
    // v2.3.8 优化：儿童独立音源扩展为 10 个儿童分类，各自映射上游精准关键词。
    SourceRegistry.children: [
      DiscoverCategory('recommend', '推荐'),
      DiscoverCategory('tonghua', '童话'),
      DiscoverCategory('shuqian', '睡前故事'),
      DiscoverCategory('shaoner', '少儿'),
      DiscoverCategory('yuyan', '寓言'),
      DiscoverCategory('huiben', '绘本'),
      DiscoverCategory('erge', '儿歌'),
      DiscoverCategory('qinzi', '亲子'),
      DiscoverCategory('qimeng', '启蒙'),
      DiscoverCategory('yingyu', '少儿英语'),
    ],
    // v2.3.9+：按上游 category_type 真实分布扩展（组合词搜索为 0，
    // 平台词分页后客户端过滤；映射见 TingyouTellerApi.ximalayaTypes）。
    SourceRegistry.tingyouXimalaya: [
      DiscoverCategory('recommend', '推荐'),
      DiscoverCategory('new', '最新'),
      DiscoverCategory('urban', '都市'),
      DiscoverCategory('fantasy', '玄幻'),
      DiscoverCategory('mystery', '悬疑'),
      DiscoverCategory('apocalypse', '末世'),
      DiscoverCategory('history', '历史'),
      DiscoverCategory('romance', '言情'),
      DiscoverCategory('military', '军事'),
      DiscoverCategory('female', '女生'),
      DiscoverCategory('love', '爱情'),
      DiscoverCategory('xianxia', '仙侠'),
      DiscoverCategory('other', '其它'),
    ],
    // 蜻蜓 teller 命中仅 5 条（玄幻/言情/未分类），只列有数据的类。
    SourceRegistry.tingyouQingting: [
      DiscoverCategory('recommend', '推荐'),
      DiscoverCategory('new', '最新'),
      DiscoverCategory('fantasy', '玄幻'),
      DiscoverCategory('love', '言情'),
      DiscoverCategory('other', '其它'),
    ],
    SourceRegistry.tingyouWeb: [
      DiscoverCategory('novel', '有声小说'),
      DiscoverCategory('children', '儿童故事'),
      DiscoverCategory('history', '历史'),
      DiscoverCategory('mystery', '悬疑推理'),
      DiscoverCategory('xuanhuan', '玄幻'),
      DiscoverCategory('wuxia', '武侠'),
      DiscoverCategory('urban', '都市'),
      DiscoverCategory('pingshu', '评书'),
      DiscoverCategory('romance', '言情'),
      DiscoverCategory('scifi', '科幻'),
    ],
  };

  static List<DiscoverCategory> categories(String source) {
    return _categories[source] ?? const [];
  }

  static DiscoverCategory? find(String source, String id) {
    for (final c in categories(source)) {
      if (c.id == id) return c;
    }
    return null;
  }
}

/// iOS ChapterTitleFormatting.hasOwnIndex 的对等实现。
bool chapterTitleHasOwnIndex(String title) {
  final t = title.trim();
  if (t.isEmpty) return false;
  final patterns = <RegExp>[
    RegExp(r'^第\s*[0-9０-９一二三四五六七八九十百千零两]+\s*[集章节回部篇]'),
    RegExp(r'^\s*[Pp]\s*\d+\b'),
    RegExp(r'^\s*\d+\s*[\.、：:)]'),
    RegExp(r'^Episode\s*\d+', caseSensitive: false),
    RegExp(r'^Vol\.?\s*\d+', caseSensitive: false),
  ];
  return patterns.any((r) => r.hasMatch(t));
}
