import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v2.2.6 · 唔语付费网关客户端（与 iOS WuyuGateway.swift 对称）。
///
/// 网关地址/路径/方法/鉴权头/响应字段全部由云函数 /latest 下发的 gateway 配置
/// 提供，App 不写死端点——第三方网关改版只改云端配置。
/// token 为服务端 HS256 签发的 Bearer JWT，App 不能本地生成；
/// 通过深链 tingshu://settoken?jwt=... 写入（TG /settoken 机器人回链）。
/// 无 token/无配置/请求失败 → 抛 [GatewayException]，由调用方回落原付费提示。
class GatewayConfig {
  final String baseUrl;
  final String resolvePath;
  final String method;
  final String authScheme;
  final String responseUrlField;
  final bool enabled;
  final Map<String, String> extraQuery;
  final List<String> allowHosts;

  const GatewayConfig({
    required this.baseUrl,
    required this.resolvePath,
    required this.method,
    required this.authScheme,
    required this.responseUrlField,
    required this.enabled,
    required this.extraQuery,
    required this.allowHosts,
  });

  static GatewayConfig? fromMap(Object? value) {
    if (value is! Map) return null;
    final base = value['baseUrl'];
    final path = value['resolvePath'];
    if (base is! String || !base.startsWith('https://')) return null;
    if (path is! String || path.isEmpty) return null;
    final extra = <String, String>{};
    final q = value['query'] as Map?;
    if (q != null) q.forEach((k, v) => extra['$k'] = '$v');
    final hosts = (value['allowHosts'] as List?)?.whereType<String>().toList() ?? <String>[];
    return GatewayConfig(
      baseUrl: base,
      resolvePath: path.startsWith('/') ? path : '/$path',
      method: ((value['method'] as String?) ?? 'GET').toUpperCase(),
      authScheme: (value['authScheme'] as String?) ?? 'Bearer',
      responseUrlField: (value['urlKeyPath'] as String?) ?? 'url',
      enabled: (value['enabled'] as bool?) ?? true,
      extraQuery: extra,
      allowHosts: hosts,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'baseUrl': baseUrl,
        'resolvePath': resolvePath,
        'method': method,
        'authScheme': authScheme,
        'urlKeyPath': responseUrlField,
        'enabled': enabled,
        'query': extraQuery,
        'allowHosts': allowHosts,
      };

  Uri buildUri({required String source, required int albumId, required int chapterId}) {
    final uri = Uri.parse(baseUrl);
    final query = <String, String>{...extraQuery};
    query['source'] = source;
    query['albumId'] = '$albumId';
    query['chapterId'] = '$chapterId';
    return uri.replace(path: resolvePath, queryParameters: query);
  }

  /// 从点分路径提取直链；仅接受 http(s)。
  static String extractUrl(Object? body, String field) {
    Object? cursor = body;
    for (final key in field.split('.')) {
      if (cursor is! Map) throw const GatewayException.resolveFailed();
      cursor = cursor[key];
    }
    if (cursor is! String || !cursor.startsWith('http')) {
      throw const GatewayException.resolveFailed();
    }
    return cursor;
  }
}

class GatewayException implements Exception {
  final String message;
  const GatewayException._(this.message);

  const GatewayException.notConfigured() : this._('网关尚未配置');
  const GatewayException.noToken() : this._('尚未设置网关鉴权，请在「我的 → 网关鉴权」配置');
  const GatewayException.authExpired() : this._('网关鉴权已过期，请重新抓取并配置 token');
  const GatewayException.resolveFailed() : this._('网关解析失败，请稍后重试');

  @override
  String toString() => message;
}

class GatewayConfigStore {
  GatewayConfigStore._();

  static const String cacheKey = 'tingyouGatewayConfigV1';
  static GatewayConfig? _current;

  static GatewayConfig? get current => _current;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(cacheKey);
    if (raw == null || raw.isEmpty) return;
    try {
      _current = GatewayConfig.fromMap(jsonDecode(raw));
    } catch (_) {
      _current = null;
    }
  }

  static Future<void> apply(Object? jsonValue) async {
    final cfg = GatewayConfig.fromMap(jsonValue);
    if (cfg == null) return;
    _current = cfg;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(cacheKey, jsonEncode(cfg.toMap()));
  }

  static void resetForTest() => _current = null;
}

class GatewayTokenStore {
  GatewayTokenStore._();

  static const String key = 'tingyouGatewayJwtV1';

  static Future<String?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(key) ?? '';
    return v.isEmpty ? null : v;
  }

  static Future<void> save(String jwt) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jwt);
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}

class WuyuGateway {
  WuyuGateway({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  Future<String> resolve({
    required String source,
    required int albumId,
    required int chapterId,
  }) async {
    final config = GatewayConfigStore.current;
    if (config == null || !config.enabled) throw const GatewayException.notConfigured();
    final token = await GatewayTokenStore.read();
    if (token == null) throw const GatewayException.noToken();

    final uri = config.buildUri(source: source, albumId: albumId, chapterId: chapterId);
    late final Response<dynamic> resp;
    try {
      resp = await _dio.request<dynamic>(
        uri.toString(),
        method: config.method,
        options: Options(
          headers: <String, dynamic>{
            'Authorization': '${config.authScheme} $token',
            'Accept': 'application/json',
          },
          validateStatus: (_) => true,
        ),
      );
    } catch (_) {
      throw const GatewayException.resolveFailed();
    }
    final status = resp.statusCode ?? 0;
    if (status == 401 || status == 403) {
      throw const GatewayException.authExpired();
    }
    if (status < 200 || status >= 300) {
      throw const GatewayException.resolveFailed();
    }
    return GatewayConfig.extractUrl(resp.data, config.responseUrlField);
  }
}
