import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/network/api_config.dart';
import '../core/network/bili_client.dart';
import '../models/audio_stream.dart';
import '../models/book.dart';
import '../services/bili_api.dart';
import '../services/wuyu_gateway.dart';
import 'models.dart';
import 'qingting_api.dart';
import 'source_registry.dart';
import 'tingyou_api.dart';
import 'ximalaya_api.dart';
import 'tingyou_web_api.dart';
import 'children_api.dart';
import 'tingyou_teller_api.dart';
import 'ytysxs_source.dart';

/// v2.5.8 · B站「热门推荐」改为 3 个大IP混排，与 iOS BiliHotIPs 同构。
/// 冷启动 / 每次切到 B站音源调用 rotate() 换一组；同组翻页稳定，避免串书单。
/// 缓存键带 cacheToken，新旧会话不复用。
class BiliHotIps {
  static const List<String> keywords = <String>[
    '盗墓笔记 有声小说',
    '凡人修仙传 有声小说',
    '斗破苍穹 有声小说',
    '斗罗大陆 有声小说',
    '鬼吹灯 有声小说',
    '遮天 有声小说',
    '完美世界 有声小说',
    '庆余年 有声小说',
  ];

  static const int mixSize = 3;

  static final Random _random = Random();
  static List<int> _currentIndices = <int>[];
  static String _lastSignature = '';

  static void rotate() {
    final next = _makeMix(excluding: _lastSignature);
    _currentIndices = next;
    _lastSignature = signatureOf(next);
  }

  static List<String> currentMix() {
    if (_currentIndices.isEmpty) {
      _currentIndices = _makeMix(excluding: _lastSignature);
      _lastSignature = signatureOf(_currentIndices);
    }
    return _currentIndices.map((i) => keywords[i]).toList();
  }

  static String get cacheToken {
    if (_currentIndices.isEmpty) {
      _currentIndices = _makeMix(excluding: _lastSignature);
      _lastSignature = signatureOf(_currentIndices);
    }
    return _currentIndices.join('-');
  }

  static String signatureOf(List<int> indices) => indices.join('-');

  static List<int> _makeMix({required String excluding}) {
    final indices = List<int>.generate(keywords.length, (i) => i)
      ..shuffle(_random);
    var candidate = indices.take(mixSize).toList();
    var tries = 0;
    while (signatureOf(candidate) == excluding && tries < 8) {
      indices.shuffle(_random);
      candidate = indices.take(mixSize).toList();
      tries++;
    }
    if (signatureOf(candidate) == excluding) {
      candidate = indices.skip(mixSize).take(mixSize).toList();
    }
    return candidate..sort();
  }
}

class AggregateOutcome {
  final List<AppAlbum> albums;
  final List<String> failedSources;

  const AggregateOutcome({
    required this.albums,
    required this.failedSources,
  });

  bool get allFailed => albums.isEmpty && failedSources.isNotEmpty;
}

/// 多音源路由：search / detail / chapters / playUrl / discoverCategory
/// 五条链路全部按 source 路由，与 iOS SourceRouter 一一对应。
class SourceRouter {
  static final lastSearchMs=<String,int>{};
  SourceRouter({
    TingYouApi? tingyou,
    BiliApi? bili,
    YtysxsSource? ytysxs,
    QingtingApi? qingting,
    QingtingApi? wuyuQingting,
    XimalayaApi? ximalaya,
    TingyouWebApi? tingyouWeb,
    ChildrenApi? children,
    TingyouTellerApi? tingyouXimalaya,
    TingyouTellerApi? tingyouQingting,
    WuyuGateway? gateway,
    List<ImportedBook> Function()? importedBooks,
  })  : _tingyou = tingyou ?? TingYouApi(),
        _bili = bili ?? BiliApi.instance,
        _ytysxs = ytysxs ?? YtysxsSource(),
        _qingting = qingting ?? QingtingApi(source: SourceRegistry.qingting),
        _wuyuQingting = wuyuQingting ??
            QingtingApi(source: SourceRegistry.wuyuQingting),
        _ximalaya = ximalaya ?? XimalayaApi(),
        _tingyouWeb = tingyouWeb ?? TingyouWebApi(),
        _children = children ?? ChildrenApi(),
        _tingyouXimalaya = tingyouXimalaya ?? TingyouTellerApi(
          source: SourceRegistry.tingyouXimalaya, keyword: '喜马拉雅', tellerToken: '喜马拉雅'),
        _tingyouQingting = tingyouQingting ?? TingyouTellerApi(
          source: SourceRegistry.tingyouQingting, keyword: '蜻蜓', tellerToken: '蜻蜓'),
        _gateway = gateway ?? WuyuGateway(),
        _importedBooks = importedBooks;

