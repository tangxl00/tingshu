import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../services/app_update.dart';
import '../services/usage_tracker.dart';
import 'audio_cache.dart';
import 'models.dart';
import 'source_router.dart';
import 'tingyou_api.dart';
import 'storage.dart';

enum SleepMode {
  off,
  chapterEnd,
  twoChapters,
  threeChapters,
  minutes5,
  minutes10,
  minutes15,
  minutes30,
  minutes45,
  minutes60,
  minutes90,
  scheduled,
}

class SleepConfig {
  final SleepMode mode;
  final DateTime? startedAt;
  final DateTime? scheduledAt;

  static DateTime nextClockTime(DateTime now, int hour, int minute) {
    final today = DateTime(now.year, now.month, now.day, hour, minute);
    return today.isAfter(now)
        ? today
        : DateTime(now.year, now.month, now.day + 1, hour, minute);
  }

  const SleepConfig({required this.mode, this.startedAt, this.scheduledAt});

  int get minutes {
    switch (mode) {
      case SleepMode.minutes5:
        return 5;
      case SleepMode.minutes10:
        return 10;
      case SleepMode.minutes90:
        return 90;
      case SleepMode.minutes15:
        return 15;
      case SleepMode.minutes30:
        return 30;
      case SleepMode.minutes45:
        return 45;
      case SleepMode.minutes60:
        return 60;
      default:
        return 0;
    }
  }
}

/// iOS PlaybackManager 对等实现：章节队列 + 断点续播 + 倍速 + 定时 + 失败重试。
class PlaybackManager extends ChangeNotifier {
  /// 播放中预缓存的后续章节数（用户要求：后 5 章）。
  static const int prefetchAheadCount = 5;

  /// v2.4.2：弱网自适应——连续失败 ≥2 次降到 2 章（对齐 iOS）。
  static const int weakNetworkFailureThreshold = 2;
  static const int weakNetworkPrefetchCount = 2;
  static int prefetchAheadCountFor(int consecutiveFailures) =>
      consecutiveFailures >= weakNetworkFailureThreshold
      ? weakNetworkPrefetchCount
      : prefetchAheadCount;

  /// v2.4.2：失败重试指数退避——0.5s * 2^(attempt-1)，上限 4s。
  static int retryDelayMs(int attempt) {
    final a = attempt < 1 ? 1 : attempt;
    final shift = a - 1 > 3 ? 3 : a - 1;
    final ms = 500 * (1 << shift);
    return ms > 4000 ? 4000 : ms;
  }

  /// 纯函数：当前章之后的预取窗口，便于测试锁定口径。
  static List<int> prefetchWindow({
    required int currentIndex,
    required int totalCount,
    int? aheadCount,
  }) {
    final start = currentIndex + 1;
    if (start < 0 || start >= totalCount) return const [];
    final ahead = aheadCount ?? prefetchAheadCount;
    final end = start + ahead < totalCount ? start + ahead : totalCount;
    return [for (var i = start; i < end; i++) i];
  }

  PlaybackManager._({required SourceRouter router, required LocalStore store})
    : _router = router,
      _store = store {
    _player.stream.position.listen(_onPosition);
    _player.stream.duration.listen(_onDuration);
    _player.stream.playing.listen(_onPlaying);
    _player.stream.completed.listen(_onCompleted);
    AppUpdate.policy.requiredUpdate.addListener(_onUpdatePolicy);
  }

  static final PlaybackManager instance = PlaybackManager._(
    router: SourceRouter(
      importedBooks: () => LocalStore.instance.importedBooks,
    ),
    store: LocalStore.instance,
  );

  final Player _player = Player();
  final SourceRouter _router;
  final LocalStore _store;

  AppAlbum? _currentAlbum;
  List<AppChapter> _currentChapters = const [];
  int _currentChapterIdx = -1;
  int _alternativeIdx = 0;

  int _positionMs = 0;
  int _durationMs = 0;
  bool _isPlaying = false;
  bool _isChapterLoading = false;
  String? _playbackError;

