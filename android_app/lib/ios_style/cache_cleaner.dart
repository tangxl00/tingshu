import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 缓存清理服务（v2.0.5）。
///
/// 语义：只清理**临时缓存**，不触碰用户主动添加的离线下载（audio_cache）。
/// 范围：
/// - 系统临时目录下的 chapter_audio_prefetch（后续章节音频预取，最大头）；
/// - 系统临时目录下的 libCachedImageData（封面图片缓存，若存在）。
///
/// 设计要点：
/// - 且不引用 CacheStore 的内部索引，避免清理导致离线缓存索引不一致；
/// - 删除失败静默跳过（某个文件被占用不应中断整体清理）；
/// - 体积统计与清理走同一组目录，口径一致。
class CacheCleaner {
  CacheCleaner._();

  static final CacheCleaner instance = CacheCleaner._();

  /// 参与清理的临时缓存目录名（相对临时目录根）。
  static const _dirNames = <String>[
    'chapter_audio_prefetch',
    'libCachedImageData',
    'ytysxs_cache', // 悦听章节列表 24h 磁盘缓存；清后下次进书重拉
  ];

  Future<List<Directory>> _candidateDirs() async {
    final base = await getTemporaryDirectory();
    final dirs = <Directory>[];
    for (final name in _dirNames) {
      final dir = Directory('${base.path}${Platform.pathSeparator}$name');
      if (await dir.exists()) dirs.add(dir);
    }
    return dirs;
  }

  /// 统计临时缓存占用字节数。
  Future<int> cacheSizeBytes() async {
    var total = 0;
    for (final dir in await _candidateDirs()) {
      try {
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is File) {
            try {
              total += await entity.length();
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    return total;
  }

  /// 清理临时缓存，返回实际释放的字节数。
  Future<int> clear() async {
    var freed = 0;
    for (final dir in await _candidateDirs()) {
      try {
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is File) {
            try {
              final size = await entity.length();
              await entity.delete();
              freed += size;
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    return freed;
  }

  /// 优化·缓存清理量化：读取上次清理记录（释放字节, 时间文案）
  Future<(int, String)> lastClearRecord() async {
    final prefs = await SharedPreferences.getInstance();
    final bytes = prefs.getInt('cache_last_freed_bytes') ?? 0;
    final ts = prefs.getInt('cache_last_cleared_at') ?? 0;
    if (ts <= 0) return (0, '');
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    final label = '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    return (bytes, label);
  }

  /// 优化·缓存清理量化：保存本次清理记录
  Future<void> saveLastClear(int freed) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('cache_last_freed_bytes', freed);
    await prefs.setInt('cache_last_cleared_at', DateTime.now().millisecondsSinceEpoch);
  }

  /// 人类可读体积。
  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
