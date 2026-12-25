import 'package:dio/dio.dart';

import '../services/source_config.dart';
import 'models.dart';
import 'source_registry.dart';

class ApiException implements Exception {
  final String message;
  ApiException(this.message);

  @override
  String toString() => message;
}

Map<String, dynamic> asMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return value.cast<String, dynamic>();
  return <String, dynamic>{};
}

List<dynamic> asList(Object? value) {
  if (value is List) return value;
  return const [];
}

int asInt(Object? value, [int fallback = 0]) {
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? fallback;
}

String? asString(Object? value) {
  if (value == null) return null;
  final s = '$value';
  return s.isEmpty ? null : s;
}

/// 听友FM JSON API（对应 iOS APIClient + AlbumRepository）。
class TingYouApi {
  TingYouApi({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              // v2.2.0：听友FM 站点已迁至 tingyoufm.com（旧域 tingyou.fm 已下线）。
              // 新域 play 接口要求 x-listening-timezone 头，缺失会返回 404（实测）。
              baseUrl: 'https://tingyoufm.com/listening-api/',
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              headers: const {
                'User-Agent': 'TingYou-Android/1.0',
                'x-listening-timezone': 'Asia/Shanghai',
              },
            ));

  final Dio _dio;

  /// v2.1.2：连接级瞬时故障退避阶梯（对齐 iOS RetryConfig.transportBackoffSecs
  /// 前两档 0.5s / 1s）。冷启动恰逢 TLS 握手 / DNS / 连接复用抖动时，
  /// 重发请求会重建 TCP/TLS 连接，可显式覆盖该窗口。
  static const List<Duration> _retryBackoffs = [
    Duration(milliseconds: 500),
    Duration(milliseconds: 1000),
  ];

