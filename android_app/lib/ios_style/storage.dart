import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'source_registry.dart';

/// iOS DataStore + SwiftData 实体的 SharedPreferences 对等实现。
class LocalStore extends ChangeNotifier {
  LocalStore._();
  static final LocalStore instance = LocalStore._();

  static const _kFavorites = 'ty_favorites';
  static const _kHistories = 'ty_histories';
  static const _kImports = 'ty_imported_books';
  static const _kThemeMode = 'theme_mode';
  static const _kListeningTotal = 'listening_total_ms';
  static const _kListeningToday = 'listening_today_ms';
  static const _kListeningDay = 'listening_day';
  /// 优化·数据卡详情：按天收听时长 JSON（yyyy-MM-dd → 毫秒）
  static const _kListeningDaily = 'listening_daily_ms';
  /// 优化·章节书签
  static const _kBookmarks = 'chapter_bookmarks';
  /// 优化·跨源音量均衡
  static const _kVolumeBalance = 'source_volume_balance';
  static const _kSearchHistory = 'search_history';
  static const _kPlaybackSpeed = 'playback_speed';
  static const _kSourcePrefix = 'source_enabled_';
  // v2.0.10：连续听书天数
  static const _kStreak = 'listening_streak_days';
  static const _kLastListenDay = 'listening_last_day';

  SharedPreferences? _prefs;

