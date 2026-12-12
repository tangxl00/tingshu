import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// 听友FM 音源配置（v2.2.2 生成物，请勿手改——改 source_config.json 后运行
/// `python tools/gen_source_config.py` 重新生成）。内置兜底基线 + 运行时云函数下发覆盖。
class SourceConfigBaseline {
  SourceConfigBaseline._();

  static const int version = 1;
  static const String apiBase = 'https://tingyoufm.com/listening-api/';
  static const List<String> apiBases = <String>[
      'https://tingyoufm.com/listening-api/',
      'https://tingyou.fm/listening-api/',
  ];
  static const Map<String, String> headers = <String, String>{
    'x-listening-timezone': 'Asia/Shanghai',
  };
  static const List<String> allowedHosts = <String>[
      'tingyoufm.com',
      'tingyou.fm',
      'tingyou8.vip',
      'fdhtbz.cn',
  ];
}

/// 运行时配置（与 iOS RemoteSourceConfig / 云函数 source_config 同构）。
class RemoteSourceConfig {
  RemoteSourceConfig({
    required this.apiBase,
    required this.fallback,
    required this.headers,
    required this.allowedHosts,
  });

  final String apiBase;
  final List<String> fallback;
  final Map<String, String> headers;
  final List<String> allowedHosts;

  List<String> get bases {
    final out = <String>[apiBase];
    for (final b in fallback) {
      if (b.isNotEmpty && b != apiBase && !out.contains(b)) out.add(b);
    }
    return out;
  }

  static RemoteSourceConfig get baseline => RemoteSourceConfig(
        apiBase: SourceConfigBaseline.apiBase,
        fallback: SourceConfigBaseline.apiBases.skip(1).toList(),
        headers: Map<String, String>.from(SourceConfigBaseline.headers),
        allowedHosts: List<String>.from(SourceConfigBaseline.allowedHosts),
      );

  static RemoteSourceConfig? fromMap(Object? value) {
    if (value is! Map) return null;
    final base = value['apiBase'];
    if (base is! String || !base.startsWith('https://') || !base.endsWith('/')) return null;
    final fb = (value['fallback'] as List?)?.whereType<String>().toList() ?? <String>[];
    final headers = <String, String>{...SourceConfigBaseline.headers};
    final h = value['headers'] as Map?;
    if (h != null) h.forEach((k, v) => headers['$k'] = '$v');
    final allowed = (value['allowedHosts'] as List?)?.whereType<String>().toList() ??
        SourceConfigBaseline.allowedHosts;
    final merged = <String>{...SourceConfigBaseline.allowedHosts, ...allowed};
    return RemoteSourceConfig(
      apiBase: base,
      fallback: fb,
      headers: headers,
      allowedHosts: merged.toList(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'apiBase': apiBase,
        'fallback': fallback,
        'headers': headers,
        'allowedHosts': allowedHosts,
      };
}

/// 运行时配置缓存（SharedPreferences 持久化）。
class SourceConfigStore {
  SourceConfigStore._();

  static const String cacheKey = 'tingyouSourceConfigV1';
  static RemoteSourceConfig _current = RemoteSourceConfig.baseline;

  static RemoteSourceConfig get current => _current;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(cacheKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final obj = jsonDecode(raw);
      final cfg = RemoteSourceConfig.fromMap(obj);
      if (cfg != null) _current = cfg;
    } catch (_) {
      // 坏缓存忽略，用基线
    }
  }

  static Future<void> apply(Object? jsonValue) async {
    final cfg = RemoteSourceConfig.fromMap(jsonValue);
    if (cfg == null) return;
    _current = cfg;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(cacheKey, jsonEncode(cfg.toMap()));
  }

  /// 测试用重置
  static void resetForTest() => _current = RemoteSourceConfig.baseline;
}