  final TingYouApi _tingyou;
  final BiliApi _bili;
  final YtysxsSource _ytysxs;
  final QingtingApi _qingting;
  final QingtingApi _wuyuQingting;
  final XimalayaApi _ximalaya;
  final TingyouWebApi _tingyouWeb;
  final ChildrenApi _children;
  final TingyouTellerApi _tingyouXimalaya;
  final TingyouTellerApi _tingyouQingting;
  final WuyuGateway _gateway;
  final List<ImportedBook> Function()? _importedBooks;

  AppAlbum _albumFromYtysxs(YtysxsIndexRow r) => AppAlbum(
        albumId: r.bookId,
        title: r.title,
        coverUrl: r.cover,
        playCount: r.views > 0 ? r.views : null,
        available: true,
        source: SourceRegistry.ytysxs,
        detailPath: '${r.bookId}',
      );

  /// B站 albumId 稳定哈希（FNV-1a 64），与 iOS SourceRouter.biliAlbumId 一致。
  static int biliAlbumId(String bvid) {
    // FNV-1a 64：Dart int 为有符号 64 位，故用 BigInt 计算后映射回 int。
    final modulus = BigInt.one << 64;
    final prime = BigInt.parse('0x100000001b3');
    var hash = BigInt.parse('0xcbf29ce484222325');
    for (final unit in bvid.codeUnits) {
      hash = ((hash ^ BigInt.from(unit)) * prime) % modulus;
    }
    if (hash >= (BigInt.one << 63)) hash -= modulus;
    return hash.toInt();
  }

  AppAlbum _albumFromBili(Book b) => AppAlbum(
        albumId: biliAlbumId(b.bvid),
        title: b.cleanTitle,
        author: b.author.isNotEmpty ? b.author : null,
        coverUrl: b.pic.isEmpty ? null : b.pic,
        intro: b.desc.isEmpty ? null : b.desc,
        chapterCount: b.pages,
        playCount: b.play,
        available: true,
        source: SourceRegistry.bili,
        detailPath: b.bvid,
      );

  Future<List<AppAlbum>> search(String source, String keyword) async {
    switch (source) {
      case SourceRegistry.tingyou:
        return (await _tingyou.search(keyword: keyword)).items;
      case SourceRegistry.bili:
        final books = await _bili.search(keyword);
        return books.map(_albumFromBili).toList();
      case SourceRegistry.ytysxs:
        // v2.0.2：本地索引搜索，零网络——规避站内搜索滑块验证
        return (await _ytysxs.search(keyword)).map(_albumFromYtysxs).toList();
      case SourceRegistry.qingting:
        // v2.0.13：旧蜻蜓FM 仅存量书架兼容
        return _qingting.search(keyword);
      case SourceRegistry.wuyuQingting:
        // v2.2.4：唔语蜻蜓FM 新入口，同链路新 source 标记
        return _wuyuQingting.search(keyword);
      case SourceRegistry.ximalaya:
        return _ximalaya.search(keyword);
      case SourceRegistry.tingyouWeb:
        return (await _tingyouWeb.search(keyword)).items;
      case SourceRegistry.children:
        // 儿童音源关键词由服务端固定，忽略外部 keyword。
        return (await _children.search()).items;
      case SourceRegistry.tingyouXimalaya:
        return (await _tingyouXimalaya.search()).items;
      case SourceRegistry.tingyouQingting:
        return (await _tingyouQingting.search()).items;
      case SourceRegistry.importSource:
        final kw = keyword.trim().toLowerCase();
        return (_importedBooks?.call() ?? const <ImportedBook>[])
            .where((b) => b.title.toLowerCase().contains(kw))
            .map((b) => b.toAlbum())
            .toList();
      default:
        throw ApiException('未知音源：$source');
    }
  }

