import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:encrypt/encrypt.dart' as enc;

import 'models.dart';
import 'source_registry.dart';

/// v2.2.4：喜马拉雅音源适配器（与 iOS XimalayaAdapter 对等）。
///
/// 实测链路（2026-12-12）：
/// - 搜索 revision/search?core=album&kw=...&page=N&spellchecker=true&condition=relation
/// - 详情 revision/album?albumId=...
/// - 章节 revision/album/getTracksList?albumId=...&pageNum=N&sort=0（非 v1，免 webtk）
/// - 播放 mobile-playpage/track/v3/baseInfo/{albumId}?device=web&trackId=...
///   &trackQualityLevel=1&reqId=毫秒时间戳（无 reqId 会命中风控 1001）
///   playUrlList[].url 为 AES-128-ECB 密文，key=aaad3e4fd540b0f79dca95606e72bf93。
class XimalayaPaidException implements Exception {
  final String title;
  XimalayaPaidException(this.title);

  @override
  String toString() => '《$title》为喜马拉雅付费内容，请到喜马拉雅 App 内收听';
}

class XimalayaApi {
  XimalayaApi({Dio? dio})
      : _dio = dio ?? Dio(BaseOptions(
          baseUrl: 'https://www.ximalaya.com',
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
          headers: const {
            'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Safari/537.36',
            'Referer': 'https://www.ximalaya.com/',
            'Accept': 'application/json, text/plain, */*',
          },
        ));

  final Dio _dio;

  static const _aesKeyHex = 'aaad3e4fd540b0f79dca95606e72bf93';
  static const int chaptersPageSize = 30;
  static const int chaptersMaxPages = 200;

  /// 分类 id → 站点分类搜索词（与 iOS XimalayaAdapter.categoryKeywords 同源）。
  static const Map<String, String> categoryKeywords = <String, String>{
    'novel': '有声小说',
    'radio': '广播剧',
    'pingshu': '评书',
    'children': '儿童故事',
    'history': '历史',
    'mystery': '悬疑推理',
    'romance': '言情',
    'scifi': '科幻',
    // 发现页增强：新增 8 类，与 iOS XimalayaAdapter.categoryKeywords 同步。
    'xiangsheng': '相声',
    'caijing': '财经',
    'xiqu': '戏曲',
    'yinyue': '音乐',
    'kepu': '科普',
    'guoxue': '国学',
    'lvyou': '旅游',
    'ertongyingyu': '儿童英语',
  };

  static String fixCover(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    if (raw.startsWith('//')) return 'https:$raw';
    if (raw.startsWith('http://')) return 'https://${raw.substring(7)}';
    return raw;
  }

  static int _asInt(Object? v) {
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? 0;
  }

  static bool _asBool(Object? v) => v is bool ? v : '$v' == 'true';

  static void _requireRet(Object? ret) {
    final code = ret is num ? ret.toInt() : int.tryParse('$ret');
    if (code != null && code != 0 && code != 200) {
      throw FormatException('ximalaya ret=$code');
    }
  }

