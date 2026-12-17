import 'models.dart';
import 'source_registry.dart';
import 'tingyou_web_api.dart';

/// v2.3.9 · 听友FM 按 teller 分离的喜马拉雅 / 蜻蜓FM 音源。
/// 与 TingyouWebApi 同源，区别仅在搜索用平台词作关键词 + teller 二次过滤；
/// 详情 / 章节 / 播放完全复用 TingyouWebApi。
///
/// 分类丰富（v2.3.9+）：上游 category_type 有真实分布但组合词搜索为 0，
/// 故按「平台词分页 → category_type 客户端过滤 + 内存缓存」实现，
/// 与 iOS TingyouTellerAdapter 逐项一致。
class TingyouTellerApi {
  TingyouTellerApi({TingyouWebApi? web, required this.source,
    required this.keyword, required this.tellerToken})
      : _web = web ?? TingyouWebApi();

  final TingyouWebApi _web;
  final String source;
  final String keyword;
  final String tellerToken;

  /// 分类 id → category_type（与 iOS ximalayaCategoryTypes / qingtingCategoryTypes 一致）。
  static const Map<String, String> ximalayaTypes = <String, String>{
    'urban': '都市现代', 'fantasy': '玄幻奇幻', 'mystery': '悬疑灵异',
    'apocalypse': '末世', 'history': '历史架空', 'romance': '古代言情',
    'military': '历史军事', 'female': '女生爱听', 'love': '言情通俗',
    'xianxia': '仙侠修仙', 'other': '未分类',
  };
  static const Map<String, String> qingtingTypes = <String, String>{
    'fantasy': '玄幻奇幻', 'love': '言情通俗', 'other': '未分类',
  };

  static final Map<String, TingyouWebPage> _cache = <String, TingyouWebPage>{};

  Future<TingyouWebPage> search({int page = 1}) =>
      _web.search(keyword, page: page, tellerFilter: tellerToken, sourceOverride: source);

  /// 首次调用扫描平台词全部页并缓存，后续分类切换零网络。
  Future<TingyouWebPage> _allPages(int maxPages) async {
    final hit = _cache[source];
    if (hit != null) return hit;
    final items = <AppAlbum>[];
    final types = <int, String>{};
    final seen = <int>{};
    for (var page = 1; page <= maxPages; page++) {
      final r = await search(page: page);
      if (r.items.isEmpty) break;
      for (final a in r.items) {
        if (seen.contains(a.albumId)) continue;
        seen.add(a.albumId);
        items.add(a);
      }
      types.addAll(r.categoryTypes);
      if (!r.hasMore) break;
    }
    final all = TingyouWebPage(items: items, hasMore: false,
      total: items.length, categoryTypes: types);
    _cache[source] = all;
    return all;
  }

  Future<TingyouWebPage> categoryBooks(String categoryId, {int page = 1,
    Map<String, String>? typeMap, int maxPages = 1}) async {
    if (categoryId == 'recommend' || categoryId == 'new') return search(page: page);
    final types = typeMap ?? (source == SourceRegistry.tingyouXimalaya
        ? ximalayaTypes : qingtingTypes);
    final type = types[categoryId];
    if (type == null) throw FormatException('unknown teller category: $categoryId');
    final all = await _allPages(maxPages);
    final matched = all.filterByType(type);
    const size = 10;
    final start = (page < 1 ? 0 : page - 1) * size;
    if (start >= matched.length) {
      return TingyouWebPage(items: const <AppAlbum>[], hasMore: false, total: matched.length);
    }
    final end = start + size > matched.length ? matched.length : start + size;
    return TingyouWebPage(items: matched.sublist(start, end),
      hasMore: end < matched.length, total: matched.length,
      categoryTypes: all.categoryTypes);
  }

  Future<AppAlbum?> detail(int albumId) async {
    final a = await _web.fetchJson('/detail', <String, dynamic>{'albumId': '$albumId'});
    if (a.isEmpty) return null;
    return _web.toAlbum(a, source: source);
  }

  Future<List<Map<String, dynamic>>> chapters(int albumId) => _web.chapters(albumId);

  Future<String> playUrl(int albumId, int chapterIdx) => _web.playUrl(albumId, chapterIdx);
}
