import 'dart:async';

import 'package:dio/dio.dart';

import '../core/app_meta.dart';
import 'device_id.dart';

/// v2.4.6 · 匿名使用统计上报（无登录、无个人信息）。
/// 只累加 4 类计数：音源播放 / 播放失败 / 网络失败；版本分布由云函数从 UA 提取。
/// 本地累加，定时（5 分钟）或退后台批量上报云函数 /usage。
/// 不上报：搜索词、时长、章节内容、任何可识别信息。
class UsageTracker {
  static final UsageTracker instance = UsageTracker._();

  static const _endpoint = 'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/usage';
  final Map<String, int> _sourcePlays = {};
  final Map<String, int> _playFailures = {};
  int _networkFailures = 0;
  final Map<String, int> _networkFailureSources = {};
  final Map<String, int> _networkFailureReasons = {};
  Timer? _timer;
  bool _started = false;

  UsageTracker._();

  void recordSourcePlay(String source) {
    if (source.isEmpty) return;
    _sourcePlays[source] = (_sourcePlays[source] ?? 0) + 1;
  }

  void recordPlayFailure(String code) {
    final key = code.length > 24 ? code.substring(0, 24) : code;
    _playFailures[key] = (_playFailures[key] ?? 0) + 1;
  }

  /// v2.5.1：按更新源 + 原因短码归类；短码白名单，不存错误原文/URL。
  void recordNetworkFailure({String source = 'unknown', String reason = 'other'}) {
    final src = _shortCode(source);
    final why = _shortCode(reason);
    _networkFailures++;
    _networkFailureSources[src] = (_networkFailureSources[src] ?? 0) + 1;
    _networkFailureReasons[why] = (_networkFailureReasons[why] ?? 0) + 1;
  }

  static String _shortCode(String raw) {
    final s = raw.length > 24 ? raw.substring(0, 24) : raw;
    return RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(s) ? s : 'other';
  }

  /// App 启动：起 5 分钟定时上报。
  void start() {
    if (_started) return;
    _started = true;
    _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => flush());
  }

  /// 退后台立即上报。
  void flushOnBackground() => flush();

  Future<void> flush() async {
    if (_sourcePlays.isEmpty && _playFailures.isEmpty && _networkFailures == 0) return;
    final plays = Map<String, int>.from(_sourcePlays);
    final fails = Map<String, int>.from(_playFailures);
    final net = _networkFailures;
    final netSources = Map<String, int>.from(_networkFailureSources);
    final netReasons = Map<String, int>.from(_networkFailureReasons);
    _sourcePlays.clear();
    _playFailures.clear();
    _networkFailures = 0;
    _networkFailureSources.clear();
    _networkFailureReasons.clear();

    try {
      final deviceId = await DeviceId.current();
      await Dio().post(
        _endpoint,
        data: {
          'sourcePlays': plays,
          'playFailures': fails,
          'networkFailures': net,
          'networkFailureSources': netSources,
          'networkFailureReasons': netReasons,
        },
        options: Options(
          headers: {
            'X-Device-Id': deviceId,
            'User-Agent': 'TingYou/${AppMeta.version}',
          },
          receiveTimeout: const Duration(seconds: 8),
          sendTimeout: const Duration(seconds: 8),
        ),
      );
    } catch (_) {
      // 上报失败最多丢一批（增量语义，不重复计数）。
    }
  }
}