  /// 聚合搜索：先到的源先上屏；失败源如实列出，不拖垮整体。
  Future<AggregateOutcome> aggregateSearch(
    String keyword,
    List<String> enabledSources, {
    void Function(AggregateOutcome partial)? onPartial,
  }) async {
    final merged = <String, AppAlbum>{};
    final failed = <String>[];

    void emit() {
      onPartial?.call(AggregateOutcome(
        albums: merged.values.toList(),
        failedSources: List<String>.from(failed),
      ));
    }

    await Future.wait(enabledSources.map((src) async {
      try {
        final timer=Stopwatch()..start();
        final items = await search(src, keyword).timeout(const Duration(seconds: 20));
        lastSearchMs[src]=timer.elapsedMilliseconds;
        for (final item in items) {
          merged.putIfAbsent(item.key, () => item);
        }
        emit();
      } catch (e) {
        debugPrint('[SourceRouter] search $src failed: $e');
        lastSearchMs[src]=-1;
        failed.add(SourceRegistry.displayName(src));
        emit();
      }
    }));

    return AggregateOutcome(
      albums: merged.values.toList(),
      failedSources: failed,
    );
  }

  Future<AppAlbum?> albumDetail(AppAlbum album) async {
    switch (album.source) {
      case SourceRegistry.tingyou:
        return _tingyou.detail(album.albumId);
      case SourceRegistry.bili:
        final id = album.detailPath;
        if (id == null || id.isEmpty) return null;
        final book = await _bili.detail(id);
        return _albumFromBili(book).copyWith(
          chapterCount: book.chapters?.length ?? book.pages,
        );
      case SourceRegistry.ytysxs:
        // 悦听加速 #4：网络失败时用随包索引补标题/封面（零网络），标 available=false，
        // 页面不再整块报错；章节区保留 loading / 错误态，用户可下拉重试。
        try {
          final d = await _ytysxs.detail(album.albumId);
          return album.copyWith(
            title: d.title.isEmpty ? album.title : d.title,
            coverUrl: d.cover ?? album.coverUrl,
            intro: d.intro ?? album.intro,
          );
        } catch (_) {
          final row = await _ytysxs.indexRow(album.albumId);
          if (row == null) rethrow;
          return album.copyWith(
            title: row.title.isEmpty ? album.title : row.title,
            coverUrl: row.cover ?? album.coverUrl,
            available: false,
          );
        }
      case SourceRegistry.qingting:
        return _qingting.detail(album.albumId);
      case SourceRegistry.wuyuQingting:
        return _wuyuQingting.detail(album.albumId);
      case SourceRegistry.ximalaya:
        return _ximalaya.detail(album.albumId);
      case SourceRegistry.tingyouWeb:
        return _tingyouWeb.detail(album.albumId);
      case SourceRegistry.children:
        return _children.detail(album.albumId);
      case SourceRegistry.tingyouXimalaya:
        return _tingyouXimalaya.detail(album.albumId);
      case SourceRegistry.tingyouQingting:
        return _tingyouQingting.detail(album.albumId);
      case SourceRegistry.importSource:
        final books = _importedBooks?.call() ?? const <ImportedBook>[];
        for (final b in books) {
          if (b.id == album.albumId) return b.toAlbum();
        }
        return null;
      default:
        return null;
    }
  }

