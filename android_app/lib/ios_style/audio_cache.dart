import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 后续章节音频的本地预缓存。
///
/// - 整章下载到临时目录，按 `(source:albumId chapterIdx)` 稳定命名；
/// - 最多保留 10 个文件 / 300MB，优先保留当前章、接下来要听的章节和本书的新章；
/// - 并发去重，同一章不会重复下载；
/// - 半文件写入 `.part`，完成后原子改名，避免播放命中残缺缓存。
class AudioCache {
  AudioCache._();

  static final AudioCache instance = AudioCache._();

  static const int maxFiles = 10;
  static const int maxBytes = 300 * 1024 * 1024;

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 120),
  ));
  final Map<String, Future<File?>> _inFlight = {};
  Future<void> _writes = Future<void>.value();
  AudioPriority _priority = AudioPriority(null);

  void prioritize(String albumKey, Iterable<int> chapters) {
    _priority = AudioPriority(albumKey, chapters);
  }

  String? get priorityAlbum => _priority.albumKey;

  /// 文件名净化：key 含冒号、斜杠、问号，不能直接做文件名。
  static String sanitizeKey(String key) {
    return key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
  }

  static String keyFor(String albumKey, int chapterIndex) {
    return '$albumKey:$chapterIndex';
  }

  Future<Directory> get _directory async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}chapter_audio_prefetch');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File?> cachedFile(String key) async {
    final dir = await _directory;
    final file = File('${dir.path}${Platform.pathSeparator}${sanitizeKey(key)}.m4a');
    return await file.exists() ? file : null;
  }

  Future<File?> prefetch({
    required String key,
    required ResolvedAudio audio,
  }) async {
    final existing = await cachedFile(key);
    if (existing != null) return existing;

    final running = _inFlight[key];
    if (running != null) return running;

    final task = _download(key, audio);
    _inFlight[key] = task;
    try {
      return await task;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<File?> _download(String key, ResolvedAudio audio) async {
    final dir = await _directory;
    final dest = File('${dir.path}${Platform.pathSeparator}${sanitizeKey(key)}.m4a');
    final part = File('${dest.path}.part');
    try {
      await _dio.downloadUri(
        Uri.parse(audio.url),
        part.path,
        options: Options(headers: audio.headers),
      );
      final length = await part.length();
      if (length <= 0 || length > maxBytes) {
        await part.delete();
        return null;
      }
      // 播放预取和启动追更可能同时结束。串行处理落盘和淘汰，避免重复清理。
      final write = _writes.then((_) async {
        await part.rename(dest.path);
        await _prune(dir);
      });
      _writes = write.catchError((Object _) {});
      await write;
      return await dest.exists() ? dest : null;
    } catch (e) {
      debugPrint('[AudioCache] prefetch $key failed: $e');
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      return null;
    }
  }

  Future<void> _prune(Directory dir) async {
    final files = <CachedAudio>[];
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! File || !entry.path.endsWith('.m4a')) continue;
      final stat = await entry.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      files.add((name: entry.uri.pathSegments.last, size: stat.size, modified: stat.modified));
    }
    for (final name in _priority.evictions(files)) {
      try {
        await File.fromUri(dir.uri.resolve(name)).delete();
      } on FileSystemException {
        // 可能在扫描期间手动清理了缓存。
      }
    }
  }
}

typedef CachedAudio = ({String name, int size, DateTime modified});

/// 当前章最先保留，再按实际播放顺序保留后续章节，然后保留本书其他新章。
class AudioPriority {
  AudioPriority(this.albumKey, [Iterable<int> chapters = const []])
      : prefix = albumKey == null ? null : AudioCache.sanitizeKey('$albumKey:'),
        window = [
          if (albumKey != null)
            for (final index in chapters)
              '${AudioCache.sanitizeKey(AudioCache.keyFor(albumKey, index))}.m4a',
        ];

  final String? albumKey;
  final String? prefix;
  final List<String> window;

  int _rank(String name) {
    if (prefix == null || !name.startsWith(prefix!)) return 0;
    final position = window.indexOf(name);
    return position < 0 ? 1 : window.length + 1 - position;
  }

  List<String> evictions(List<CachedAudio> files) {
    final ordered = [...files]..sort((x, y) {
      final rank = _rank(y.name).compareTo(_rank(x.name));
      return rank != 0 ? rank : y.modified.compareTo(x.modified);
    });
    final removed = <String>[];
    var count = 0;
    var bytes = 0;
    for (final entry in ordered) {
      if (count == AudioCache.maxFiles || bytes + entry.size > AudioCache.maxBytes) {
        removed.add(entry.name);
      } else {
        count++;
        bytes += entry.size;
      }
    }
    return removed;
  }
}
