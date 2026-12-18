import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// v2.4.2：发现页磁盘缓存（对齐 iOS DiskDiscoverCache）。
/// - 分区键 `<source>|<category>`，存前 3 页；
/// - 24h TTL：仅新鲜缓存用于「打开秒显」，过期缓存仅在网络失败时兜底；
/// - 信封带 savedAt，旧裸数组按过期处理。
class DiscoverCache {
  static const String _prefix = 'discover_cache_v242_';
  static const Duration ttl = Duration(hours: 24);
  static const int maxPages = 3;

  DiscoverCache._();
  static final DiscoverCache instance = DiscoverCache._();

  String _key(String section) => '$_prefix${section.replaceAll('/', '_')}';

  Future<void> save(String section, List<AppAlbum> albums) async {
    if (albums.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final envelope = <String, dynamic>{
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'albums': albums.map((a) => a.toJson()).toList(),
    };
    await prefs.setString(_key(section), jsonEncode(envelope));
  }

  Future<List<AppAlbum>> load(String section) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(section));
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final list = decoded['albums'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((m) => AppAlbum.fromJson(m.cast<String, dynamic>()))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// 仅返回 TTL 内的缓存；过期或无时间戳返回空列表。
  Future<List<AppAlbum>> loadFresh(String section) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key(section));
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final savedAt = decoded['savedAt'];
      if (savedAt is! int) return const [];
      if (DateTime.now().millisecondsSinceEpoch - savedAt > ttl.inMilliseconds) {
        return const [];
      }
      final list = decoded['albums'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((m) => AppAlbum.fromJson(m.cast<String, dynamic>()))
          .toList();
    } catch (_) {
      return const [];
    }
  }
}