  Future<List<AppChapter>> chapters(AppAlbum album, {bool forceRefresh = false}) async {
    switch (album.source) {
      case SourceRegistry.tingyou:
        return _tingyou.chapters(album.albumId);
      case SourceRegistry.bili:
        final bvid = album.detailPath;
        if (bvid == null || bvid.isEmpty) return const [];
        // 与 iOS playablePages 链路一致：优先 pagelist，失败回落 view。
        final pages = await _bili.pageList(bvid);
        return pages
            .map((p) => AppChapter(
                  chapterId: p.cid,
                  index: p.page - 1,
                  title: p.part,
                  durationSec: p.duration > 0 ? p.duration : null,
                ))
            .toList();
      case SourceRegistry.ytysxs:
        // v2.0.2：AudioIgniter playlist JSON → tracks（chapterId 用稳定序号）
        // 悦听加速 #1：先命中内存/24h 磁盘缓存；下拉刷新先失效再重拉。
        if (forceRefresh) await _ytysxs.invalidate(album.albumId);
        final tracks = await _ytysxs.chapters(album.albumId, forceRefresh: forceRefresh);
        return tracks
            .asMap()
            .entries
            .map((e) => AppChapter(
                  chapterId: e.key + 1,
                  index: e.key,
                  title: e.value.title,
                ))
            .toList();
      case SourceRegistry.qingting:
        // v2.0.13：站点节目列表，chapterId=programId；收费章节正常展示，播放时提示。
        return _qingting.chapters(album.albumId);
      case SourceRegistry.wuyuQingting:
        return _wuyuQingting.chapters(album.albumId);
      case SourceRegistry.ximalaya:
        // v2.2.4：chapterId = trackId，index 0 基。
        return _ximalaya.chapters(album.albumId);
      case SourceRegistry.children:
        final rows = await _children.chapters(album.albumId);
        return rows.asMap().entries.map((e) => AppChapter(
              chapterId: (e.value['index'] as num?)?.toInt() ?? e.key + 1,
              index: e.key,
              title: '${e.value['title'] ?? ''}',
              durationSec: (e.value['duration'] as num?)?.toInt(),
            )).toList();
      case SourceRegistry.tingyouWeb:
      case SourceRegistry.tingyouXimalaya:
      case SourceRegistry.tingyouQingting:
        final rows = await _tingyouWeb.chapters(album.albumId);
        return rows.asMap().entries.map((e) => AppChapter(
              chapterId: (e.value['index'] as num?)?.toInt() ?? e.key + 1,
              index: e.key,
              title: '${e.value['title'] ?? ''}',
              durationSec: (e.value['duration'] as num?)?.toInt(),
            )).toList();
      case SourceRegistry.importSource:
        final books = _importedBooks?.call() ?? const <ImportedBook>[];
        for (final b in books) {
          if (b.id == album.albumId) return b.chapters;
        }
        return const [];
      default:
        throw ApiException('该音源已下架或暂不支持');
    }
  }

