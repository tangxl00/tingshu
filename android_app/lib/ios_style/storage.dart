import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'listening.dart';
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
    _favorites =
        _decodeList(
            prefs.getString(_kFavorites),
          ).map((e) => FavoriteRecord.fromJson(e)).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _histories =
        _decodeList(
            prefs.getString(_kHistories),
          ).map((e) => HistoryRecord.fromJson(e)).toList()
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _imports =
        _decodeList(
            prefs.getString(_kImports),
          ).map((e) => ImportedBook.fromJson(e)).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _searchHistory = prefs.getStringList(_kSearchHistory) ?? [];
    _rolloverDay();
    notifyListeners();
  }

  List<Map<String, dynamic>> _decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } catch (_) {
      return [];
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

  bool flag(String key, {bool fallback = false}) =>
      _prefs?.getBool(key) ?? fallback;
  int number(String key, [int fallback = 0]) => _prefs?.getInt(key) ?? fallback;
  String text(String key) => _prefs?.getString(key) ?? '';
  int resume(int position, int elapsed) {
    final fixed = number('rewind_seconds');
    return (position -
            (!rewind || elapsed < 30000
                ? 0
                : fixed > 0
                ? fixed * 1000
                : rewindMs(elapsed)))
        .clamp(0, position);
  }

  List<AppAlbum> get queue =>
      _decodeList(text('next_books')).map(AppAlbum.fromJson).toList();
  Future<void> enqueue(AppAlbum book, {bool remove = false}) async {
    final list = queue..removeWhere((b) => b.key == book.key);
    if (!remove) list.add(book);
    await setOption('next_books', jsonEncode(list));
  }

  int? baseline(FavoriteRecord book) =>
      _prefs?.getInt('total_${book.key}') ??
      historyFor(book.key)?.total ??
      book.chapterCount;
  int get startup {
    final value = _prefs?.getInt('start_tab_v2');
    if (value != null && value >= 0 && value < 4) return value;
    final old = _prefs?.getInt('start_tab');
    return old == 1 || old == 3 ? old! : 0;
  }
  bool get rewind => _prefs?.getBool('auto_rewind') ?? true;
  int get step => _prefs?.getInt('seek_step') ?? 15;

  Future<void> setOption(String name, Object value) async {
    final p = _prefs!;
    if (value is int) await p.setInt(name, value);
    if (value is bool) await p.setBool(name, value);
    if (value is double) await p.setDouble(name, value);
    if (value is String) await p.setString(name, value);
    notifyListeners();
  }

  double speedFor(String key) =>
      _prefs?.getDouble('rate_$key') ?? playbackSpeed;
  String group(String key) => _prefs?.getString('group_$key') ?? '';
  bool pinned(String key) => _prefs?.getBool('pin_$key') ?? false;
  Set<String> finished(String key) =>
      (_prefs?.getStringList('done_$key') ?? []).toSet();
  Future<void> mark(String key, Iterable<int> ids, bool value) async {
    final done = finished(key);
    for (final id in ids) {
      if (value) {
        done.add('$id');
      } else {
        done.remove('$id');
      }
    }
    await _prefs!.setStringList('done_$key', done.toList());
    final idx = _histories.indexWhere((h) => h.key == key);
    if (idx >= 0) {
      final h = _histories[idx];
      _histories[idx] = HistoryRecord.fromJson({
        ...h.toJson(),
        'completedCount': done.length.clamp(0, h.total ?? done.length),
      });
      await _save();
    }
    notifyListeners();
  }

  List<HistoryRecord> bookmarks(String key) => _decodeList(
    _prefs?.getString('marks_$key'),
  ).map(HistoryRecord.fromJson).toList();
  Future<void> toggleMark(HistoryRecord h) async {
    final list = bookmarks(h.key);
    final n = list.indexWhere(
      (b) =>
          b.chapterId == h.chapterId &&
          b.positionMs ~/ 1000 == h.positionMs ~/ 1000,
    );
    if (n == -1) {
      list.insert(0, h);
    } else {
      list.removeAt(n);
    }
    await setOption(
      'marks_${h.key}',
      jsonEncode(list.map((b) => b.toJson()).toList()),
    );
  }

  Set<String> get libraryKeys => {
    for (final k in _prefs!.getKeys())
      if (RegExp(r'^(marks|done|group|pin|rate)_[\w.-]+:-?\d+$').hasMatch(k))
        k.substring(k.indexOf('_') + 1),
  };
  Future<void> mergeLibrary(
    List<FavoriteRecord> fav,
    List<HistoryRecord> hist,
    List<Map<String, dynamic>> books,
  ) async {
    final prefs = _prefs!;
    final favoritesByKey = {
      for (final f in [...fav, ..._favorites]) f.key: f,
    };
    final historyByKey = {for (final h in _histories) h.key: h};
    for (final h in hist) {
      final local = historyByKey[h.key];
      // 清空不会改变播放时间。相同进度的备份以清空后的状态为准。
      if (local == null || h.updatedAt > local.updatedAt) {
        historyByKey[h.key] = h;
      } else if (h.updatedAt == local.updatedAt && h.hiddenFromHistory) {
        historyByKey[h.key] = local.hideFromHistory();
      }
    }
    for (final b in books) {
      final String k = b['key'];
      final ids = finished(k)..addAll((b['done'] as List).cast<String>());
      final h = historyByKey[k];
      if (h != null) {
        historyByKey[k] = HistoryRecord.fromJson({
          ...h.toJson(),
          'completedCount': ids.length.clamp(0, h.total ?? ids.length),
        });
      }
      final marks = bookmarks(k);
      final split = k.split(':');
      for (final m in b['marks']) {
        if (marks.any(
          (entry) =>
              entry.chapterId == m['chapter'] &&
              entry.positionMs ~/ 1000 == m['position'] ~/ 1000,
        )) {
          continue;
        }
        marks.add(
          HistoryRecord(
            source: split.first,
            albumId: int.parse(split.last),
            albumTitle: h?.albumTitle ?? favoritesByKey[k]?.title ?? k,
            chapterIdx: 0,
            chapterId: m['chapter'],
            chapterTitle: m['title'],
            positionMs: m['position'],
            durationMs: 0,
            updatedAt: 0,
          ),
        );
      }
      await prefs.setString('group_$k', b['group']);
      await prefs.setBool('pin_$k', b['pinned']);
      await prefs.setDouble('rate_$k', (b['rate'] as num).toDouble());
      await prefs.setStringList('done_$k', ids.toList());
      await prefs.setString('marks_$k', jsonEncode(marks));
    }
    _favorites = favoritesByKey.values.toList()
      ..sort((x, y) => y.createdAt.compareTo(x.createdAt));
    _histories = historyByKey.values.toList()
      ..sort((x, y) => y.updatedAt.compareTo(x.updatedAt));
    await _save();
    notifyListeners();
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
    await removeFavorites({key});
  }

  /// 一次写入本次选中的收藏，不改历史、已听章节或本地文件。
  Future<List<FavoriteRecord>> removeFavorites(Set<String> keys) async {
    final removed = _favorites.where((book) => keys.contains(book.key)).toList();
    if (removed.isEmpty) return removed;
    final remaining = _favorites.where((book) => !keys.contains(book.key)).toList();
    await _persistFavorites(remaining);
    return removed;
  }

  Future<void> restoreFavorites(List<FavoriteRecord> removed) async {
    final existing = _favorites.map((book) => book.key).toSet();
    final restored = [..._favorites, ...removed.where((book) => existing.add(book.key))]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    await _persistFavorites(restored);
  }

  Future<void> _persistFavorites(List<FavoriteRecord> updated) async {
    final prefs = _prefs;
    if (prefs == null) throw StateError('书架尚未加载');
    final previous = _favorites;
    _favorites = updated;
    notifyListeners();
    try {
      final ok = await prefs.setString(_kFavorites, jsonEncode(updated.map((e) => e.toJson()).toList()));
      if (!ok) throw StateError('书架保存失败');
    } catch (_) {
      if (identical(_favorites, updated)) {
        _favorites = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  // ---------- 历史 ----------

  // 续听和备份使用完整进度，历史页、启动恢复只读取未清空的记录。
  List<HistoryRecord> get playbackRecords => List.unmodifiable(_histories);
  List<HistoryRecord> get histories =>
      List.unmodifiable(_histories.where((h) => !h.hiddenFromHistory));

  int _historyRevision = 0;
  int get historyRevision => _historyRevision;

  HistoryRecord? historyFor(String key) {
    for (final h in _histories) {
      if (h.key == key) return h;
    }
    return null;
  }

  Future<void> upsertHistory(
    HistoryRecord record, {
    int? playbackRevision,
  }) async {
    // 清空前已打开的章节仍会定时、暂停和退后台写入，但不能重建历史。
    if (playbackRevision != null && playbackRevision != _historyRevision) {
      if (!isFavorite(record.key) ||
          historyFor(record.key)?.hiddenFromHistory == false) return;
      record = record.hideFromHistory();
    }
    _histories.removeWhere((h) => h.key == record.key);
    _histories.insert(0, record);
    await _save();
    notifyListeners();
  }

  Future<void> deleteHistory(String key) async {
    await _prefs?.remove('done_$key');
    _histories.removeWhere((h) => h.key == key);
    await _save();
    notifyListeners();
  }

  Future<void> clearHistories() async {
    final shelf = _favorites.map((book) => book.key).toSet();
    final previous = _histories;
    _historyRevision++;
    _histories = [
      for (final h in previous)
        if (shelf.contains(h.key)) h.hideFromHistory(),
    ];
    await Future.wait<void>([
      _save(),
      for (final h in previous)
        if (!shelf.contains(h.key)) _prefs!.remove('done_${h.key}'),
    ]);
    notifyListeners();
  }

  // ---------- 导入 ----------

  List<ImportedBook> get importedBooks => List.unmodifiable(_imports);

  Future<ImportedBook> importLinks(
    String title,
    List<({String uri, String title})> links,
  ) async {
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
      final others = SourceRegistry.searchSources.where(
        (s) => s != source && isSourceEnabled(s),
      );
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
      prefs.setInt(
        _kListeningTotal,
        (prefs.getInt(_kListeningTotal) ?? 0) + ms,
      ),
      prefs.setInt(
        _kListeningToday,
        (prefs.getInt(_kListeningToday) ?? 0) + ms,
      ),
    ]);
    // 优化·数据卡详情：累计到当天
    final daily = _readDaily(prefs);
    final today = _todayKey();
    daily[today] = (daily[today] ?? 0) + ms;
    await prefs.setString(_kListeningDaily, jsonEncode(daily));
    // v2.0.10：连续天数（与 iOS nextStreak 同口径）
    final last = prefs.getString(_kLastListenDay) ?? '';
    final next = nextStreak(
      lastDay: last,
      today: today,
      current: prefs.getInt(_kStreak) ?? 0,
    );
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

  static int nextStreak({
    required String lastDay,
    required String today,
    required int current,
  }) {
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
      final key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      result.add((day: key, ms: daily[key] ?? 0));
    }
    return result;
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
