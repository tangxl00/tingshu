import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ytysxs_source.dart';

/// 悦听索引远程更新（v2.4.1），iOS YtysxsIndexUpdater 的 Dart 同构实现。
///
/// - 每日一次 GET 云函数 `/ytysxs-index`，拿 `{version, content, count}`；
/// - 成功且内容合法（≥50 行、每行 4 段）写覆盖索引到 YtysxsSource 的缓存目录，
///   YtysxsSource 冷启动优先读覆盖；失败静默回退随包索引。
/// - 冷启动窗口内经 LaunchSplash 调用；测试宿主跳过真网络。
class YtysxsIndexUpdater {
  static const String endpoint =
      'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/ytysxs-index';
  static const String _lastCheckKey = 'ytysxsIndexLastCheckAt';
  static const String _lastVersionKey = 'ytysxsIndexLastVersion';
  static const int _checkIntervalSeconds = 24 * 3600;

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 8),
    headers: const {'Accept': 'application/json'},
  ));

  static Future<void> refreshIfNeeded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final last = prefs.getInt(_lastCheckKey) ?? 0;
      if (now - last < _checkIntervalSeconds) return;
      // 先写时间戳：无论成功失败 24h 内只尝试一次。
      await prefs.setInt(_lastCheckKey, now);

      final res = await _dio.get<Map<String, dynamic>>(
        endpoint,
        options: Options(responseType: ResponseType.json),
      );
      final data = res.data;
      if (data == null) return;
      final content = data['content'];
      final version = data['version'];
      if (content is! String || version is! String) return;
      if (prefs.getString(_lastVersionKey) == version) return;

      final rows = const LineSplitter().convert(content).where((l) => l.contains('|')).toList();
      if (rows.length < 50) return;
      if (!rows.every((l) => l.split('|').length >= 4)) return;

      final dir = Directory(
          '${(await getTemporaryDirectory()).path}${Platform.pathSeparator}${YtysxsSource.cacheDirName}');
      if (!await dir.exists()) await dir.create(recursive: true);
      final f = File('${dir.path}${Platform.pathSeparator}index_override.txt');
      await f.writeAsString(content, flush: true);
      await prefs.setString(_lastVersionKey, version);
    } catch (_) {
      // 失败静默：保留随包索引，不影响任何用户可见行为。
    }
  }
}