  SleepConfig _sleepConfig = const SleepConfig(mode: SleepMode.off);
  Timer? _sleepTimer;
  Timer? _fadeTimer;
  Timer? _prefetchTimer;

  /// v2.4.2：连续重试次数（指数退避用），成功起播后清零。
  int _retryAttempt = 0;
  int chaptersLeft = 0;
  bool _ending = false;
  int? _pausedAt;
  int _generation = 0;
  Timer? _countdown;
  DateTime? _deadline;
  String get sleepLabel {
    if (chaptersLeft > 0) {
      return chaptersLeft == 1 ? '本章结束' : '剩 $chaptersLeft 章';
    }
    if (_deadline == null) return '定时';
    final secs = _deadline!
        .difference(DateTime.now())
        .inSeconds
        .clamp(0, 90000);
    return '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
  }

  int _resumeAt(int position, int? when) => _store.resume(
    position,
    when == null ? 0 : DateTime.now().millisecondsSinceEpoch - when,
  );
  Future<void> boost(bool held) =>
      _player.setRate(held ? speed.clamp(2.0, 4.0).toDouble() : speed);
  Future<bool> applyFilters() async {
    final filters = [
      if (_store.flag('normalize')) 'dynaudnorm=f=150:g=9',
      if (_store.flag('skip_silence'))
        'silenceremove=stop_periods=-1:stop_duration=1.2:stop_threshold=-50dB:stop_silence=0.3',
    ];
    try {
      final native = _player.platform;
      if (native is! NativePlayer) return false;
      await native.setProperty(
        'af',
        filters.isEmpty ? '' : 'lavfi=[${filters.join(",")}]',
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> startBook(AppAlbum book) async {
    final gen = _generation;
    final history = _store.historyFor(book.key);
    final list = await _router.chapters(book);
    if (list.isEmpty || gen != _generation) return false;
    final idx = history?.locate(list) ?? 0;
    if (idx < 0 || list[idx].paid) return false;
    await playQueue(
      album: book,
      chapters: list,
      start: idx,
      startPosMs: history == null
          ? 0
          : _resumeAt(history.positionMs, history.updatedAt),
    );
    if (_currentAlbum?.key != book.key || _playbackError != null) return false;
    await _store.enqueue(book, remove: true);
    return true;
  }

  Future<bool> openHistory(HistoryRecord h) async {
    final gen = _generation;
    final list = await _router.chapters(h.toAlbum());
    if (gen != _generation) return false;
    final index = h.locate(list);
    if (index < 0 || list[index].paid) return false;
    await playQueue(
      album: h.toAlbum(),
      chapters: list,
      start: index,
      startPosMs: _resumeAt(h.positionMs, h.updatedAt),
    );
    return true;
  }

  /// v2.0.10：定时淡出——到期前 30 秒线性降音量到 0（与 iOS fadeVolume 对等）。
  static const int fadeOutSeconds = 30;
  static double fadeVolume(double elapsed, {double duration = 30.0}) {
    if (duration <= 0) return 0;
    final p = (elapsed / duration).clamp(0.0, 1.0);
    return 1 - p;
  }

  int _lastHistoryWriteMs = 0;
  int _playbackRevision = 0;
  int _lastListeningTickMs = 0;
  bool _silentWrite = false;

  AppAlbum? get currentAlbum => _currentAlbum;
  List<AppChapter> get currentChapters => _currentChapters;
  int get currentChapterIdx => _currentChapterIdx;
  String get currentAlbumTitle => _currentAlbum?.title ?? '';
  String get currentChapterTitle {
    if (_currentChapterIdx < 0 ||
        _currentChapterIdx >= _currentChapters.length) {
      return '';
    }
    return _currentChapters[_currentChapterIdx].title;
  }

  String? get coverUrl => _currentAlbum?.coverUrl;
  int get positionMs => _positionMs;
  int get durationMs => _durationMs;
  bool get isPlaying => _isPlaying;
  bool get isChapterLoading => _isChapterLoading;
  String? get playbackError => _playbackError;
  SleepConfig get sleepConfig => _sleepConfig;
  double get speed => _store.speedFor(_currentAlbum?.key ?? '');
  AppChapter? get current =>
      _currentChapterIdx < 0 ? null : _currentChapters[_currentChapterIdx];

  bool get hasMedia => _currentAlbum != null;

  bool get updateRequired => AppUpdate.policy.requiredUpdate.value != null;

  void _onUpdatePolicy() {
    if (updateRequired) {
      _generation++; // 使正在解析的播放请求、自动连播和重试失效。
      _prefetchTimer?.cancel();
      if (_isChapterLoading) {
        _silentWrite = true;
        _isChapterLoading = false;
      }
      unawaited(pause());
    }
    // 立即更新系统媒体会话，策略失效时不自动恢复出声。
    notifyListeners();
  }

  /// 桌面音量滑条入口：仅转发到 media_kit Player，不改播放逻辑。
  Future<void> setVolume(double value) async {
    await _player.setVolume(value.clamp(0.0, 1.0).toDouble() * 100);
  }

  int get skipIntro =>
      _currentAlbum == null ? 0 : _store.skipIntro(_currentAlbum!.key);
  int get skipOutro =>
      _currentAlbum == null ? 0 : _store.skipOutro(_currentAlbum!.key);

  /// 启动恢复：读最新历史 → 重建队列 → 静默定位，不自动出声。
  Future<void> restoreLastSession() async {
    final revision = _store.historyRevision;
    final latest = _store.histories.firstOrNull;
    if (latest == null) return;
    if (!hasMedia) AudioCache.instance.prioritize(latest.key, [latest.chapterIdx]);
    try {
      final chapters = await _router.chapters(latest.toAlbum());
      if (chapters.isEmpty) return;
      final pos = latest.locate(chapters);
      if (pos < 0 || hasMedia || revision != _store.historyRevision) return;
      _pausedAt = latest.updatedAt;
      prepareQueue(
        album: latest.toAlbum(),
        chapters: chapters,
        start: pos,
        startPosMs: latest.positionMs,
        silentWrite: true,
      );
    } catch (e) {
      debugPrint('[PlaybackManager] restore failed: $e');
    }
  }

  void prepareQueue({
    required AppAlbum album,
    required List<AppChapter> chapters,
    required int start,
    int startPosMs = 0,
    bool silentWrite = false,
  }) {
    if (chapters.isEmpty) return;
    _generation++;
    _currentAlbum = album;
    _currentChapters = List.unmodifiable(chapters);
    _currentChapterIdx = start.clamp(0, chapters.length - 1).toInt();
    _prioritizeCurrent();
    _positionMs = startPosMs;
    _durationMs = (chapters[_currentChapterIdx].durationSec ?? 0) * 1000;
    _playbackError = null;
    _silentWrite = silentWrite;
    _alternativeIdx = 0;
    notifyListeners();
  }

  Future<void> playQueue({
    required AppAlbum album,
    required List<AppChapter> chapters,
    int start = 0,
    int startPosMs = 0,
    bool silentWrite = false,
  }) async {
    if (updateRequired) return;
    prepareQueue(
      album: album,
      chapters: chapters,
      start: start,
      startPosMs: startPosMs,
      silentWrite: silentWrite,
    );
    await _openCurrent(autoPlay: true, startPosMs: startPosMs);
    await flushProgress();
  }

  Future<void> playChapterAt(int index, {int? offset}) async {
    if (updateRequired || index < 0 || index >= _currentChapters.length) return;
    final resumeMs = offset ?? (index == _currentChapterIdx ? _positionMs : 0);
    _durationMs = (_currentChapters[index].durationSec ?? 0) * 1000;
    _currentChapterIdx = index;
    _prioritizeCurrent();
    // seek 是异步的，_onPosition 可能尚未回传；先把位置对齐到本次起播点，
    // 否则下面 flushProgress 会把上一章的位置写成新章进度（对齐 iOS
    // loadCurrentChapter 的 currentPositionMs = startMs）。
    _positionMs = resumeMs;
    notifyListeners();
    await _openCurrent(autoPlay: true, startPosMs: resumeMs);
    // v2.0.5 修复「收听进度回退到上一集」：
    // 原实现切章后新章的首次历史落盘要等 _onPosition 的 5s 节流，
    // 用户若在 5s 内退出（或杀进程），历史停留在上一章 → 重进回退。
    // 这里在新章 open 成功后立即落一条起点记录（对齐 iOS
    // loadCurrentChapter 的 recordHistory(force:true, positionMs:startMs)）。
    await flushProgress();
  }

  void _prioritizeCurrent() {
    final album = _currentAlbum;
    if (album == null || _currentChapterIdx < 0) return;
    AudioCache.instance.prioritize(
      album.key,
      _currentChapters.skip(_currentChapterIdx).take(prefetchAheadCount + 1).map((c) => c.index),
    );
  }

  Future<void> _openCurrent({
    required bool autoPlay,
    int startPosMs = 0,
  }) async {
    final album = _currentAlbum;
    if (updateRequired || album == null || _currentChapterIdx < 0) return;
    final chapter = _currentChapters[_currentChapterIdx];
    _positionMs = startPosMs;
    _playbackRevision = _store.historyRevision;
    final generation = ++_generation;
    _isChapterLoading = true;
    _silentWrite = false;
    _pausedAt = null;
    _playbackError = null;
    notifyListeners();

    try {
      if (_player.state.playing) await _player.pause();
      if (generation != _generation) return;
      final cacheKey = AudioCache.keyFor(album.key, chapter.index);
      final cached = await AudioCache.instance.cachedFile(cacheKey);
      if (generation != _generation) return;
      if (cached != null) {
        // 命中预缓存：直接播本地文件，无需重新解析签名直链。
        _alternativeIdx = 0;
        await _openResolved(
          ResolvedAudio(url: cached.path),
          generation: generation,
          autoPlay: autoPlay,
          startPosMs: startPosMs,
          localFile: cached,
        );
      } else {
        final resolved = await _router.playUrl(album, chapter);
        if (generation != _generation) return;
        _alternativeIdx = 0;
        await _openResolved(
          resolved,
          generation: generation,
          autoPlay: autoPlay,
          startPosMs: startPosMs,
        );
      }
      if (generation != _generation) return;
      await _player.setRate(speed);
      if (generation != _generation) return;
      if (_store.flag('normalize') || _store.flag('skip_silence')) {
        await applyFilters();
      }
      _lastListeningTickMs = DateTime.now().millisecondsSinceEpoch;
      _schedulePrefetch();
    } catch (e) {
      if (generation != _generation) return;
      _playbackError = '加载失败：${_describe(e)}';
      // v2.4.6：匿名播放失败计数（短码，不含原文）。
      UsageTracker.instance.recordPlayFailure('PLAYBACK');
      _isChapterLoading = false;
      notifyListeners();
    }
  }

  Future<void> _openResolved(
    ResolvedAudio resolved, {
    required int generation,
    required bool autoPlay,
    int startPosMs = 0,
    File? localFile,
  }) async {
    if (localFile != null) {
      await _player.open(Media(localFile.path), play: autoPlay);
      if (generation != _generation) return;
      if (startPosMs > 0) {
        await _player.seek(Duration(milliseconds: startPosMs));
      }
      if (generation != _generation) return;
      _isPlaying = autoPlay;
      _isChapterLoading = false;
      _playbackError = null;
      notifyListeners();
      return;
    }

    final urls = <String>[resolved.url, ...resolved.alternatives];
    Object? lastError;
    for (var i = _alternativeIdx; i < urls.length; i++) {
      try {
        await _player.open(
          Media(urls[i], httpHeaders: resolved.headers),
          play: autoPlay,
        );
        if (generation != _generation) return;
        _alternativeIdx = i;
        if (startPosMs > 0) {
          await _player.seek(Duration(milliseconds: startPosMs));
        }
        if (generation != _generation) return;
        _isPlaying = autoPlay;
        _isChapterLoading = false;
        _playbackError = null;
        _retryAttempt = 0; // v2.4.2：成功起播重置退避计数
        notifyListeners();
        return;
      } catch (e) {
        if (generation != _generation) return;
        lastError = e;
      }
    }
    throw lastError ?? '没有可用的音频地址';
  }

  /// 当前章起播后，后台预缓存后续 5 章。
  /// 延迟 300ms 启动，避免与首章起播竞争带宽；失败静默，不影响播放。
  void _schedulePrefetch() {
    _prefetchTimer?.cancel();
    final generation = _generation;
    _prefetchTimer = Timer(const Duration(milliseconds: 300), () async {
      final album = _currentAlbum;
      if (album == null) return;
      // v2.4.2：上次播放失败时按弱网收缩预取窗口，减少无效请求。
      final failureHint = _playbackError != null
          ? weakNetworkFailureThreshold
          : 0;
      final indices = prefetchWindow(
        currentIndex: _currentChapterIdx,
        totalCount: _currentChapters.length,
        aheadCount: prefetchAheadCountFor(failureHint),
      );
      for (final idx in indices) {
        if (generation != _generation) return;
        final chapter = _currentChapters[idx];
        final key = AudioCache.keyFor(album.key, chapter.index);
        if (await AudioCache.instance.cachedFile(key) != null) continue;
        try {
          final resolved = await _router.playUrl(album, chapter);
          await AudioCache.instance.prefetch(key: key, audio: resolved);
        } catch (e) {
          debugPrint(
            '[PlaybackManager] prefetch chapter ${chapter.index} failed: $e',
          );
        }
      }
    });
  }

  Future<void> retryCurrentChapter() async {
    final generation = _generation;
    // v2.4.2：重试前指数退避，避免服务端抖动时的密集无效请求。
    await Future<void>.delayed(
      Duration(milliseconds: retryDelayMs(_retryAttempt + 1)),
    );
    if (generation != _generation || _isChapterLoading) return;
    _retryAttempt++;
    await _openCurrent(autoPlay: true, startPosMs: _positionMs);
  }

  Future<void> togglePlayPause() async {
    if (!hasMedia || _currentChapterIdx < 0) return;
    if (_isChapterLoading) return;
    if (_player.state.playing) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> pause() async {
    if (!_isPlaying && !_player.state.playing) return;
    _pausedAt = DateTime.now().millisecondsSinceEpoch;
    await _player.pause();
    _isPlaying = false;
    await flushProgress();
    notifyListeners();
  }

  Future<void> resume() async {
    if (updateRequired || !hasMedia || _isChapterLoading || _player.state.playing) return;
    _playbackRevision = _store.historyRevision;
    final at = _resumeAt(_positionMs, _pausedAt);
    _pausedAt = null;
    if (_silentWrite || _playbackError != null) {
      await _openCurrent(autoPlay: true, startPosMs: at);
      return;
    }
    if (at != _positionMs) await seek(at);
    if (updateRequired) return;
    await _player.play();
    if (updateRequired) {
      await _player.pause();
      return;
    }
    _isPlaying = true;
    UsageTracker.instance.recordSourcePlay(_currentAlbum!.source);
    notifyListeners();
  }

  Future<void> seek(int positionMs) async {
    if (updateRequired) return;
    positionMs = positionMs
        .clamp(0, _durationMs > 0 ? _durationMs : 0x7fffffff)
        .toInt();
    _pausedAt = null;
    if (_silentWrite) {
      _positionMs = positionMs;
      notifyListeners();
      return;
    }
    _positionMs = positionMs;
    try {
      await _player.seek(Duration(milliseconds: positionMs));
    } catch (_) {}
    notifyListeners();
  }

  Future<void> seekRelative(int deltaMs) async {
    await seek(_positionMs + deltaMs);
  }

  Future<void> nextChapter() async {
    if (_currentChapterIdx + 1 >= _currentChapters.length) return;
    await flushProgress();
    await playChapterAt(_currentChapterIdx + 1);
  }

  Future<void> previousChapter() async {
    if (_positionMs > 3000) {
      await seek(0);
      return;
    }
    if (_currentChapterIdx - 1 < 0) return;
    await flushProgress();
    await playChapterAt(_currentChapterIdx - 1);
  }

  Future<void> setSpeed(double speed) async {
    final clamped = speed.clamp(0.5, 4.0).toDouble();
    await _player.setRate(clamped);
    if (hasMedia) await _store.setOption('rate_${_currentAlbum!.key}', clamped);
    notifyListeners();
  }

  void applySleepTimer(SleepConfig config) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    unawaited(_player.setVolume(100.0));
    chaptersLeft = switch (config.mode) {
      SleepMode.chapterEnd => 1,
      SleepMode.twoChapters => 2,
      SleepMode.threeChapters => 3,
      _ => 0,
    };
    _countdown?.cancel();
    _deadline = null;
    _sleepConfig = config;
    if (config.mode != SleepMode.off && current != null) {
      final h = snapshot();
      unawaited(_store.setOption('sleep_start', jsonEncode(h)));
    }
    if (config.minutes > 0 || config.scheduledAt != null) {
      final now = DateTime.now();
      _deadline =
          config.scheduledAt ?? now.add(Duration(minutes: config.minutes));
      final delay = _deadline!.difference(now);
      _countdown = Timer.periodic(
        const Duration(seconds: 1),
        (_) => notifyListeners(),
      );
      _scheduleFade(delay.inMilliseconds / 1000);
      _sleepTimer = Timer(delay, () {
        unawaited(_finishSleepTimer());
      });
    }
    notifyListeners();
  }

  void _scheduleFade(double totalSeconds) {
    if (totalSeconds <= fadeOutSeconds) return;
    final start = totalSeconds - fadeOutSeconds;
    _fadeTimer = Timer(Duration(milliseconds: (start * 1000).toInt()), () {
      const steps = 30;
      var i = 0;
      _fadeTimer = Timer.periodic(
        Duration(milliseconds: (fadeOutSeconds * 1000 ~/ steps)),
        (t) {
          i += 1;
          unawaited(
            _player.setVolume(100 * fadeVolume(i * fadeOutSeconds / steps)),
          );
          if (i >= steps) {
            t.cancel();
            _fadeTimer = null;
          }
        },
      );
    });
  }

  Future<void> _finishSleepTimer() async {
    _fadeTimer?.cancel();
    _fadeTimer = null;
    await pause();
    await _player.setVolume(100.0);
    _countdown?.cancel();
    _deadline = null;
    _sleepConfig = const SleepConfig(mode: SleepMode.off);
    notifyListeners();
  }

  Future<void> setIntroSkip(int seconds) async {
    if (_currentAlbum == null) return;
    await _store.setSkipIntro(_currentAlbum!.key, seconds);
    notifyListeners();
  }

  Future<void> setOutroSkip(int seconds) async {
    if (_currentAlbum == null) return;
    await _store.setSkipOutro(_currentAlbum!.key, seconds);
    notifyListeners();
  }

  Future<void> toggleFavorite() async {
    final album = _currentAlbum;
    if (album == null) return;
    if (_store.isFavorite(album.key)) {
      await _store.removeFavorite(album.key);
    } else {
      await _store.addFavorite(album);
    }
    notifyListeners();
  }

  Future<void> flushProgress() async {
    final album = _currentAlbum;
    if (album == null || _currentChapterIdx < 0) return;
    if (_currentChapterIdx >= _currentChapters.length) return;
    if (_silentWrite || _isChapterLoading || _playbackError != null) return;
    _lastHistoryWriteMs = DateTime.now().millisecondsSinceEpoch;
    await _store.upsertHistory(snapshot(), playbackRevision: _playbackRevision);
  }

  HistoryRecord snapshot() {
    final album = _currentAlbum!;
    final chapter = current!;
    return HistoryRecord(
      chapterId: chapter.chapterId,
      ordinal: _currentChapterIdx + 1,
      total: _currentChapters.length,
      completedCount: _store
          .finished(album.key)
          .length
          .clamp(0, _currentChapters.length)
          .toInt(),
      source: album.source,
      albumId: album.albumId,
      albumTitle: album.title,
      coverUrl: album.coverUrl,
      chapterIdx: chapter.index,
      chapterTitle: chapter.title,
      positionMs: _positionMs,
      durationMs: _durationMs,
      detailPath: album.detailPath,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  void _onPosition(Duration position) {
    if (_isChapterLoading || _silentWrite || _ending) return;
    final ms = position.inMilliseconds;
    _positionMs = ms;

    final intro = skipIntro * 1000;
    if (intro > 0 && ms > 0 && ms < intro && _isPlaying) {
      _player.seek(Duration(milliseconds: intro));
    } else {
      final duration = _durationMs > 0
          ? _durationMs
          : (_player.state.duration.inMilliseconds);
      final outro = skipOutro * 1000;
      if (outro > 0 &&
          duration > outro &&
          ms > duration - outro &&
          _isPlaying) {
        unawaited(_finishChapter());
      }
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    if (_isPlaying && now - _lastListeningTickMs >= 1000) {
      final delta = now - _lastListeningTickMs;
      _lastListeningTickMs = now;
      unawaited(_store.addListeningTime(delta));
    }
    if (_isPlaying && now - _lastHistoryWriteMs >= 5000) {
      unawaited(flushProgress());
    }
    notifyListeners();
  }

  void _onDuration(Duration duration) {
    final ms = duration.inMilliseconds;
    if (ms > 0) _durationMs = ms;
    notifyListeners();
  }

  void _onPlaying(bool playing) {
    if (playing && updateRequired) {
      unawaited(_player.pause());
      return;
    }
    if (_isPlaying != playing) {
      _isPlaying = playing;
      if (!playing) unawaited(flushProgress());
      _lastListeningTickMs = DateTime.now().millisecondsSinceEpoch;
      notifyListeners();
    }
  }

  void _onCompleted(bool completed) {
    if (completed) unawaited(_finishChapter());
  }

  Future<void> _finishChapter() async {
    if (updateRequired || _ending || _isChapterLoading || _silentWrite || current == null) return;
    _ending = true;
    final gen = _generation;
    try {
      final key = _currentAlbum!.key;
      if (_playbackRevision == _store.historyRevision || _store.isFavorite(key)) {
        await _store.mark(key, [current!.chapterId], true);
      }
      if (gen != _generation) return;
      await flushProgress();
      if (gen != _generation) return;
      final timedStop = chaptersLeft > 0 && --chaptersLeft == 0;
      final last = _currentChapterIdx + 1 >= _currentChapters.length;
      if (last && !timedStop && _store.queue.isNotEmpty) {
        await pause();
        try {
          if (gen == _generation && await startBook(_store.queue.first)) return;
        } catch (_) {}
        if (gen != _generation) return;
        _playbackError = '队列中的下一本暂时无法续听，请手动选择章节';
      }
      if (timedStop || last) {
        applySleepTimer(const SleepConfig(mode: SleepMode.off));
        await pause();
        return;
      }
      await playChapterAt(_currentChapterIdx + 1);
    } finally {
      _ending = false;
    }
  }

  String _describe(Object error) {
    if (error is ApiException) return error.message;
    if (error is String) return error;
    return error.toString();
  }
}