  /// 仅连接层瞬时故障重试；HTTP 4xx/5xx（badResponse）与取消不重试，
  /// 与 iOS ApiClient.execute 的「状态码判定在 catch 之外」口径一致。
  static bool _isRetryableDioError(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return true;
      case DioExceptionType.badResponse:
        // 网关类 502/503/504 与 iOS HttpRetryPolicy.retryableStatuses 同源。
        final code = e.response?.statusCode;
        return code == 502 || code == 503 || code == 504;
      default:
        return false;
    }
  }

  /// 会话内探测到的可用端点（内存，不持久化——换网络后主域可能恢复）。
  String? _preferredBase;

  /// 端点候选顺序：会话内已验证可用的优先，其后按配置（主域 → fallback）。
  List<String> get _orderedBases {
    final all = SourceConfigStore.current.bases;
    final pref = _preferredBase;
    if (pref != null && all.contains(pref)) {
      return <String>[pref, ...all.where((b) => b != pref)];
    }
    return all;
  }

  /// 合并请求头：配置头（含 x-listening-timezone）为基线，调用方覆盖。
  Map<String, String> _mergedHeaders(Map<String, String> extra) {
    final h = <String, String>{...SourceConfigStore.current.headers};
    h.addAll(extra);
    return h;
  }

  /// 统一请求出口（v2.2.2）：逐端点尝试，每端点内部最多 2 次连接级重试（0.5s/1s）。
  /// 成功即记入本会话优先端点；DNS/连接/TLS/502-504 失败切下一个端点。
  Future<T> _requestWithRetry<T>(
    Future<T> Function() request, {
    Map<String, String> headers = const <String, String>{},
  }) async {
    Object? lastError;
    for (final base in _orderedBases) {
      _dio.options.baseUrl = base;
      _dio.options.headers.addAll(_mergedHeaders(headers));
      for (var attempt = 0; attempt <= _retryBackoffs.length; attempt++) {
        try {
          final result = await request();
          _preferredBase = base;
          return result;
        } on DioException catch (e) {
          final canRetry = _isRetryableDioError(e);
          if (!canRetry || attempt >= _retryBackoffs.length) {
            lastError = e;
            break; // 该端点重试耗尽，切下一个端点
          }
          await Future<void>.delayed(_retryBackoffs[attempt]);
        }
      }
    }
    if (lastError is DioException) {
      throw ApiException('听友FM 请求失败：${lastError.message ?? lastError.type.name}');
    }
    throw ApiException('听友FM 请求失败：重试耗尽');
  }

  Future<Map<String, dynamic>> _get(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    // 听友FM 正常响应都带 detail:"成功"；与 iOS 一致仅以 HTTP 状态码判断成败。
    final res = await _requestWithRetry(
      () => _dio.get<dynamic>(path, queryParameters: query),
    );
    return asMap(res.data);
  }

  Future<Map<String, dynamic>> _postJson(
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final res = await _requestWithRetry(
      () => _dio.post<dynamic>(path, data: body),
    );
    return asMap(res.data);
  }

  Future<Map<String, dynamic>> _postForm(
    String path, {
    Map<String, String>? fields,
  }) async {
    final res = await _requestWithRetry(
      () => _dio.post<dynamic>(
        path,
        data: fields,
        options: Options(contentType: Headers.formUrlEncodedContentType),
      ),
    );
    return asMap(res.data);
  }

  AppAlbum _albumFromDto(Map<String, dynamic> m) => AppAlbum(
        albumId: asInt(m['id']),
        title: asString(m['title']) ?? '',
        author: asString(m['author']),
        teller: asString(m['teller']),
        // 服务端实际返回 snake_case；保留 camelCase 兼容以便测试桩/未来改版不失效。
        coverUrl: asString(m['cover_url']) ?? asString(m['coverUrl']),
        intro: asString(m['intro']) ?? asString(m['description']) ?? asString(m['synopsis']),
        chapterCount: m['count'] == null ? null : asInt(m['count']),
        playCount: (m['play_count'] ?? m['playCount']) == null
            ? null
            : asInt(m['play_count'] ?? m['playCount']),
        updatedAt: int.tryParse('${m["updated_at"]??m["updatedAt"]}')??DateTime.tryParse('${m["updated_at"]??m["updatedAt"]}')?.millisecondsSinceEpoch,
        status: m['status'] == null ? null : asInt(m['status']),
        available: m['available'] as bool?,
        source: SourceRegistry.tingyou,
      );

  AppChapter _chapterFromDto(Map<String, dynamic> m) => AppChapter(
        chapterId: asInt(m['id']),
        index: asInt(m['index']),
        title: asString(m['title']) ?? '',
        durationSec: m['duration'] == null ? null : asInt(m['duration']),
      );

  Future<({List<AppAlbum> items, bool hasMore})> rank({
    required String section,
    int page = 1,
  }) async {
    final body = await _get('rank', query: {'section': section, 'page': page});
    final items = asList(body['items'])
        .whereType<Map>()
        .map((e) => _albumFromDto(asMap(e)))
        .toList();
    return (items: items, hasMore: _hasMore(body));
  }

  /// v2.4.7 · 三段式真分类：category=1 评书 / category=2 小说，可加 type 细分。
  Future<({List<AppAlbum> items, bool hasMore})> category({
    required int catId,
    int? typeId,
    int page = 1,
  }) async {
    final query = <String, dynamic>{
      'category': catId,
      'cat_id': catId,
      'page': page,
    };
    if (typeId != null) {
      query['type'] = typeId;
      query['type_id'] = typeId;
    }
    final body = await _get('category', query: query);
    final items = asList(body['data'])
        .whereType<Map>()
        .map((e) => _albumFromDto(asMap(e)))
        .toList();
    final p = asInt(body['page'], 1);
    final pages = asInt(body['pages'], 1);
    return (items: items, hasMore: p < pages);
  }

  Future<({List<AppAlbum> items, bool hasMore})> search({
    required String keyword,
    int page = 1,
  }) async {
    final body =
        await _postJson('search', body: {'keyword': keyword, 'page': page});
    final items = asList(body['results'])
        .whereType<Map>()
        .map((e) => _albumFromDto(asMap(e)))
        .toList();
    return (items: items, hasMore: _hasMore(body));
  }

  static bool _hasMore(Map<String, dynamic> body) =>
      body['has_more'] == true || body['hasMore'] == true;

  Future<AppAlbum> detail(int albumId) async {
    final body = await _get('album/$albumId');
    return _albumFromDto(body);
  }

  Future<List<AppChapter>> chapters(int albumId) async {
    final body = await _get('chapters/$albumId');
    return asList(body['chapters'])
        .whereType<Map>()
        .map((e) => _chapterFromDto(asMap(e)))
        .toList();
  }

  Future<String> playUrl(int albumId, int chapterIdx) async {
    final body = await _postForm('play', fields: {
      'album_id': '$albumId',
      'chapter_idx': '$chapterIdx',
    });
    final url = asString(body['play_url']) ?? asString(body['playUrl']);
    if (url == null || url.isEmpty) {
      throw ApiException('听友FM 未返回播放地址');
    }
    return url;
  }
}
