import 'models.dart';
import 'source_registry.dart';
import 'tingyou_web_api.dart';

/// v2.3.9 · 听友FM 按 teller 分离的喜马拉雅 / 蜻蜓FM 音源。
/// 与 TingyouWebApi 同源，区别仅在搜索用平台词作关键词 + teller 二次过滤；
/// 详情 / 章节 / 播放完全复用 TingyouWebApi。
///
/// 实测（2026-12-16）：upstream listening-api/search 为精确关键词匹配——
///   "喜马拉雅" → total≈151，teller 含词≈10/10；"蜻蜓" → total≈9，含词≈5/9；
/// 组合词（如「喜马拉雅 有声小说」）返回 0，故分类退化为平台词搜索分页。
class TingyouTellerApi {
  TingyouTellerApi({TingyouWebApi? web, required this.source,
    required this.keyword, required this.tellerToken})
      : _web = web ?? TingyouWebApi();

  final TingyouWebApi _web;
  final String source;
  final String keyword;
  final String tellerToken;

  Future<TingyouWebPage> search({int page = 1}) =>
      _web.search(keyword, page: page, tellerFilter: tellerToken, sourceOverride: source);

  Future<AppAlbum?> detail(int albumId) async {
    final a = await _web.fetchJson('/detail', <String, dynamic>{'albumId': '$albumId'});
    if (a.isEmpty) return null;
    return _web.toAlbum(a, source: source);
  }

  Future<List<Map<String, dynamic>>> chapters(int albumId) => _web.chapters(albumId);

  Future<String> playUrl(int albumId, int chapterIdx) => _web.playUrl(albumId, chapterIdx);
}