  Future<({List<AppAlbum> items, bool hasMore})> discoverCategory(
    String source,
    String categoryId, {
    int page = 1,
  }) async {
    switch (source) {
      case SourceRegistry.tingyou:
        // v2.4.7 · 三段式：c<cat>[t<type>] 走 category 真分类；
        // 榜单 section（recommend/new/hot/serial）仍走 rank。
        final parsed = DiscoverCatalog.parseTingyouCategory(categoryId);
        if (parsed != null) {
          return _tingyou.category(
            catId: parsed.cat,
            typeId: parsed.type,
            page: page,
          );
        }
        return _tingyou.rank(section: categoryId, page: page);
      case SourceRegistry.bili:
        final cat = DiscoverCatalog.find(source, categoryId);
        // v2.5.8 · 热门推荐改 3 个大IP混排；冷启动/切到 B站音源换一组，
        // 同组翻页稳定；其余分类沿用 v2.5.6 的 pubdate 最新发布排序。
        final isHot = categoryId == 'hot';
        if (isHot) {
          final mix = BiliHotIps.currentMix();
          Object? firstError;
          final pages = await Future.wait<List<Book>>(
            mix.asMap().entries.map((entry) async {
              try {
                return await _bili.search(
                  entry.value,
                  page: page,
                  order: 'click',
                );
              } catch (e) {
                firstError ??= e;
                return <Book>[];
              }
            }),
          );
          if (pages.every((p) => p.isEmpty) && firstError != null) {
            throw firstError!;
          }
          final books = _interleaveBili(pages);
          return (
            items: books.map(_albumFromBili).toList(),
            hasMore: pages.any((p) => p.length >= 20),
          );
        }
        final books = await _bili.search(
          cat?.keyword ?? categoryId,
          page: page,
          order: cat?.order ?? 'totalrank',
        );
        return (
          items: books.map(_albumFromBili).toList(),
          hasMore: books.length >= 20,
        );
      case SourceRegistry.ytysxs:
        // v2.0.2：本地索引按分类过滤，零网络
        final out = await _ytysxs.categoryRows(categoryId, page: page);
        return (
          items: out.rows.map(_albumFromYtysxs).toList(),
          hasMore: out.hasMore,
        );
      case SourceRegistry.qingting:
        // v2.0.13：分类 ID 为站点 categories/{id}，SSR 页面含书籍卡片
        final items = await _qingting.categoryBooks(categoryId);
        return (items: items, hasMore: false);
      case SourceRegistry.wuyuQingting:
        final items = await _wuyuQingting.categoryBooks(categoryId);
        return (items: items, hasMore: false);
      case SourceRegistry.children:
        final r = await _children.categoryBooks(categoryId, page: page);
        return (items: r.items, hasMore: r.hasMore);
      case SourceRegistry.tingyouWeb:
        final r = await _tingyouWeb.categoryBooks(categoryId, page: page);
        return (items: r.items, hasMore: r.hasMore);
      case SourceRegistry.tingyouXimalaya:
        final r = await _tingyouXimalaya.categoryBooks(categoryId, page: page,
          typeMap: TingyouTellerApi.ximalayaTypes, maxPages: 16);
        return (items: r.items, hasMore: r.hasMore);
      case SourceRegistry.tingyouQingting:
        final r = await _tingyouQingting.categoryBooks(categoryId, page: page,
          typeMap: TingyouTellerApi.qingtingTypes, maxPages: 1);
        return (items: r.items, hasMore: r.hasMore);
      case SourceRegistry.ximalaya:
        final items = await _ximalaya.categoryBooks(categoryId, page: page);
        // 发现页增强：与 iOS 同步——每页固定 10 条，本页非空即允许继续翻页，
        // 末页空数组自然终止 hasMore（实测 page=100 返回 0 条）。
        return (items: items, hasMore: items.isNotEmpty);
      default:
        return (items: const <AppAlbum>[], hasMore: false);
    }
  }

