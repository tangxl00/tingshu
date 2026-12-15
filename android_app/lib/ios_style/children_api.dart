import 'models.dart';
import 'source_registry.dart';
import 'tingyou_web_api.dart';

/// 儿童独立音源（v2.3.8）：听友FM 儿童关键词聚合结果，10 个分类各自映射关键词。
/// 数据源为自有云函数 GET /children?page=N&category=X。详情/章节/播放复用 TingyouWebApi。
class ChildrenPage {
  final List<AppAlbum> items;
  final bool hasMore;
  final int total;

  const ChildrenPage({
    required this.items,
    required this.hasMore,
    required this.total,
  });
}

class ChildrenApi {
  ChildrenApi({TingyouWebApi? web}) : _web = web ?? TingyouWebApi();

  final TingyouWebApi _web;

  static int _asInt(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }

  /// 搜索/发现统一走 /children?page=N&category=X，关键词由服务端按分类固定。
  Future<ChildrenPage> search({String category = 'recommend', int page = 1}) async {
    final root = await _web.fetchJson('/children', <String, dynamic>{
      'page': page < 1 ? 1 : page,
      'category': category,
    });
    final rows = (root['albums'] as List? ?? const <dynamic>[])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .map((m) => _web.toAlbum(m, source: SourceRegistry.children))
        .toList();
    final hasMore = root['has_more'] is bool
        ? root['has_more'] as bool
        : rows.isNotEmpty;
    return ChildrenPage(
      items: rows,
      hasMore: hasMore,
      total: _asInt(root['total']),
    );
  }

  Future<AppAlbum?> detail(int albumId) async {
    final a = await _web.detail(albumId);
    return a?.copyWith(source: SourceRegistry.children);
  }

  Future<List<Map<String, dynamic>>> chapters(int albumId) => _web.chapters(albumId);

  /// [chapterIdx] 上游 1-based 序号。
  Future<String> playUrl(int albumId, int chapterIdx) =>
      _web.playUrl(albumId, chapterIdx);

  static const Set<String> categoryIds = <String>{
    'recommend', 'tonghua', 'shuqian', 'shaoner', 'yuyan',
    'huiben', 'erge', 'qinzi', 'qimeng', 'yingyu',
  };

  Future<ChildrenPage> categoryBooks(String categoryId, {int page = 1}) async {
    if (!categoryIds.contains(categoryId)) {
      throw FormatException('unknown children category: $categoryId');
    }
    return search(category: categoryId, page: page);
  }
}
