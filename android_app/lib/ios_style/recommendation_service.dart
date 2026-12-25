import 'models.dart';

/// v2.0.10：详情页相关推荐 + 榜单 / 搜索发现数据（纯本地，无音源接口依赖）。
/// 与 iOS RecommendationService 对等：按作者/播音/音源/分类匹配打分。
class RecommendationService {
  /// 候选书（统一收藏与历史的展示载体）
  final String src;
  final int albumId;
  final String title;
  final String? author;
  final String? teller;
  final String? category;
  final String? coverUrl;
  final int? playCount;

  const RecommendationService({
    required this.src,
    required this.albumId,
    required this.title,
    this.author,
    this.teller,
    this.category,
    this.coverUrl,
    this.playCount,
  });

  String get id => '${src}_$albumId';

  AppAlbum toAlbum() => AppAlbum(
        albumId: albumId,
        title: title,
        author: author,
        teller: teller,
        coverUrl: coverUrl,
        playCount: playCount,
        source: src,
      );

  /// 相关推荐打分：同作者 +3，同播音 +2，同音源 +1，同分类 +1。
  static List<RecommendationService> related({
    required RecommendationService album,
    required List<RecommendationService> candidates,
    int limit = 5,
  }) {
    final scored = <(RecommendationService, int)>[];
    for (final c in candidates) {
      if (c.id == album.id) continue;
      var score = 0;
      if (album.author != null && c.author == album.author && album.author!.isNotEmpty) score += 3;
      if (album.teller != null && c.teller == album.teller && album.teller!.isNotEmpty) score += 2;
      if (album.src == c.src) score += 1;
      if (album.category != null && c.category == album.category &&
          album.category!.isNotEmpty) {
        score += 1;
      }
      if (score > 0) scored.add((c, score));
    }
    scored.sort((a, b) {
      final byScore = b.$2.compareTo(a.$2);
      return byScore != 0 ? byScore : a.$1.title.compareTo(b.$1.title);
    });
    return scored.take(limit).map((e) => e.$1).toList();
  }

  /// 热播榜：按 playCount 降序取前 limit。
  static List<RecommendationService> hotRank(List<RecommendationService> candidates,
      {int limit = 10}) {
    final sorted = List<RecommendationService>.from(candidates)
      ..sort((a, b) => (b.playCount ?? 0).compareTo(a.playCount ?? 0));
    return sorted.take(limit).toList();
  }

  /// 搜索空态默认发现词（与 iOS 同清单）。
  static const List<String> defaultDiscoveryKeywords = [
    '有声小说', '评书', '广播剧', '悬疑推理', '玄幻仙侠', '名著悦读',
  ];

  // v2.0.12 热播 Tab 四榜单（与 iOS RecommendationService.RankTab 对等）

  /// 榜单分类：顺序 = UI 顺序，双端必须一致。
  static const List<RankTabDef> rankTabs = [
    RankTabDef('hot', '热播榜', 'hot', false),
    RankTabDef('new', '上升榜', 'new', false),
    RankTabDef('finished', '完本榜', 'hot', true),
    RankTabDef('serial', '追更榜', 'serial', false),
  ];

  /// 完本榜过滤：保留 status==0（已完结），缺失视为非完本不展示。
  static List<AppAlbum> finishedOnly(List<AppAlbum> albums) =>
      albums.where((a) => a.status == 0).toList();
}

/// 热播榜单元定义（id / 显示名 / 实际请求 section / 是否本地过滤完本）。
class RankTabDef {
  final String id;
  final String title;
  final String section;
  final bool filtersFinished;
  const RankTabDef(this.id, this.title, this.section, this.filtersFinished);
}
