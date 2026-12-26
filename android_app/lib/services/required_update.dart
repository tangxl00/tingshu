import 'dart:async';
import 'dart:io' show HttpDate;

import 'package:flutter/foundation.dart';

import '../core/app_meta.dart';

/// 仅自有 HTTPS 接口保留响应头。其他来源可提示普通更新，不能触发拦截。
class ReleaseResponse {
  const ReleaseResponse(this.data, {this.cache, this.age, this.date});

  final Map data;
  final String? cache;
  final String? age;
  final String? date;

  bool get fresh {
    if (cache == 'MISS') return true;
    final seconds = age;
    return cache == 'HIT' && seconds != null &&
        RegExp(r'^[0-9]{1,3}$').hasMatch(seconds) && int.parse(seconds) <= 600;
  }

  // 仅兼容旧版 /latest。显式关闭、空策略、残缺策略都不能回退到默认门槛。
  bool get legacy =>
      !const ['draft', 'prerelease', 'server_time', 'update_policy'].any(data.containsKey);

  DateTime? get legacyTime {
    final value = date;
    if (value == null) return null;
    try {
      final server = HttpDate.parse(value);
      return HttpDate.format(server) == value ? server : null;
    } catch (_) {
      return null;
    }
  }
}

/// 仅从同一份正式发布响应提取门槛、时间和安装包，不能与其他源拼接。
class RequiredUpdate {
  const RequiredUpdate._(this.version, this.minimum, this.apkUrl, this.apkSize);

  final String version;
  final String minimum;
  final String apkUrl;
  final int apkSize;

  static const _apk = 'tingyou-android-release.apk';
  static final _version = RegExp(r'^(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}$');
  static final _utc = RegExp(
    r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z$',
  );

  static DateTime? _time(Object? raw) {
    if (raw is! String || !_utc.hasMatch(raw)) return null;
    final date = DateTime.tryParse(raw);
    // DateTime.parse 会自动进位（例如 2 月 31 日），必须反向校验。
    if (date == null || !date.isUtc ||
        !date.toIso8601String().startsWith(raw.substring(0, 19))) {
      return null;
    }
    return date;
  }

  static int _compare(String a, String b) {
    final left = a.split('.');
    final right = b.split('.');
    for (var i = 0; i < 3; i++) {
      final diff = int.parse(left[i]).compareTo(int.parse(right[i]));
      if (diff != 0) return diff;
    }
    return 0;
  }

  static ({RequiredUpdate update, Duration remaining})? evaluate(
    ReleaseResponse response, {
    String current = AppMeta.version,
    bool preview = const bool.fromEnvironment('TINGSHU_PREVIEW'),
  }) {
    if (preview || !response.fresh) return null;
    final release = response.data;
    final tag = release['tag_name'];
    final published = _time(release['published_at']);
    if (tag is! String || !tag.startsWith('v') || published == null ||
        release['html_url'] != '${AppMeta.repoUrl}/releases/tag/$tag') {
      return null;
    }
    final version = tag.substring(1);
    if (!_version.hasMatch(current) || !_version.hasMatch(version)) return null;

    final legacy = response.legacy;
    final String minimum;
    final DateTime? server;
    final DateTime? enforceAt;
    if (legacy) {
      // 旧入口只取 GitHub /releases/latest 的正式发布，HTTP Date 用于计算宽限期。
      minimum = version;
      server = response.legacyTime;
      enforceAt = published.add(const Duration(hours: 72));
    } else {
      if (release['draft'] != false || release['prerelease'] != false) return null;
      final policy = release['update_policy'];
      final platform = policy is Map ? policy['android'] : null;
      if (platform is! Map) return null;
      final value = platform['minimum_version'];
      if (value is! String || !_version.hasMatch(value)) return null;
      minimum = value;
      server = _time(release['server_time']);
      enforceAt = _time(platform['enforce_at']);
    }
    if (_compare(current, minimum) >= 0 || _compare(version, minimum) < 0 ||
        enforceAt == null || server == null ||
        server.isBefore(published) ||
        enforceAt.difference(published) < const Duration(hours: 72)) {
      return null;
    }

    final assets = release['assets'];
    final url = '${AppMeta.repoUrl}/releases/download/$tag/$_apk';
    if (assets is! List) return null;
    for (final asset in assets) {
      if (asset is! Map || asset['name'] != _apk ||
          asset['browser_download_url'] != url ||
          ((!legacy || asset.containsKey('state')) && asset['state'] != 'uploaded')) {
        continue;
      }
      final size = asset['size'];
      if (size is! int || size <= 0) continue;
      return (
        update: RequiredUpdate._(version, minimum, url, size),
        remaining: enforceAt.difference(server),
      );
    }
    return null;
  }
}

/// 强制更新只在已联网且本次自有服务校验成功时生效，绝不从磁盘恢复。
class UpdatePolicyController {
  UpdatePolicyController({required this.fetch, required this.supportsRelease});

  final Future<ReleaseResponse> Function(bool sendStatistics) fetch;
  final Future<bool> Function() supportsRelease;
  final requiredUpdate = ValueNotifier<RequiredUpdate?>(null);
  Future<Map?>? _pending;
  Timer? _deadline;
  bool? _online;
  bool _checkFailed = false;
  int _generation = 0;

  Future<Map?> refresh({bool sendStatistics = false}) {
    if (_online == false) return Future<Map?>.value();
    final generation = _generation;
    // 同步抛错的通道也要等 _pending 赋值后再清理。
    return _pending ??= Future.microtask(() => _request(generation, sendStatistics));
  }

  Future<Map?> _request(int generation, bool sendStatistics) async {
    if (generation != _generation) return null;
    Map? release;
    RequiredUpdate? next;
    Duration? recheckAfter;
    var failed = false;
    try {
      final response = await fetch(sendStatistics).timeout(const Duration(seconds: 25));
      release = response.data;
      if (generation != _generation) return null;
      final rule = RequiredUpdate.evaluate(response);
      if (rule != null && await supportsRelease().timeout(const Duration(seconds: 3))) {
        if (rule.remaining > Duration.zero) {
          // 宽限结束时重新联网确认，不能仅靠本机时间或已缓存的规则拦截。
          recheckAfter = rule.remaining;
        } else {
          next = rule.update;
        }
      }
    } catch (_) {
      // 服务超时、响应错误或无法确认设备兼容性均允许正常使用。
      failed = true;
    } finally {
      if (generation == _generation) {
        _pending = null;
        _checkFailed = failed;
        _deadline?.cancel();
        if (recheckAfter != null) {
          _deadline = Timer(recheckAfter, () => refresh());
        }
        requiredUpdate.value = next;
      }
    }
    return generation == _generation ? release : null;
  }

  void networkChanged(bool online) {
    final previous = _online;
    _online = online;
    if (!online) {
      _generation++;
      _deadline?.cancel();
      _pending = null;
      requiredUpdate.value = null;
    } else if (previous == false || (previous == null && _checkFailed)) {
      // 启动时的请求可能在监听注册前就已因断网失败。
      refresh();
    }
  }
}
