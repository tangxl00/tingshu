import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 悦听有声书（ytysxs.com）适配器——iOS YtysxsAdapter 的 Dart 同构实现。
///
/// v2.0.2 重新接入：
/// - 搜索 / 发现分类：读随包本地索引 assets/ytysxs_index.txt（bookId|标题|封面|分类），
///   零网络——规避站内搜索滑块验证；
/// - 详情：`/<bookId>.html` 解析 og:title / og:image / data-tracks-url；
/// - 章节：AudioIgniter playlist JSON 的 tracks（audio = mp3.ytysxs.top 直链）；
/// - 播放：直链白名单自检（仅 https + *.ytysxs.top）。
///
/// 悦听加速（与 iOS 同构）：
/// - 章节列表落盘缓存 24h（`temp/ytysxs_cache/<bookId>.json`），冷启动直接读；
/// - 详情解析后后台预取章节，不阻塞 UI；
/// - 专用 8s 超时 + 1 次连接重试（退避 0.5s），替代全局 15s / 3 次；
/// - 显式 Accept-Encoding: gzip + 手动解压（站点实测 65KB → 19KB）；
/// - 失败时可由路由层用索引元数据占位（indexRow）。
///
/// 稳定性：验证页检测命中即抛 YtysxsException（明确「暂不可用」），不做验证码绕过。
class YtysxsException implements Exception {
  final String message;
  YtysxsException(this.message);
  @override
  String toString() => message;
}

class YtysxsIndexRow {
  final int bookId;
  final String title;
  final String? cover;
  final String category;
  /// v2.5.5：站点浏览量（仅热度索引含第 5 段；随包 4 段索引为 0）。
  final int views;
  const YtysxsIndexRow({
    required this.bookId,
    required this.title,
    this.cover,
    required this.category,
    this.views = 0,
  });
}

class YtysxsTrack {
  final String title;
  final String subtitle;
  final String audio;
  final String cover;
  const YtysxsTrack({
    required this.title,
    required this.subtitle,
    required this.audio,
    required this.cover,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'subtitle': subtitle,
        'audio': audio,
        'cover': cover,
      };

  static YtysxsTrack fromJson(Map<String, dynamic> m) => YtysxsTrack(
        title: (m['title'] ?? '').toString(),
        subtitle: (m['subtitle'] ?? '').toString(),
        audio: (m['audio'] ?? '').toString(),
        cover: (m['cover'] ?? '').toString(),
      );
}

class YtysxsDetail {
  final String title;
  final String? cover;
  final String? intro;
  final List<String> playlistUrls;
  const YtysxsDetail({
    required this.title,
    this.cover,
    this.intro,
    required this.playlistUrls,
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'cover': cover,
        'intro': intro,
        'playlistUrls': playlistUrls,
      };

  static YtysxsDetail fromJson(Map<String, dynamic> m) => YtysxsDetail(
        title: (m['title'] ?? '').toString(),
        cover: m['cover'] as String?,
        intro: m['intro'] as String?,
        playlistUrls: (m['playlistUrls'] as List? ?? const <dynamic>[])
            .map((e) => e.toString())
            .toList(),
      );
}

class YtysxsSource {
  YtysxsSource({Dio? dio, Directory? cacheDir})
      : _dio = dio ?? Dio(BaseOptions(
            connectTimeout: const Duration(seconds: 8),
            sendTimeout: const Duration(seconds: 8),
            receiveTimeout: const Duration(seconds: 8),
            headers: const {
              'User-Agent': YtysxsSource.userAgent,
              'Accept-Encoding': 'gzip, deflate',
            })),
        _cacheDirOverride = cacheDir;

  static const String src = 'ytysxs';
  static const String base = 'https://www.ytysxs.com';
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static const int requestTimeoutSeconds = 8;
  static const int maxAttempts = 2;
  static const int diskCacheTTLSeconds = 24 * 3600;
  /// v2.4.1：失败短缓存 TTL（5min）——站点异常时不重复 8s×2 超时；下拉绕过。
  static const int failureCacheTTLSeconds = 5 * 60;
  /// playlist 并发上限（站点风控，限 3）。
  static const int playlistConcurrency = 3;
  static const String cacheDirName = 'ytysxs_cache';

