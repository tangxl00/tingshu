import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// v2.4.2：发现页磁盘缓存（对齐 iOS DiskDiscoverCache）。
/// - 分区键 `<source>|<category>`，存前 3 页；
/// - 24h TTL：仅新鲜缓存用于「打开秒显」，过期缓存仅在网络失败时兜底；
/// - 信封带 savedAt，旧裸数组按过期处理。
class _MemoryEntry {
  _MemoryEntry(this.albums, this.savedAt);
  final List<AppAlbum> albums;
  final int savedAt;
  bool fresh(Duration ttl) =>
      DateTime.now().millisecondsSinceEpoch - savedAt <= ttl.inMilliseconds;
}

class DiscoverCache {
  static const String _prefix = 'discover_cache_v242_';
  static const Duration ttl = Duration(hours: 24);
  static const int maxPages = 3;

  DiscoverCache._();
  static final DiscoverCache instance = DiscoverCache._();
  /// v2.5.4：内存缓存，切源时同步命中，避免磁盘读取与网络等待。
  final Map<String, _MemoryEntry> _memory = {};

  String _key(String section) => '$_prefix${section.replaceAll('/', '_')}';

  Future<void> save(String section, List<AppAlbum> albums) async {
    if (albums.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final envelope = <String, dynamic>{
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'albums': albums.map((a) => a.toJson()).toList(),
    };
    await prefs.setString(_key(section), jsonEncode(envelope));
    remember(section, albums);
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

  /// v2.5.4：同步读取 TTL 内内存缓存，未命中返回 null。
  List<AppAlbum>? peekFresh(String section) {
    final entry = _memory[_key(section)];
    if (entry == null || entry.albums.isEmpty || !entry.fresh(ttl)) return null;
    return entry.albums;
  }

  /// v2.5.4：写入内存缓存（磁盘写入由 [save] 负责）。
  void remember(String section, List<AppAlbum> albums) {
    if (albums.isEmpty) return;
    _memory[_key(section)] = _MemoryEntry(
      List<AppAlbum>.unmodifiable(albums),
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// v2.5.4：后台预热指定分区第 1 页；命中内存/磁盘新鲜缓存则跳过，失败静默。
  Future<void> prewarm(
    String section,
    Future<List<AppAlbum>> Function() fetch,
  ) async {
    if (peekFresh(section) != null) return;
    final disk = await loadFresh(section);
    if (disk.isNotEmpty) {
      remember(section, disk);
      return;
    }
    try {
      final albums = await fetch();
      if (albums.isNotEmpty) await save(section, albums);
    } catch (_) {
      // 预热失败静默：切到该源时走正常加载与错误提示。
    }
  }
}