  List<FavoriteRecord> _favorites = [];
  List<HistoryRecord> _histories = [];
  List<ImportedBook> _imports = [];
  List<String> _searchHistory = [];

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _prefs = prefs;
    _favorites = _decodeList(prefs.getString(_kFavorites))
        .map((e) => FavoriteRecord.fromJson(e))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _histories = _decodeList(prefs.getString(_kHistories))
        .map((e) => HistoryRecord.fromJson(e))
        .toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _imports = _decodeList(prefs.getString(_kImports))
        .map((e) => ImportedBook.fromJson(e))
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _searchHistory = prefs.getStringList(_kSearchHistory) ?? [];
    _rolloverDay();
    notifyListeners();
  }

  List<Map<String, dynamic>> _decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> _save() async {
    final prefs = _prefs;
    if (prefs == null) return;
    await Future.wait([
      prefs.setString(
        _kFavorites,
        jsonEncode(_favorites.map((e) => e.toJson()).toList()),
      ),
      prefs.setString(
        _kHistories,
        jsonEncode(_histories.map((e) => e.toJson()).toList()),
      ),
      prefs.setString(
        _kImports,
        jsonEncode(_imports.map((e) => e.toJson()).toList()),
      ),
    ]);
  }

  // ---------- 收藏 ----------

  List<FavoriteRecord> get favorites => List.unmodifiable(_favorites);

  bool isFavorite(String key) => _favorites.any((f) => f.key == key);

  Future<void> addFavorite(AppAlbum album) async {
    if (isFavorite(album.key)) return;
    _favorites.insert(0, FavoriteRecord.fromAlbum(album));
    await _save();
    notifyListeners();
  }

  Future<void> removeFavorite(String key) async {
    _favorites.removeWhere((f) => f.key == key);
    await _save();
    notifyListeners();
  }

  // ---------- 历史 ----------

  List<HistoryRecord> get histories => List.unmodifiable(_histories);

  HistoryRecord? historyFor(String key) {
    for (final h in _histories) {
      if (h.key == key) return h;
    }
    return null;
  }

  Future<void> upsertHistory(HistoryRecord record) async {
    _histories.removeWhere((h) => h.key == record.key);
    _histories.insert(0, record);
    await _save();
    notifyListeners();
  }

  Future<void> deleteHistory(String key) async {
    _histories.removeWhere((h) => h.key == key);
    await _save();
    notifyListeners();
  }

  Future<void> clearHistories() async {
    _histories.clear();
    await _save();
    notifyListeners();
  }

  // ---------- 导入 ----------

  List<ImportedBook> get importedBooks => List.unmodifiable(_imports);

  Future<ImportedBook> importLinks(String title, List<({String uri, String title})> links) async {
    final id = _imports.isEmpty
        ? 1
        : _imports.map((b) => b.id).reduce((a, b) => a > b ? a : b) + 1;
    final book = ImportedBook(
      id: id,
      title: title,
      kind: 'userlink',
      chapters: [
        for (var i = 0; i < links.length; i++)
          AppChapter(
            chapterId: i + 1,
            index: i,
            title: links[i].title,
            uri: links[i].uri,
          ),
      ],
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    _imports.insert(0, book);
    await _save();
    notifyListeners();
    return book;
  }

  Future<void> deleteImportedBook(int id) async {
    _imports.removeWhere((b) => b.id == id);
    await _save();
    notifyListeners();
  }

  // ---------- 音源开关 ----------

  bool isSourceEnabled(String source) {
    final value = _prefs?.getBool('$_kSourcePrefix$source');
    return value ?? true;
  }

  List<String> enabledSearchSources() =>
      SourceRegistry.searchSources.where(isSourceEnabled).toList();

  bool setSourceEnabledGuarded(String source, bool enabled) {
    if (!enabled && SourceRegistry.searchSources.contains(source)) {
      final others = SourceRegistry.searchSources
          .where((s) => s != source && isSourceEnabled(s));
      if (others.isEmpty) return false;
    }
    _prefs?.setBool('$_kSourcePrefix$source', enabled);
    notifyListeners();
    return true;
  }

  // ---------- 搜索历史 ----------

  List<String> get searchHistory => List.unmodifiable(_searchHistory);

  List<String> matchingSearchHistory(String keyword) {
    final kw = keyword.trim().toLowerCase();
    if (kw.isEmpty) return searchHistory;
    return _searchHistory.where((s) => s.toLowerCase().contains(kw)).toList();
  }

  Future<void> addSearchHistory(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    _searchHistory.removeWhere((s) => s.toLowerCase() == kw.toLowerCase());
    _searchHistory.insert(0, kw);
    if (_searchHistory.length > 20) {
      _searchHistory = _searchHistory.sublist(0, 20);
    }
    await _prefs?.setStringList(_kSearchHistory, _searchHistory);
    notifyListeners();
  }

  Future<void> removeSearchHistory(String keyword) async {
    _searchHistory.remove(keyword);
    await _prefs?.setStringList(_kSearchHistory, _searchHistory);
    notifyListeners();
  }

  Future<void> clearSearchHistory() async {
    _searchHistory.clear();
    await _prefs?.setStringList(_kSearchHistory, _searchHistory);
    notifyListeners();
  }

  // ---------- 外观 / 听书时长 / 倍速 ----------

  int get themeMode => _prefs?.getInt(_kThemeMode) ?? 2;

  Future<void> setThemeMode(int mode) async {
    await _prefs?.setInt(_kThemeMode, mode);
    notifyListeners();
  }

  String _todayKey() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }

  void _rolloverDay() {
    final prefs = _prefs;
    if (prefs == null) return;
    final today = _todayKey();
    if (prefs.getString(_kListeningDay) != today) {
      prefs.setString(_kListeningDay, today);
      prefs.setInt(_kListeningToday, 0);
    }
  }

  int get totalListeningMs => _prefs?.getInt(_kListeningTotal) ?? 0;

  int get todayListeningMs {
    _rolloverDay();
    return _prefs?.getInt(_kListeningToday) ?? 0;
  }

  Future<void> addListeningTime(int ms) async {
    if (ms <= 0) return;
    _rolloverDay();
    final prefs = _prefs;
    if (prefs == null) return;
    await Future.wait([
      prefs.setInt(_kListeningTotal, (prefs.getInt(_kListeningTotal) ?? 0) + ms),
      prefs.setInt(_kListeningToday, (prefs.getInt(_kListeningToday) ?? 0) + ms),
    ]);
    // 优化·数据卡详情：累计到当天
    final daily = _readDaily(prefs);
    final today = _todayKey();
    daily[today] = (daily[today] ?? 0) + ms;
    await prefs.setString(_kListeningDaily, jsonEncode(daily));
    // v2.0.10：连续天数（与 iOS nextStreak 同口径）
    final today = _todayKey();
    final last = prefs.getString(_kLastListenDay) ?? '';
    final next = nextStreak(lastDay: last, today: today,
        current: prefs.getInt(_kStreak) ?? 0);
    await prefs.setInt(_kStreak, next);
    await prefs.setString(_kLastListenDay, today);
    notifyListeners();
  }

  /// 纯函数：与 iOS ListeningTimeStore.nextStreak / previousDayKey 对等。
  static String previousDayKey(String day) {
    final d = DateTime.tryParse(day);
    if (d == null) return '';
    final prev = d.subtract(const Duration(days: 1));
    return '${prev.year}-${prev.month.toString().padLeft(2, '0')}-${prev.day.toString().padLeft(2, '0')}';
  }

  static int nextStreak({required String lastDay, required String today, required int current}) {
    if (lastDay == today) return current < 1 ? 1 : current;
    if (lastDay == previousDayKey(today)) return current + 1;
    return 1;
  }

  int get streakDays {
    final prefs = _prefs;
    if (prefs == null) return 0;
    final last = prefs.getString(_kLastListenDay) ?? '';
    if (last.isEmpty) return 0;
    final today = _todayKey();
    if (last == today || last == previousDayKey(today)) {
      return prefs.getInt(_kStreak) ?? 0;
    }
    return 0;
  }

  /// 优化·数据卡详情：读取按天时长字典
  Map<String, int> _readDaily(SharedPreferences prefs) {
    final raw = prefs.getString(_kListeningDaily);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return decoded.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  /// 优化·数据卡详情：近 N 天（含今天）收听时长，按日期升序，缺失补 0。
  List<({String day, int ms})> lastNDays([int days = 7]) {
    final prefs = _prefs;
    if (prefs == null) return [];
    final daily = _readDaily(prefs);
    final today = DateTime.now();
    final result = <({String day, int ms})>[];
    for (var i = days - 1; i >= 0; i--) {
      final d = today.subtract(Duration(days: i));
      final key = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      result.add((day: key, ms: daily[key] ?? 0));
    }
    return result;
  }

  // ---------- 章节书签 ----------
  List<Map<String, dynamic>> get bookmarks {
    final raw = _prefs?.getString(_kBookmarks);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final list = decoded.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
      list.sort((a, b) => (b['createdAt'] as num? ?? 0).compareTo(a['createdAt'] as num? ?? 0));
      return list;
    } catch (_) {
      return const [];
    }
  }

  static String bookmarkKey({required String src, required int albumId, required int chapterIdx}) =>
      '$src|$albumId|$chapterIdx';

  bool isBookmarked({required String src, required int albumId, required int chapterIdx}) {
    final key = bookmarkKey(src: src, albumId: albumId, chapterIdx: chapterIdx);
    return bookmarks.any((b) => bookmarkKey(
          src: b['src'] as String? ?? '',
          albumId: (b['albumId'] as num?)?.toInt() ?? 0,
          chapterIdx: (b['chapterIdx'] as num?)?.toInt() ?? 0,
        ) == key);
  }

  Future<bool> toggleBookmark({required String src, required int albumId,
      required int chapterIdx, required int positionMs, required String title}) async {
    final prefs = _prefs;
    if (prefs == null) return false;
    final key = bookmarkKey(src: src, albumId: albumId, chapterIdx: chapterIdx);
    var list = bookmarks;
    final idx = list.indexWhere((b) => bookmarkKey(
          src: b['src'] as String? ?? '',
          albumId: (b['albumId'] as num?)?.toInt() ?? 0,
          chapterIdx: (b['chapterIdx'] as num?)?.toInt() ?? 0,
        ) == key);
    if (idx >= 0) {
      list.removeAt(idx);
      await prefs.setString(_kBookmarks, jsonEncode(list));
      notifyListeners();
      return false;
    }
    list.add({
      'src': src, 'albumId': albumId, 'chapterIdx': chapterIdx,
      'positionMs': positionMs, 'title': title,
      'createdAt': DateTime.now().millisecondsSinceEpoch / 1000.0,
    });
    await prefs.setString(_kBookmarks, jsonEncode(list));
    notifyListeners();
    return true;
  }

  Future<void> removeBookmark({required String src, required int albumId, required int chapterIdx}) async {
    final prefs = _prefs;
    if (prefs == null) return;
    final key = bookmarkKey(src: src, albumId: albumId, chapterIdx: chapterIdx);
    final list = bookmarks.where((b) => bookmarkKey(
          src: b['src'] as String? ?? '',
          albumId: (b['albumId'] as num?)?.toInt() ?? 0,
          chapterIdx: (b['chapterIdx'] as num?)?.toInt() ?? 0,
        ) != key).toList();
    await prefs.setString(_kBookmarks, jsonEncode(list));
    notifyListeners();
  }

  // ---------- 跨源音量均衡 ----------
  double volumeFactor(String src) {
    final raw = _prefs?.getString(_kVolumeBalance);
    if (raw == null || raw.isEmpty) return 1.0;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final v = (decoded[src] as num?)?.toDouble() ?? 1.0;
      return v.clamp(0.5, 2.0).toDouble();
    } catch (_) {
      return 1.0;
    }
  }

  Future<void> setVolumeFactor(String src, double value) async {
    final raw = _prefs?.getString(_kVolumeBalance);
    Map<String, dynamic> decoded = {};
    if (raw != null && raw.isNotEmpty) {
      try { decoded = jsonDecode(raw) as Map<String, dynamic>; } catch (_) {}
    }
    decoded[src] = value.clamp(0.5, 2.0);
    await _prefs?.setString(_kVolumeBalance, jsonEncode(decoded));
    notifyListeners();
  }

  double get playbackSpeed {
    final value = _prefs?.getDouble(_kPlaybackSpeed) ?? 1.0;
    if (value < 0.5 || value > 4.0) return 1.0;
    return value;
  }

  Future<void> setPlaybackSpeed(double speed) async {
    await _prefs?.setDouble(_kPlaybackSpeed, speed);
    notifyListeners();
  }

  int skipIntro(String albumKey) => _prefs?.getInt('skip_intro_$albumKey') ?? 0;

  int skipOutro(String albumKey) => _prefs?.getInt('skip_outro_$albumKey') ?? 0;

  Future<void> setSkipIntro(String albumKey, int seconds) async {
    await _prefs?.setInt('skip_intro_$albumKey', seconds.clamp(0, 600).toInt());
    notifyListeners();
  }

  Future<void> setSkipOutro(String albumKey, int seconds) async {
    await _prefs?.setInt('skip_outro_$albumKey', seconds.clamp(0, 600).toInt());
    notifyListeners();
  }
}