  /// v2.3.5：喜马 search/detail/chapters 返回 Content-Type: text/plain，
  /// Dio 5 不会自动解析 JSON，`get<Map>` 得到 String 后 `root['data']` 崩溃。
  /// 统一 `get<dynamic>` + 显式 jsonDecode，兼容 text/plain 与 application/json。
  Map<String, dynamic> _asJsonMap(Object? body) {
    if (body == null) return <String, dynamic>{};
    if (body is Map<String, dynamic>) return body;
    if (body is Map) return Map<String, dynamic>.from(body);
    if (body is String) {
      if (body.isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
    throw FormatException('ximalaya unexpected response: ${body.runtimeType}');
  }

  // MARK: - 搜索

  Future<List<AppAlbum>> search(String keyword, {int page = 1}) async {
    final res = await _dio.get<dynamic>(
      '/revision/search',
      queryParameters: {
        'core': 'album',
        'kw': keyword,
        'page': page,
        'spellchecker': 'true',
        'condition': 'relation',
        'device': 'iPhone',
      },
    );
    final root = _asJsonMap(res.data);
    _requireRet(root['ret']);
    final data = (root['data'] as Map?) ?? {};
    final result = (data['result'] as Map?) ?? {};
    final response = (result['response'] as Map?) ?? {};
    final docs = (response['docs'] as List?) ?? const [];
    return docs.whereType<Map>().map((d) {
      final id = _asInt(d['id']);
      final paid = _asBool(d['is_paid']);
      return AppAlbum(
        albumId: id,
        title: '${d['title'] ?? ''}',
        author: d['nickname'] as String?,
        teller: d['nickname'] as String?,
        coverUrl: fixCover(d['cover_path'] as String?),
        intro: d['intro'] as String?,
        chapterCount: d['tracks'] as int?,
        playCount: d['play'] as int?,
        available: !paid,
        source: SourceRegistry.ximalaya,
        detailPath: '$id',
      );
    }).toList();
  }

  // MARK: - 发现分类

  Future<List<AppAlbum>> categoryBooks(String categoryId, {int page = 1}) async {
    final keyword = categoryKeywords[categoryId];
    if (keyword == null) return const [];
    return search(keyword, page: page);
  }

  // MARK: - 详情

  Future<AppAlbum> detail(int albumId) async {
    final res = await _dio.get<dynamic>(
      '/revision/album',
      queryParameters: {'albumId': albumId},
    );
    final root = _asJsonMap(res.data);
    _requireRet(root['ret']);
    final data = (root['data'] as Map?) ?? {};
    final main = (data['mainInfo'] as Map?) ?? {};
    final anchor = (data['anchorInfo'] as Map?) ?? {};
    final tracksInfo = (data['tracksInfo'] as Map?) ?? {};
    final paid = _asBool(main['isPaid']);
    final finished = _asInt(main['isFinished']);
    return AppAlbum(
      albumId: albumId,
      title: '${main['albumTitle'] ?? ''}',
      author: anchor['nickname'] as String?,
      teller: anchor['nickname'] as String?,
      coverUrl: fixCover(main['cover'] as String?),
      intro: main['shortIntro'] as String?,
      status: finished == 2 ? 0 : 1,
      chapterCount: tracksInfo['trackTotalCount'] as int?,
      playCount: main['playCount'] as int?,
      available: !paid,
      source: SourceRegistry.ximalaya,
      detailPath: '$albumId',
    );
  }

  // MARK: - 章节

  /// 非 v1 接口免 webtk；每页固定 30 条，按 trackTotalCount 翻全。
  Future<Map<String, dynamic>> chaptersPage(int albumId, {int page = 1}) async {
    final res = await _dio.get<dynamic>(
      '/revision/album/getTracksList',
      queryParameters: {
        'albumId': albumId,
        'pageNum': page,
        'sort': 0,
      },
    );
    final root = _asJsonMap(res.data);
    _requireRet(root['ret']);
    final data = (root['data'] as Map?) ?? {};
    return {
      'tracks': (data['tracks'] as List?) ?? const [],
      'total': data['trackTotalCount'],
    };
  }

  /// v2.2.5：并发上限（首页拿 total 后并行拉剩余页，消除串行「加载缓慢」）。
  static const int chaptersConcurrency = 6;

  /// v2.2.5：首页拿 total 后分批并发拉全并保序；单页失败留空不拖垮整体。
  Future<List<AppChapter>> chapters(int albumId) async {
    final first = await chaptersPage(albumId, page: 1);
    final firstTracks = (first['tracks'] as List?) ?? const [];
    final total = first['total'];
    final int needed = (total is int && total > 0)
        ? (total / chaptersPageSize).ceil().clamp(1, chaptersMaxPages).toInt()
        : (firstTracks.length < chaptersPageSize ? 1 : chaptersMaxPages);
    if (needed <= 1) return _toChapters([firstTracks]);

    final pages = <int, List>{1: firstTracks};
    var batchStart = 2;
    while (batchStart <= needed) {
      final end = (batchStart + chaptersConcurrency - 1).clamp(batchStart, needed).toInt();
      final batch = <int, List>{};
      await Future.wait(
        List.generate(end - batchStart + 1, (i) => batchStart + i).map((p) async {
          try {
            final r = await chaptersPage(albumId, page: p);
            batch[p] = (r['tracks'] as List?) ?? const [];
          } catch (_) {
            batch[p] = const [];
          }
        }),
      );
      pages.addAll(batch);
      batchStart = end + 1;
    }

    final ordered = <Map>[];
    for (var p = 1; p <= needed; p++) {
      final tracks = pages[p];
      if (tracks != null && tracks.isNotEmpty) {
        ordered.addAll(tracks.whereType<Map>());
      }
    }
    return _toChapters([ordered]);
  }

  List<AppChapter> _toChapters(List<List> groups) {
    final out = <AppChapter>[];
    for (final group in groups) {
      for (final t in group.whereType<Map>()) {
        out.add(AppChapter(
          chapterId: _asInt(t['trackId']),
          index: out.length,
          title: '${t['title'] ?? ''}',
          durationSec: t['duration'] as int?,
          paid: _asBool(t['isPaid']),
        ));
      }
    }
    return out;
  }

  // MARK: - 播放

  /// reqId 不可省略：站点 du_web_sdk 风控对无 reqId 的 baseInfo 返回 1001。
  Future<String> playUrl(int albumId, int trackId, String title) async {
    final reqId = DateTime.now().millisecondsSinceEpoch;
    final res = await _dio.get<dynamic>(
      '/mobile-playpage/track/v3/baseInfo/$albumId',
      queryParameters: {
        'device': 'web',
        'trackId': trackId,
        'trackQualityLevel': 1,
        'reqId': reqId,
      },
    );
    final root = _asJsonMap(res.data);
    _requireRet(root['ret']);
    final info = (root['trackInfo'] as Map?) ?? {};
    if (info['isAuthorized'] == false) throw XimalayaPaidException(title);
    final list = (info['playUrlList'] as List?) ?? const [];
    const priority = <String, int>{
      '128KMP3': 0, 'M4A_64': 1, 'MP3_64': 2, 'M4A_24': 3, 'MP3_32': 4,
    };
    final ordered = list.whereType<Map>().toList()
      ..sort((a, b) => (priority['${a['type']}'] ?? 99)
          .compareTo(priority['${b['type']}'] ?? 99));
    for (final item in ordered) {
      final cipher = '${item['url'] ?? ''}';
      if (cipher.isEmpty) continue;
      try {
        final plain = decryptUrl(cipher);
        if (plain.startsWith('http')) return plain;
      } catch (_) {}
    }
    throw FormatException('ximalaya no playable url');
  }

  /// AES-128-ECB + URL-safe Base64 + PKCS7（encrypt 包按 PKCS7 自动去填充）。
  static String decryptUrl(String cipher) {
    final padded = cipher.length % 4 == 0
        ? cipher
        : cipher + '=' * (4 - cipher.length % 4);
    final raw = base64Url.decode(padded);
    if (raw.isEmpty || raw.length % 16 != 0) {
      throw const FormatException('invalid ximalaya cipher');
    }
    final key = enc.Key(Uint8List.fromList(_hexBytes(_aesKeyHex)));
    final aes = enc.AES(key, mode: enc.AESMode.ecb, padding: 'PKCS7');
    final plain = aes.decrypt(enc.Encrypted(Uint8List.fromList(raw)));
    return utf8.decode(plain);
  }

  static List<int> _hexBytes(String hex) {
    final out = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      out.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return out;
  }
}
