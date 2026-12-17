import 'dart:convert';

import 'package:dio/dio.dart';

import 'models.dart';
import 'source_registry.dart';

/// 听友FM 网站音源适配器（与 iOS TingyouWebAdapter 对等）。
///
/// 上游 tingyoufm.com/listening-api/* 经自有云函数代理，Header-only API Key：
/// - GET /search?keyword=&page=    → albums[] + has_more + total
/// - GET /detail?albumId=          → 专辑详情
/// - GET /chapters?albumId=        → chapters[]（上游 index 为 1-based）
/// - GET /play?albumId=&chapterIdx= → 音频直链（签名短效，实时取不缓存）
///
/// 分类走关键词搜索口径（上游 category/rank 的分类参数实测无效）。
class TingyouWebPage {
  final List<AppAlbum> items;
  final bool hasMore;
  final int total;
  /// v2.3.9+：albumId → 上游 category_type，供 teller 分离源做分类过滤。
  /// 不改 AppAlbum 模型（避免 16 处构造点回归），仅本适配器链路携带。
  final Map<int, String> categoryTypes;

  const TingyouWebPage({
    required this.items,
    required this.hasMore,
    required this.total,
    this.categoryTypes = const <int, String>{},
  });

  List<AppAlbum> filterByType(String type) =>
      items.where((a) => (categoryTypes[a.albumId] ?? '未分类') == type).toList();
}

class TingyouWebApi {
  TingyouWebApi({Dio? dio})
      : _dio = dio ?? Dio(BaseOptions(
          baseUrl:
              'https://tingshu-d2gjera4688800c8e-1519991450.ap-shanghai.app.tcloudbase.com/children-audio',
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
          headers: const {
            'X-API-Key': 'aIGrX3xQ-5fcqHZWBTzsWXc-',
            'Accept': 'application/json',
          },
        ));

  final Dio _dio;

  /// 分类 id → 搜索关键词；与 iOS TingyouWebAdapter.categoryKeywords 逐项一致。
  static const Map<String, String> categoryKeywords = <String, String>{
    'novel': '有声小说',
    'children': '儿童故事',
    'history': '历史',
    'mystery': '悬疑',
    'xuanhuan': '玄幻',
    'wuxia': '武侠',
    'urban': '都市',
    'pingshu': '评书',
    'romance': '言情',
    'scifi': '科幻',
  };

  static int _asInt(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }

  Map<String, dynamic> _asJsonMap(Object? body) {
    if (body is Map<String, dynamic>) return body;
    if (body is Map) return Map<String, dynamic>.from(body);
    if (body is String && body.isNotEmpty) {
      final decoded = jsonDecode(body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    return <String, dynamic>{};
  }

  AppAlbum toAlbum(Map<String, dynamic> m, {String source = SourceRegistry.tingyouWeb}) => AppAlbum(
        albumId: _asInt(m['id']),
        title: '${m['title'] ?? ''}',
        author: m['author'] as String?,
        teller: m['teller'] as String?,
        coverUrl: m['cover_url'] as String?,
        intro: m['intro'] as String?,
        chapterCount: m['chapter_count'] == null ? null : _asInt(m['chapter_count']),
        available: true,
        source: source,
        detailPath: '${m['id'] ?? ''}',
      );

  Future<Map<String, dynamic>> fetchJson(String path, Map<String, dynamic> query) async {
    final resp = await _dio.get<dynamic>(path, queryParameters: query);
    return _asJsonMap(resp.data);
  }

  /// 搜索（支持真实分页）。
  /// v2.3.9：tellerFilter 非空时按 teller 包含匹配；sourceOverride 改写 Album.source。
  Future<TingyouWebPage> search(String keyword, {int page = 1,
    String? tellerFilter, String? sourceOverride}) async {
    final root = await fetchJson('/search', <String, dynamic>{
      'keyword': keyword,
      'page': page < 1 ? 1 : page,
    });
    final raw = (root['albums'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    var rows = raw
        .map((m) => toAlbum(m, source: sourceOverride ?? SourceRegistry.tingyouWeb))
        .toList();
    final types = <int, String>{
      for (final m in raw)
        _asInt(m['id']): (m['category_type'] as String?) ?? '未分类',
    };
    if (tellerFilter != null && tellerFilter.isNotEmpty) {
      rows = rows.where((a) => (a.teller ?? '').contains(tellerFilter)).toList();
    }
    final hasMore = root['has_more'] is bool
        ? root['has_more'] as bool
        : rows.isNotEmpty;
    return TingyouWebPage(
      items: rows,
      hasMore: hasMore,
      total: _asInt(root['total']),
      categoryTypes: types,
    );
  }

  Future<AppAlbum?> detail(int albumId) async {
    final root = await fetchJson('/detail', <String, dynamic>{'albumId': '$albumId'});
    if (root.isEmpty) return null;
    return toAlbum(root);
  }

  /// 返回上游章节：index 为 1-based，title/duration 原样。
  Future<List<Map<String, dynamic>>> chapters(int albumId) async {
    final root = await fetchJson('/chapters', <String, dynamic>{'albumId': '$albumId'});
    return (root['chapters'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// - [chapterIdx] 上游 1-based 序号。
  Future<String> playUrl(int albumId, int chapterIdx) async {
    final root = await fetchJson('/play', <String, dynamic>{
      'albumId': '$albumId',
      'chapterIdx': chapterIdx,
    });
    final url = root['url'] as String? ?? '';
    if (url.isEmpty) throw FormatException('tingyou-web play_url missing');
    return url;
  }

  Future<TingyouWebPage> categoryBooks(String categoryId, {int page = 1}) async {
    final keyword = categoryKeywords[categoryId];
    if (keyword == null) throw FormatException('unknown category: $categoryId');
    return search(keyword, page: page);
  }
}