  Future<ResolvedAudio> playUrl(AppAlbum album, AppChapter chapter) async {
    switch (album.source) {
      case SourceRegistry.tingyou:
        final url = await _tingyou.playUrl(album.albumId, chapter.index);
        return ResolvedAudio(url: url);
      case SourceRegistry.bili:
        final bvid = album.detailPath;
        if (bvid == null || bvid.isEmpty) {
          throw ApiException('B站视频标识缺失');
        }
        final audio = await _bili.playUrl(bvid, chapter.chapterId.toInt());
        final candidates = <String>[];
        for (final t in audio.tracks) {
          if (t.baseUrl.isNotEmpty) candidates.add(t.baseUrl);
          candidates.addAll(t.backupUrls);
        }
        final flac = audio.flac;
        if (flac != null && flac.baseUrl.isNotEmpty) {
          candidates.insert(0, flac.baseUrl);
        }
        final dolby = audio.dolby;
        if (dolby != null && dolby.baseUrl.isNotEmpty) {
          candidates.insert(0, dolby.baseUrl);
        }
        final unique = <String>{};
        final ordered = candidates.where((u) => unique.add(u)).toList();
        if (ordered.isEmpty) throw ApiException('B站未返回可用音频地址');
        return ResolvedAudio(
          url: ordered.first,
          alternatives: ordered.skip(1).toList(),
          headers: {
            'Referer': BiliEndpoints.home,
            'Origin': BiliEndpoints.home,
            'User-Agent': BiliEndpoints.userAgent,
          },
        );
      case SourceRegistry.ytysxs:
        // v2.0.2：站点直链（白名单自检在适配器内完成），无额外请求头
        final url = await _ytysxs.playUrl(album.albumId, chapter.index);
        return ResolvedAudio(url: url);
      case SourceRegistry.qingting:
        // v2.2.6：付费章节先尝试唔语网关，失败回落原「到 App 内收听」提示。
        if (chapter.paid) {
          final g = await _tryGateway(album.source, album.albumId, chapter.chapterId);
          if (g != null) return ResolvedAudio(url: g);
        }
        return ResolvedAudio(url: await _qingting.playUrl(
          album.albumId,
          chapter.chapterId,
          chapter.title,
          paid: chapter.paid,
        ));
      case SourceRegistry.wuyuQingting:
        if (chapter.paid) {
          final g = await _tryGateway(album.source, album.albumId, chapter.chapterId);
          if (g != null) return ResolvedAudio(url: g);
        }
        return ResolvedAudio(url: await _wuyuQingting.playUrl(
          album.albumId,
          chapter.chapterId,
          chapter.title,
          paid: chapter.paid,
        ));
      case SourceRegistry.children:
        // v2.3.8：儿童音源与听友FM网站同源，播放链路一致。
        return ResolvedAudio(
          url: await _children.playUrl(album.albumId, chapter.index + 1),
        );
      case SourceRegistry.tingyouWeb:
      case SourceRegistry.tingyouXimalaya:
      case SourceRegistry.tingyouQingting:
        // 上游 index 为 1-based；App Chapter.index 为 0-based。teller 分离源同源。
        return ResolvedAudio(
          url: await _tingyouWeb.playUrl(album.albumId, chapter.index + 1),
        );
      case SourceRegistry.ximalaya:
        if (chapter.paid) {
          final g = await _tryGateway(album.source, album.albumId, chapter.chapterId);
          if (g != null) return ResolvedAudio(url: g);
        }
        return ResolvedAudio(url: await _ximalaya.playUrl(
          album.albumId,
          chapter.chapterId,
          chapter.title,
        ));
      case SourceRegistry.importSource:
        final uri = chapter.uri;
        if (uri == null || uri.isEmpty) throw ApiException('导入章节没有地址');
        return ResolvedAudio(url: uri);
      default:
        throw ApiException('该音源已下架，无法播放');
    }
  }

  /// v2.2.6：付费章节优先走唔语网关。
  /// v2.2.7：鉴权类失败（无授权码/授权码过期）必须透传给 UI，不能再静默返回 null
  /// 回落「到 App 内收听」——否则用户以为是站点收费，其实是授权码没配/失效。
  /// 仅「解析失败」（站点侧确实无此内容）静默回落付费提示，保持旧行为。
  Future<String?> _tryGateway(String source, int albumId, int chapterId) async {
    try {
      return await _gateway.resolve(source: source, albumId: albumId, chapterId: chapterId);
    } on GatewayException catch (e) {
      if (e.isAuthError) rethrow;
      debugPrint('[SourceRouter] gateway resolve failed: $e');
      return null;
    } catch (e) {
      debugPrint('[SourceRouter] gateway resolve failed: $e');
      return null;
    }
  }

  /// 按 IP 轮转交错，保证首屏同时出现多个 IP；同一 bvid 只保留一次。
  List<Book> _interleaveBili(List<List<Book>> lists) {
    final seen = <String>{};
    final merged = <Book>[];
    var max = 0;
    for (final list in lists) {
      if (list.length > max) max = list.length;
    }
    for (var i = 0; i < max; i++) {
      for (final list in lists) {
        if (i < list.length && seen.add(list[i].bvid)) merged.add(list[i]);
      }
    }
    return merged;
  }

  Future<void> warmupBili() async {
    try {
      await BiliClient.instance.warmupIfNeeded();
    } catch (e) {
      debugPrint('[SourceRouter] bili warmup failed: $e');
    }
  }
}