  static const List<String> antibotPatterns = [
    '搜索驗證', '搜索验证', '安全检查', '安全验证',
    'cf-turnstile', '滑动验证', '滑块验证',
  ];

  final Dio _dio;
  final Directory? _cacheDirOverride;
  Future<Directory>? _cacheDirFuture;
  List<YtysxsIndexRow>? _index;
  final Map<int, YtysxsDetail> _detailCache = {};
  final Map<int, List<YtysxsTrack>> _tracksCache = {};
  final Set<int> _prefetchStarted = {};
  // v2.4.1：失败短缓存 bookId -> (时间, 原因)
  final Map<int, ({DateTime at, String reason})> _failureCache = {};

  static bool isAntibot(String text) {
    final lower = text.toLowerCase();
    return antibotPatterns.any((p) => lower.contains(p.toLowerCase()));
  }

  /// 解析索引文本（每行 4 段）。纯静态，便于单测。
  static List<YtysxsIndexRow> parseIndex(String raw) {
    final rows = <YtysxsIndexRow>[];
    final seen = <int>{};
    for (final line in const LineSplitter().convert(raw)) {
      final parts = line.split('|');
      if (parts.length < 4) continue;
      final id = int.tryParse(parts[0].trim());
      if (id == null || parts[1].isEmpty || !seen.add(id)) continue;
      final views = parts.length >= 5 ? (int.tryParse(parts[4].trim()) ?? 0) : 0;
      rows.add(YtysxsIndexRow(
        bookId: id,
        title: parts[1],
        cover: parts[2].isEmpty ? null : parts[2],
        category: parts[3],
        views: views,
      ));
    }
    return rows;
  }

  /// 本地索引搜索：前缀命中优先，其次子串；同档短标题优先。
  static List<YtysxsIndexRow> searchIndex(List<YtysxsIndexRow> rows, String keyword) {
    final kw = keyword.trim().toLowerCase();
    if (kw.isEmpty) return <YtysxsIndexRow>[];
    final prefix = <YtysxsIndexRow>[];
    final substring = <YtysxsIndexRow>[];
    for (final r in rows) {
      final t = r.title.toLowerCase();
      if (t.startsWith('《$kw') || t.startsWith(kw)) {
        prefix.add(r);
      } else if (t.contains(kw)) {
        substring.add(r);
      }
    }
    prefix.sort((a, b) => a.title.length.compareTo(b.title.length));
    substring.sort((a, b) => a.title.length.compareTo(b.title.length));
    return [...prefix, ...substring].take(30).toList();
  }

  static String decodeEntities(String s) {
    return s
        .replaceAll('&#038;', '&')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }

  Future<List<YtysxsIndexRow>> _loadIndex() async {
    final cached = _index;
    if (cached != null) return cached;
    // v2.4.1：优先读远程覆盖索引（云函数下发），缺失/损坏/行数过少回退随包。
    try {
      final overrideRaw = await _loadIndexOverride();
      if (overrideRaw != null) {
        final rows = parseIndex(overrideRaw);
        if (rows.length >= 50) {
          _index = rows;
          return _index!;
        }
      }
    } catch (_) {}
    try {
      final raw = await rootBundle.loadString('assets/ytysxs_index.txt');
      _index = parseIndex(raw);
    } catch (_) {
      _index = const [];
    }
    return _index!;
  }

  // ---- 索引覆盖文件（v2.4.1 远程更新）----

