import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'models.dart';
import 'source_registry.dart';

/// v2.0.13：蜻蜓FM 音源适配器（与 iOS QingtingAdapter 对等）。
///
/// 实测链路（2026-12-06）：
/// - 搜索 search.qtfm.cn/v3/search?include=channel&k=…&page=1&pagesize=20
/// - 分类 webapi.qtfm.cn/api/mobile/categories/new/{id}?sex=female（v2.1.4）
///   原移动端 SSR 分类页被华为云 WAF 拦截，改走站点同源 JSON 接口
/// - 详情/章节 webapi.qtfm.cn/api/mobile/channels/{id}[/programs?version=…&page_index=…]
/// - 播放 webapi.qtfm.cn/media/audio/{cid}/{pid}/{sign}?msite_id=0
///   sign = HMAC-MD5("z4ja1a8&@9^2", "$cid$pid$msiteId") → 302 真实音频流
/// 收费内容只提示，不绕过付费墙。
class QingtingPaidException implements Exception {
  final String title;
  QingtingPaidException(this.title);

  @override
  String toString() => '《$title》为蜻蜓FM付费内容，请到蜻蜓FM App 内收听';
}

class QingtingApi {
  /// v2.2.4：旧 qingting 仅存量书架兼容；新入口传 SourceRegistry.wuyuQingting。
  QingtingApi({Dio? dio, Dio? htmlDio, String source = SourceRegistry.qingting})
      : _source = source,
        _dio = dio ?? Dio(BaseOptions(
          baseUrl: 'https://webapi.qtfm.cn/',
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
          headers: const {'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
              'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'},
        )),
        _htmlDio = htmlDio ?? Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
          headers: const {'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
              'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'},
        ));

  final String _source;
  final Dio _dio;
  final Dio _htmlDio;

  static const _md5Key = 'z4ja1a8&@9^2';
  static const _msiteId = '0';

  static String fixCover(String? url) {
    if (url == null || url.isEmpty) return '';
    if (url.startsWith('http://')) return 'https://${url.substring(7)}';
    return url;
  }

  /// "12.1亿" / "2402.7万" → int
  static int? parsePlayCount(String? text) {
    if (text == null || text.isEmpty) return null;
    final s = text.trim();
    double num;
    double mul;
    if (s.endsWith('亿')) {
      num = double.tryParse(s.substring(0, s.length - 1)) ?? 0;
      mul = 100000000;
    } else if (s.endsWith('万')) {
      num = double.tryParse(s.substring(0, s.length - 1)) ?? 0;
      mul = 10000;
    } else {
      num = double.tryParse(s) ?? 0;
      mul = 1;
    }
    return (num * mul).round();
  }

  // MARK: - 搜索

  Future<List<AppAlbum>> search(String keyword, {int page = 1}) async {
    final encoded = Uri.encodeQueryComponent(keyword);
    final res = await _htmlDio.get<Map<String, dynamic>>(
      'https://search.qtfm.cn/v3/search',
      queryParameters: {
        'include': 'channel',
        'k': keyword,
        'page': page,
        'pagesize': 20,
      },
    );
    final root = res.data ?? {};
    if (((root['errcode'] as int?) ?? 0) != 0) return const [];
    final data = (root['data'] as Map?)?['data'] as Map?;
    final docs = (data?['docs'] as List?) ?? const [];
    return docs
        .whereType<Map>()
        .where((d) => d['type'] == 'channel_ondemand')
        .map((d) {
      final id = _asInt(d['id'] ?? d['id_str']);
      final free = d['free'] as bool? ?? true;
      return AppAlbum(
        albumId: id,
        title: '${d['title'] ?? ''}',
        coverUrl: fixCover(d['cover'] as String?),
        intro: d['description'] as String?,
        chapterCount: d['program_count'] as int?,
        playCount: parsePlayCount(d['playcount'] as String?),
        available: free,
        source: _source,
        detailPath: '$id',
      );
    }).toList();
  }

  // MARK: - 分类

  /// v2.1.5：WAF 验证页特征。HTTP 200 但正文不是 JSON 时必须切换下一数据源。
  static bool isVerificationPage(String text) {
    final lower = text.toLowerCase();
    return lower.contains('access verification') ||
        lower.contains('huaweicloudwaf') ||
        lower.contains('captcha');
  }

  /// 分类 ID → 搜索兜底关键词（v2.1.5），与 iOS categoryFallbackKeywords 同源。
  static const Map<String, String> categoryFallbackKeywords = <String, String>{
    '521': '小说', '1599': '儿童故事', '3613': '文化', '529': '情感故事',
    '537': '教育', '531': '历史', '3251': '脱口秀', '3496': '评书',
  };

  /// 官方 JSON 接口 recommend[*].data.data[*] 书籍卡片（v2.1.4）。
  /// v2.1.5：三级回退 qtfm.cn → qingting.fm → 分类名搜索，避免单点 WAF 拦截。
  Future<List<AppAlbum>> categoryBooks(String categoryId) async {
    if (categoryId.isEmpty || !RegExp(r'^\d+$').hasMatch(categoryId)) {
      return const [];
    }
    final sources = <String>[
      'https://webapi.qtfm.cn/api/mobile/categories/new/$categoryId?sex=female',
      'https://webapi.qingting.fm/api/mobile/categories/new/$categoryId?sex=female',
    ];
    for (final url in sources) {
      try {
        final albums = await _categoryBooksFromJson(url);
        if (albums.isNotEmpty) return albums;
      } catch (_) {}
    }
    final keyword = categoryFallbackKeywords[categoryId];
    if (keyword != null) {
      try {
        final albums = await search(keyword);
        if (albums.isNotEmpty) return albums;
      } catch (_) {}
    }
    return const [];
  }

  Future<List<AppAlbum>> _categoryBooksFromJson(String url) async {
    final res = await _htmlDio.get<String>(url);
    final text = res.data ?? '';
    if (isVerificationPage(text)) {
      throw const FormatException('qingting verification page');
    }
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    final modules = (decoded['recommend'] as List?) ?? const [];
    final out = <AppAlbum>[];
    final seen = <int>{};
    for (final mod in modules) {
      final md = (mod as Map?)?['data'] as Map?;
      final books = (md?['data'] as List?) ?? const [];
      for (final b in books.whereType<Map>()) {
        final link = b['link'] as Map?;
        final id = int.tryParse('${link?['content'] ?? ''}');
        if (id == null || !seen.add(id)) continue;
        final title = '${b['title'] ?? ''}';
        if (title.isEmpty) continue;
        final free = b['free'] as bool? ?? true;
        final finished = b['finished'] as bool? ?? false;
        out.add(AppAlbum(
          albumId: id,
          title: title,
          coverUrl: fixCover(b['imgUrl'] as String?),
          intro: b['recWords'] as String?,
          status: finished ? 0 : 1,
          chapterCount: b['programCnt'] as int?,
          playCount: parsePlayCount(b['playCnt'] as String?),
          available: free,
          source: _source,
          detailPath: '$id',
        ));
      }
    }
    return out;
  }

  /// 提取 SSR `window.__initStores=` 后的完整 JSON（括号配对）。
  static String? extractInitStores(String html) {
    const marker = 'window.__initStores=';
    final i = html.indexOf(marker);
    if (i < 0) return null;
    final tail = html.substring(i + marker.length);
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var n = 0; n < tail.length; n++) {
      final ch = tail[n];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
      } else if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) return tail.substring(0, n + 1);
      } else if (depth == 0 && ch == ';') {
        return null;
      }
    }
    return null;
  }

  // MARK: - 详情 / 章节

  Future<AppAlbum> detail(int albumId) async {
    final res = await _dio.get<Map<String, dynamic>>('/api/mobile/channels/$albumId');
    final c = (res.data?['channel'] as Map?) ?? {};
    final paid = c['channelType'] == 'paid' || c['novel_monthly_vip'] == true;
    return AppAlbum(
      albumId: _asInt(c['id'] ?? albumId),
      title: '${c['title'] ?? ''}',
      coverUrl: fixCover(c['cover'] as String?),
      intro: c['description'] as String?,
      status: c['finished'] == 1 ? 0 : (c['finished'] == 0 ? 1 : null),
      chapterCount: c['program_count'] as int?,
      playCount: parsePlayCount(c['playcount'] as String?),
      available: !paid,
      source: SourceRegistry.qingting,
      detailPath: '$albumId',
    );
  }

  Future<String> _version(int albumId) async {
    final res = await _dio.get<Map<String, dynamic>>('/api/mobile/channels/$albumId');
    final c = (res.data?['channel'] as Map?) ?? {};
    return '${c['v'] ?? '0'}';
  }

  /// 站点每页固定 30 条；章节列表必须按 total 翻页拉全，不能只取第 1 页。
  /// v2.1.8：此前只请求 page_index=1，431 集专辑仅显示前 30 章。
  static const int chaptersPageSize = 30;
  /// 站方 total 异常时最多翻 100 页（3000 章），防御性上限，避免无限请求。
  static const int chaptersMaxPages = 100;

  /// 单页原语：返回 (programs, total)，供全量分页与测试使用。
  Future<Map<String, dynamic>> chaptersPage(int albumId, {
    required String version,
    required int page,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      '/api/mobile/channels/$albumId/programs',
      queryParameters: {'version': version, 'page_index': page},
    );
    return {
      'programs': (res.data?['programs'] as List?) ?? const [],
      'total': res.data?['total'],
    };
  }

  /// 章节全量：按 total 循环翻页，返回该专辑全部节目（不再截断为 30 条）。
  /// programId 作为 chapterId，index 0 基且跨页连续。
  Future<List<AppChapter>> chapters(int albumId, {String? version}) async {
    final v = version ?? await _version(albumId);
    final all = <AppChapter>[];
    var page = 1;
    while (page <= chaptersMaxPages) {
      final result = await chaptersPage(albumId, version: v, page: page);
      final programs = (result['programs'] as List?) ?? const [];
      for (final p in programs.whereType<Map>()) {
        final pid = _asInt(p['programId']);
        all.add(AppChapter(
          chapterId: pid,
          index: all.length,
          title: '${p['title'] ?? ''}',
          durationSec: p['duration'] as int?,
          paid: isPaid(Map<String, dynamic>.from(p)),
        ));
      }
      final total = result['total'];
      if (total is int && total > 0) {
        if (all.length >= total) break;
      } else if (programs.length < chaptersPageSize) {
        break;
      }
      if (programs.isEmpty) break;
      page += 1;
    }
    return all;
  }

  /// 收费判定：saleStatus != free / fee > 0 / canPlay == false。
  static bool isPaid(Map<String, dynamic> program) {
    final sale = program['saleStatus'] as String?;
    if (sale != null && sale != 'free') return true;
    final fee = program['fee'] as int? ?? 0;
    if (fee > 0) return true;
    if (program['canPlay'] == false) return true;
    return false;
  }

  // MARK: - 播放

  /// HMAC-MD5 签名 → 返回站点 302 后的真实音频流（不跟随，交播放器）。
  /// 付费章节抛 QingtingPaidException。
  Future<String> playUrl(int channelId, int programId, String title,
      {required bool paid}) async {
    if (paid) throw QingtingPaidException(title);
    final hmac = Hmac(md5, utf8.encode(_md5Key));
    final digest = hmac.convert(utf8.encode('$channelId$programId$_msiteId'));
    final sign = digest.toString();
    final url = '/media/audio/$channelId/$programId/$sign?msite_id=$_msiteId';
    try {
      // followRedirects=false 下 302 走 validateStatus=true 正常返回，从 headers 取 Location。
      final res = await _dio.get<dynamic>(url,
          options: Options(followRedirects: false, validateStatus: (_) => true));
      final loc = res.headers.value('Location');
      if (loc != null && loc.isNotEmpty) {
        if (loc.startsWith('http')) return loc;
        return Uri.parse('https://webapi.qtfm.cn').resolve(loc).toString();
      }
    } catch (_) {}
    return 'https://webapi.qtfm.cn$url';
  }

  static int _asInt(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }
}
