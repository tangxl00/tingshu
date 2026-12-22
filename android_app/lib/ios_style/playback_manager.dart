import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../services/usage_tracker.dart';
import 'audio_cache.dart';
import 'models.dart';
import 'source_router.dart';
import 'tingyou_api.dart';
import 'storage.dart';

enum SleepMode { off, chapterEnd, minutes15, minutes30, minutes45, minutes60 }

class SleepConfig {
  final SleepMode mode;
  final DateTime? startedAt;

  const SleepConfig({required this.mode, this.startedAt});

  int get minutes {
    switch (mode) {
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
    final end = start + ahead < totalCount
        ? start + ahead
        : totalCount;
    return [for (var i = start; i < end; i++) i];
  }

  PlaybackManager._({
    required SourceRouter router,
    required LocalStore store,
  })  : _router = router,
        _store = store {
    _player.stream.position.listen(_onPosition);
    _player.stream.duration.listen(_onDuration);
    _player.stream.playing.listen(_onPlaying);
    _player.stream.completed.listen(_onCompleted);
  }

  static final PlaybackManager instance = PlaybackManager._(
    router: SourceRouter(importedBooks: () => LocalStore.instance.importedBooks),
    store: LocalStore.instance,
  );

  final Player _player = Player();
  final SourceRouter _router;
  final LocalStore _store;

  AppAlbum? _currentAlbum;
  List<AppChapter> _currentChapters = const [];
  int _currentChapterIdx = -1;
  ResolvedAudio? _resolved;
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
  bool _sleepStopAtChapterEnd = false;

  /// v2.0.10：定时淡出——到期前 30 秒线性降音量到 0（与 iOS fadeVolume 对等）。
  static const int fadeOutSeconds = 30;
  static double fadeVolume(double elapsed, {double duration = 30.0}) {
    if (duration <= 0) return 0;
    final p = (elapsed / duration).clamp(0.0, 1.0);
    return 1 - p;
  }

  int _lastHistoryWriteMs = 0;
  int _lastListeningTickMs = 0;
  bool _silentWrite = false;

  AppAlbum? get currentAlbum => _currentAlbum;
  List<AppChapter> get currentChapters => List.unmodifiable(_currentChapters);
  int get currentChapterIdx => _currentChapterIdx;
  String get currentAlbumTitle => _currentAlbum?.title ?? '';
  String get currentChapterTitle {
    if (_currentChapterIdx < 0 || _currentChapterIdx >= _currentChapters.length) {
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
  double get speed {
    final value = _player.state.rate;
    return value > 0 ? value : (_store.playbackSpeed);
  }

  bool get hasMedia => _currentAlbum != null;

  /// 桌面音量滑条入口：仅转发到 media_kit Player，不改播放逻辑。
  Future<void> setVolume(double value) async {
    await _player.setVolume(value.clamp(0.0, 1.0).toDouble());
  }

  int get skipIntro => _currentAlbum == null
      ? 0
      : _store.skipIntro(_currentAlbum!.key);
  int get skipOutro => _currentAlbum == null
      ? 0
      : _store.skipOutro(_currentAlbum!.key);

  /// 启动恢复：读最新历史 → 重建队列 → 静默定位，不自动出声。
  Future<void> restoreLastSession() async {
    final latest = _store.histories.isEmpty ? null : _store.histories.first;
    if (latest == null) return;
    try {
      final chapters = await _router.chapters(latest.toAlbum());
      if (chapters.isEmpty) return;
      var pos = 0;
      for (var i = 0; i < chapters.length; i++) {
        if (chapters[i].index == latest.chapterIdx) {
          pos = i;
          break;
        }
      }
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
    _currentAlbum = album;
    _currentChapters = chapters;
    _currentChapterIdx = start.clamp(0, chapters.length - 1).toInt();
    _positionMs = startPosMs;
    _durationMs = (chapters[_currentChapterIdx].durationSec ?? 0) * 1000;
    _playbackError = null;
    _silentWrite = silentWrite;
    _resolved = null;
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
    prepareQueue(
      album: album,
      chapters: chapters,
      start: start,
      startPosMs: startPosMs,
      silentWrite: silentWrite,
    );
    await _openCurrent(autoPlay: true, startPosMs: startPosMs);
  }

  Future<void> playChapterAt(int index) async {
    if (index < 0 || index >= _currentChapters.length) return;
    final resumeMs = index == _currentChapterIdx ? _positionMs : 0;
    _currentChapterIdx = index;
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

  Future<void> _openCurrent({
    required bool autoPlay,
    int startPosMs = 0,
  }) async {
    final album = _currentAlbum;
    if (album == null || _currentChapterIdx < 0) return;
    final chapter = _currentChapters[_currentChapterIdx];
    _isChapterLoading = true;
    _playbackError = null;
    notifyListeners();

    try {
      final cacheKey = AudioCache.keyFor(album.key, chapter.index);
      final cached = await AudioCache.instance.cachedFile(cacheKey);
      if (cached != null) {
        // 命中预缓存：直接播本地文件，无需重新解析签名直链。
        _resolved = null;
        _alternativeIdx = 0;
        await _openResolved(
          ResolvedAudio(url: cached.path),
          autoPlay: autoPlay,
          startPosMs: startPosMs,
          localFile: cached,
        );
      } else {
        final resolved = await _router.playUrl(album, chapter);
        _resolved = resolved;
        _alternativeIdx = 0;
        await _openResolved(
          resolved,
          autoPlay: autoPlay,
          startPosMs: startPosMs,
        );
      }
      await _player.setRate(_store.playbackSpeed);
      _schedulePrefetch();
    } catch (e) {
      _playbackError = '加载失败：${_describe(e)}';
      // v2.4.6：匿名播放失败计数（短码，不含原文）。
      UsageTracker.instance.recordPlayFailure('PLAYBACK');
      _isChapterLoading = false;
      notifyListeners();
    }
  }

  Future<void> _openResolved(
    ResolvedAudio resolved, {
    required bool autoPlay,
    int startPosMs = 0,
    File? localFile,
  }) async {
    if (localFile != null) {
      await _player.open(Media(localFile.path), play: autoPlay);
      if (startPosMs > 0) {
        await _player.seek(Duration(milliseconds: startPosMs));
      }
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
        _alternativeIdx = i;
        if (startPosMs > 0) {
          await _player.seek(Duration(milliseconds: startPosMs));
        }
        _isPlaying = autoPlay;
        _isChapterLoading = false;
        _playbackError = null;
        _retryAttempt = 0; // v2.4.2：成功起播重置退避计数
        notifyListeners();
        return;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? '没有可用的音频地址';
  }

  /// 当前章起播后，后台预缓存后续 5 章。
  /// 延迟 300ms 启动，避免与首章起播竞争带宽；失败静默，不影响播放。
  void _schedulePrefetch() {
    _prefetchTimer?.cancel();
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
        final chapter = _currentChapters[idx];
        final key = AudioCache.keyFor(album.key, chapter.index);
        if (await AudioCache.instance.cachedFile(key) != null) continue;
        try {
          final resolved = await _router.playUrl(album, chapter);
          await AudioCache.instance.prefetch(key: key, audio: resolved);
        } catch (e) {
          debugPrint('[PlaybackManager] prefetch chapter ${chapter.index} failed: $e');
        }
      }
    });
  }

  Future<void> retryCurrentChapter() async {
    // v2.4.2：重试前指数退避，避免服务端抖动时的密集无效请求。
    await Future<void>.delayed(
        Duration(milliseconds: retryDelayMs(_retryAttempt + 1)));
    _retryAttempt++;
    await _openCurrent(autoPlay: true, startPosMs: 0);
  }

  Future<void> togglePlayPause() async {
    if (!hasMedia || _currentChapterIdx < 0) return;
    // v2.0.5 修复「点暂停触发本章从头播放」：
    // 原实现用 _resolved 是否为 null 判「未加载」，但缓存章节点 _openCurrent 命中
    // 本地文件时 _resolved 恒为 null（见 _openCurrent 缓存分支），导致一次普通
    // 暂停被误判为「需重新装载」→ _openCurrent(autoPlay:true) 重开本章。
    // 真实「需重载」只在播放出错时发生；缓存命中不是错误。
    if (_playbackError != null) {
      await _openCurrent(autoPlay: true, startPosMs: _positionMs);
      return;
    }
    // 以播放器真实状态为准（_isPlaying 可能因异步 seek/切章与底层不同步）。
    final actuallyPlaying = _player.state.playing;
    if (actuallyPlaying) {
      await _player.pause();
      _isPlaying = false;
      // 暂停立即落盘，保住最后收听位置（对齐 iOS pause() 的 force 落历史）。
      await flushProgress();
    } else {
      await _player.play();
      _isPlaying = true;
      // v2.4.6：匿名音源使用分布（起播记 source，不含章节/内容）。
      final src = _currentAlbum?.source;
      if (src != null && src.isNotEmpty) UsageTracker.instance.recordSourcePlay(src);
    }
    notifyListeners();
  }

  Future<void> pause() async {
    if (!_isPlaying) return;
    await _player.pause();
    _isPlaying = false;
    await flushProgress();
    notifyListeners();
  }

  Future<void> resume() async {
    if (_player.state.playing) return;
    // v2.0.5：同 togglePlayPause——缓存章节 _resolved 恒为 null，不得据此重开。
    if (_playbackError != null) {
      await _openCurrent(autoPlay: true, startPosMs: _positionMs);
      return;
    }
    await _player.play();
    _isPlaying = true;
    notifyListeners();
  }

  Future<void> seek(int positionMs) async {
    if (positionMs < 0) return;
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
    await _store.setPlaybackSpeed(clamped);
    notifyListeners();
  }

  void applySleepTimer(SleepConfig config) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _fadeTimer?.cancel();
    _fadeTimer = null;
    unawaited(_player.setVolume(1.0));
    _sleepStopAtChapterEnd = config.mode == SleepMode.chapterEnd;
    _sleepConfig = config;
    if (config.minutes > 0) {
      _scheduleFade(Duration(minutes: config.minutes).inSeconds.toDouble());
      _sleepTimer = Timer(Duration(minutes: config.minutes), () {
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
          Duration(milliseconds: (fadeOutSeconds * 1000 ~/ steps)), (t) {
        i += 1;
        unawaited(_player.setVolume(fadeVolume(
            i * fadeOutSeconds / steps)));
        if (i >= steps) {
          t.cancel();
          _fadeTimer = null;
        }
      });
    });
  }

  Future<void> _finishSleepTimer() async {
    _fadeTimer?.cancel();
    _fadeTimer = null;
    await _player.setVolume(1.0);
    await pause();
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
    if (_silentWrite) return;
    final chapter = _currentChapters[_currentChapterIdx];
    final now = DateTime.now().millisecondsSinceEpoch;
    await _store.upsertHistory(HistoryRecord(
      source: album.source,
      albumId: album.albumId,
      albumTitle: album.title,
      coverUrl: album.coverUrl,
      chapterIdx: chapter.index,
      chapterTitle: chapter.title,
      positionMs: _positionMs,
      durationMs: _durationMs,
      detailPath: album.detailPath,
      updatedAt: now,
    ));
    _lastHistoryWriteMs = now;
  }

  void _onPosition(Duration position) {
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
      if (outro > 0 && duration > outro && ms > duration - outro && _isPlaying) {
        unawaited(nextChapter());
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
    if (_isPlaying != playing) {
      _isPlaying = playing;
      if (!playing) unawaited(flushProgress());
      _lastListeningTickMs = DateTime.now().millisecondsSinceEpoch;
      notifyListeners();
    }
  }

  void _onCompleted(bool completed) {
    if (!completed) return;
    unawaited(flushProgress());
    if (_sleepStopAtChapterEnd) {
      applySleepTimer(const SleepConfig(mode: SleepMode.off));
      unawaited(pause());
      return;
    }
    unawaited(nextChapter());
  }

  String _describe(Object error) {
    if (error is ApiException) return error.message;
    if (error is String) return error;
    return error.toString();
  }
}