  Future<String?> _loadIndexOverride() async {
    try {
      final f = File('${(await _cacheDir()).path}${Platform.pathSeparator}index_override.txt');
      if (!await f.exists()) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<void> saveIndexOverride(String content) async {
    try {
      final f = File('${(await _cacheDir()).path}${Platform.pathSeparator}index_override.txt');
      await f.writeAsString(content, flush: true);
      // 重置内存索引，下次 _loadIndex 重新读覆盖。
      _index = null;
    } catch (_) {}
  }

  /// 详情失败时的索引占位：标题/封面来自随包索引，零网络。
  Future<YtysxsIndexRow?> indexRow(int bookId) async {
    for (final r in await _loadIndex()) {
      if (r.bookId == bookId) return r;
    }
    return null;
  }

  Future<List<YtysxsIndexRow>> search(String keyword) async {
    return searchIndex(await _loadIndex(), keyword);
  }

  Future<({List<YtysxsIndexRow> rows, bool hasMore})> categoryRows(
    String categoryId, {
    int page = 1,
    int pageSize = 20,
  }) async {
    // v2.5.5：hot 伪分类 = 站点浏览量降序榜；文件已按 views 降序，直接分片。
    final all = categoryId == 'hot'
        ? await _loadHotIndex()
        : (await _loadIndex()).where((r) => r.category == categoryId).toList();
    final start = (page - 1) * pageSize;
    if (start >= all.length) return (rows: <YtysxsIndexRow>[], hasMore: false);
    final rawEnd = start + pageSize;
    final end = rawEnd > all.length ? all.length : rawEnd;
    return (rows: all.sublist(start, end), hasMore: end < all.length);
  }

  /// v2.5.5：热度榜（随包 assets/ytysxs_hot_index.txt，254 本，5 段含 views）。
  List<YtysxsIndexRow>? _hotIndex;
  Future<List<YtysxsIndexRow>> _loadHotIndex() async {
    final cached = _hotIndex;
    if (cached != null) return cached;
    try {
      final raw = await rootBundle.loadString('assets/ytysxs_hot_index.txt');
      _hotIndex = parseIndex(raw).where((r) => r.views > 0).toList();
    } catch (_) {
      _hotIndex = const <YtysxsIndexRow>[];
    }
    return _hotIndex!;
  }

  // ---- 传输：8s 超时 + 1 次重试 + gzip 解压 ----

  Future<String> _fetch(String url) async {
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final res = await _dio.get<List<int>>(
          url,
          options: Options(responseType: ResponseType.bytes),
        );
        final bytes = res.data ?? <int>[];
        final enc = (res.headers.value('content-encoding') ?? '').toLowerCase();
        final plain = enc.contains('gzip') ? gzip.decode(bytes) : bytes;
        final body = utf8.decode(plain, allowMalformed: true);
        if (isAntibot(body)) {
          throw YtysxsException('悦听音源暂时不可用（站点验证拦截），请稍后重试或切换其他音源');
        }
        return body;
      } on YtysxsException {
        rethrow;
      } on DioException catch (e) {
        if (attempt == maxAttempts - 1) {
          throw YtysxsException('悦听音源暂时不可用（网络：${e.type.name}），请稍后重试');
        }
        await Future.delayed(const Duration(milliseconds: 500));
      } on Object catch (e) {
        throw YtysxsException('悦听音源暂时不可用（响应解析失败：$e），请稍后重试');
      }
    }
    throw YtysxsException('悦听音源暂时不可用，请稍后重试');
  }

  // ---- 章节落盘缓存 ----

  Future<Directory> _cacheDir() async {
    final existing = _cacheDirFuture;
    if (existing != null) return existing;
    final future = () async {
      final dir = _cacheDirOverride ??
          Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}$cacheDirName');
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }();
    _cacheDirFuture = future;
    return future;
  }

  File _cacheFile(int bookId, Directory dir) =>
      File('${dir.path}${Platform.pathSeparator}$bookId.json');

  Future<List<YtysxsTrack>?> _loadDisk(int bookId) async {
    try {
      final f = _cacheFile(bookId, await _cacheDir());
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return null;
      final savedAt = (decoded['savedAt'] as num?)?.toDouble() ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch / 1000 - savedAt;
      if (age < 0 || age > diskCacheTTLSeconds) return null;
      final rows = (decoded['tracks'] as List? ?? const <dynamic>[])
          .whereType<Map>()
          .map((e) => YtysxsTrack.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      return rows.isEmpty ? null : rows;
    } catch (_) {
      return null;
    }
  }

  // ---- 详情落盘缓存（v2.4.1）----

  File _detailFile(int bookId, Directory dir) =>
      File('${dir.path}${Platform.pathSeparator}$bookId.detail.json');

  Future<YtysxsDetail?> _loadDetailDisk(int bookId) async {
    try {
      final f = _detailFile(bookId, await _cacheDir());
      if (!await f.exists()) return null;
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! Map) return null;
      final savedAt = (decoded['savedAt'] as num?)?.toDouble() ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch / 1000 - savedAt;
      if (age < 0 || age > diskCacheTTLSeconds) return null;
      final detailMap = decoded['detail'];
      if (detailMap is! Map) return null;
      return YtysxsDetail.fromJson(Map<String, dynamic>.from(detailMap));
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveDetailDisk(int bookId, YtysxsDetail detail) async {
    try {
      final payload = <String, dynamic>{
        'savedAt': DateTime.now().millisecondsSinceEpoch / 1000,
        'detail': detail.toJson(),
      };
      await _detailFile(bookId, await _cacheDir())
          .writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {}
  }

  Future<void> _saveDisk(int bookId, List<YtysxsTrack> tracks) async {
    if (tracks.isEmpty) return;
    try {
      final payload = <String, dynamic>{
        'savedAt': DateTime.now().millisecondsSinceEpoch / 1000,
        'tracks': tracks.map((t) => t.toJson()).toList(),
      };
      await _cacheFile(bookId, await _cacheDir())
          .writeAsString(jsonEncode(payload), flush: true);
    } catch (_) {}
  }

  /// 手动失效（下拉刷新入口）：清内存 + 磁盘，下次 chapters 走网络。
  Future<void> invalidate(int bookId) async {
    _tracksCache.remove(bookId);
    _prefetchStarted.remove(bookId);
    _failureCache.remove(bookId);
    try {
      final f = _cacheFile(bookId, await _cacheDir());
      if (await f.exists()) await f.delete();
      final df = _detailFile(bookId, await _cacheDir());
      if (await df.exists()) await df.delete();
    } catch (_) {}
  }

  // ---- 详情 ----

  Future<YtysxsDetail> detail(int albumId) async {
    final cached = _detailCache[albumId];
    if (cached != null) return cached;
    if (albumId <= 0) throw YtysxsException('书籍标识无效');
    final diskDetail = await _loadDetailDisk(albumId);
    if (diskDetail != null) {
      _detailCache[albumId] = diskDetail;
      return diskDetail;
    }
    final String html;
    try {
      html = await _fetch('$base/$albumId.html');
    } catch (e) {
      _recordFailure(albumId, _failureReason(e));
      rethrow;
    }
    final detail = parseDetailHtml(html);
    _detailCache[albumId] = detail;
    await _saveDetailDisk(albumId, detail);
    _failureCache.remove(albumId);
    // 解析出 playlist 引用后立即后台预取，不阻塞详情上屏。
    _schedulePrefetch(albumId);
    return detail;
  }

  /// 详情页纯函数解析（与 iOS parseDetailHtml 对齐）。
  static YtysxsDetail parseDetailHtml(String html) {
    final title = _first(html, RegExp(r'<meta\s+property="og:title"\s+content="([^"]+)"'));
    final cover = _first(html, RegExp(r'<meta\s+property="og:image"\s+content="([^"]+)"'));
    final intro = _first(html, RegExp(r'<meta\s+property="og:description"\s+content="([^"]+)"'));
    final urls = <String>[];
    final re = RegExp(r'data-tracks-url="([^"]+)"');
    for (final m in re.allMatches(html)) {
      final u = m.group(1) ?? '';
      if (u.contains('audioigniter_playlist_id=') || u.contains('audioigniter/v1/playlist/')) {
        if (!urls.contains(u)) urls.add(u);
      }
    }
    return YtysxsDetail(
      title: decodeEntities(title),
      cover: cover.isEmpty ? null : cover,
      intro: intro.isEmpty ? null : decodeEntities(intro),
      playlistUrls: urls,
    );
  }

  // ---- 章节 ----

  /// 章节列表：内存缓存 → 24h 磁盘缓存 → 网络。
  /// forceRefresh 用于下拉刷新，跳过磁盘并覆盖写入。
  Future<List<YtysxsTrack>> chapters(int albumId, {bool forceRefresh = false}) async {
    if (!forceRefresh) {
      final cached = _tracksCache[albumId];
      if (cached != null) return cached;
      final disk = await _loadDisk(albumId);
      if (disk != null) {
        _tracksCache[albumId] = disk;
        return disk;
      }
    }
    // v2.4.1：失败短缓存——5min 内同一本书不再重复拉站点，下拉刷新可绕过。
    final recent = _recentFailure(albumId);
    if (!forceRefresh && recent != null) {
      throw YtysxsException('悦听音源暂时不可用（$recent），请稍后重试或切换其他音源');
    }
    final d = await detail(albumId);
    if (d.playlistUrls.isEmpty) return <YtysxsTrack>[];
    // v2.4.1：并行拉取（并发上限 3、保序），失败即抛并记短缓存。
    final List<YtysxsTrack> out;
    try {
      out = await _fetchPlaylistsParallel(d.playlistUrls);
    } catch (e) {
      _recordFailure(albumId, _failureReason(e));
      rethrow;
    }
    if (out.isEmpty) {
      _recordFailure(albumId, '站点未返回章节');
      throw YtysxsException('悦听音源暂时不可用（站点未返回章节），请稍后重试');
    }
    _tracksCache[albumId] = out;
    await _saveDisk(albumId, out);
    _failureCache.remove(albumId);
    return out;
  }

  /// 并行拉取 playlist，并发上限 [playlistConcurrency]，按原 URL 顺序保序合并。
  Future<List<YtysxsTrack>> _fetchPlaylistsParallel(List<String> urls) async {
    final results = List<List<YtysxsTrack>?>.filled(urls.length, null);
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final idx = next++;
        if (idx >= urls.length) return;
        final body = await _fetch(urls[idx]);
        results[idx] = parseTracksJson(body);
      }
    }
    final workerCount = playlistConcurrency < urls.length ? playlistConcurrency : urls.length;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return results.expand((e) => e ?? const <YtysxsTrack>[]).toList();
  }

  String? _recentFailure(int albumId) {
    final f = _failureCache[albumId];
    if (f == null) return null;
    final age = DateTime.now().difference(f.at).inSeconds;
    if (age < 0 || age > failureCacheTTLSeconds) {
      _failureCache.remove(albumId);
      return null;
    }
    return f.reason;
  }

  void _recordFailure(int albumId, String reason) {
    _failureCache[albumId] = (at: DateTime.now(), reason: reason);
  }

  static String _failureReason(Object e) {
    if (e is YtysxsException) {
      final s = e.message;
      final m = RegExp(r'（([^）]+)）').firstMatch(s);
      return m?.group(1) ?? '网络异常';
    }
    return '网络异常';
  }

  /// 详情成功后预取一次；失败静默（正式 chapters 调用仍会如实报错）。
  void _schedulePrefetch(int albumId) {
    if (!_prefetchStarted.add(albumId)) return;
    unawaited(() async {
      try {
        await chapters(albumId);
      } catch (_) {}
    }());
  }

  /// AudioIgniter playlist JSON 纯函数解析。
  static List<YtysxsTrack> parseTracksJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <YtysxsTrack>[];
      final out = <YtysxsTrack>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final title = item['title'];
        final audio = item['audio'];
        if (title is! String || title.isEmpty || audio is! String || audio.isEmpty) continue;
        out.add(YtysxsTrack(
          title: decodeEntities(title),
          subtitle: decodeEntities((item['subtitle'] ?? '').toString()),
          audio: audio,
          cover: (item['cover'] ?? '').toString(),
        ));
      }
      return out;
    } catch (_) {
      return <YtysxsTrack>[];
    }
  }

  /// 按 albumId + chapterIdx 取直链（复用章节缓存）。
  Future<String> playUrl(int albumId, int chapterIdx) async {
    final tracks = await chapters(albumId);
    if (chapterIdx < 0 || chapterIdx >= tracks.length) {
      throw YtysxsException('章节索引越界');
    }
    return validateAudioUrl(tracks[chapterIdx].audio);
  }

  /// 音频直链白名单自检（纯函数）：仅 https + ytysxs.top 域或其子域，
  /// 另精确放行喜马 COS 音频域（悦听部分老书章节混排到此域）。
  static String validateAudioUrl(String url) {
    final u = Uri.tryParse(url);
    if (url.isEmpty || u == null ||
        u.scheme.toLowerCase() != 'https' || u.host.isEmpty) {
      throw YtysxsException('音频地址无效');
    }
    final host = u.host.toLowerCase();
    // 精确放行单一 host，不放宽 *.xmcdn.com。
    const xmcdnAudioHost = 'aod.cos.tx.xmcdn.com';
    if (host != 'mp3.ytysxs.top' && !host.endsWith('.ytysxs.top') && host != xmcdnAudioHost) {
      throw YtysxsException('音频地址不在悦听白名单内，已拦截');
    }
    return url;
  }

  static String _first(String s, RegExp re) {
    final m = re.firstMatch(s);
    return m?.group(1)?.trim() ?? '';
  }
}
