import 'dart:async';

import 'package:dio/dio.dart';

import '../core/app_meta.dart';
import '../ios_style/source_registry.dart';
import 'device_id.dart';

/// 无需登录。只累加白名单内的音源、播放及网络失败分类，版本由 UA 提供。
class UsageTracker {
  UsageTracker({Dio? client}) : _client = client ?? Dio();

  static final UsageTracker instance = UsageTracker();
  static const _endpoint =
      'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/v2/usage';
  static const _sources = {
    ...SourceRegistry.searchSources,
    ...SourceRegistry.gatedSources,
    SourceRegistry.tingyouWeb,
    SourceRegistry.tingyouXimalaya,
    SourceRegistry.tingyouQingting,
    SourceRegistry.importSource,
  };
  final Dio _client;
  final Set<CancelToken> _requests = {};
  final Map<String, int> _sourcePlays = {};
  final Map<String, int> _playFailures = {};
  int _networkFailures = 0;
  final Map<String, int> _networkFailureSources = {};
  final Map<String, int> _networkFailureReasons = {};
  Timer? _timer;
  bool _started = false;
  bool _changing = false;
  DeviceId? _identity;
  Future<void>? _loading;

  bool get available => _identity != null && !_changing;
  bool get enabled => available && _identity!.enabled;
  DeviceId? get identity => enabled ? _identity : null;

  // 自动检查更新与播放器启动可能并发，两者共用一次读取和迁移。
  Future<void> initialize() {
    if (_identity != null) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      _identity = await DeviceId.load();
    } catch (_) {
      // 已有选择无法读取时保持停用，不能按首次安装处理。
      _identity = null;
    } finally {
      _loading = null;
      _syncTimer();
    }
  }

  Future<void> setEnabled(bool value) =>
      _change((current) => current.setEnabled(value));

  Future<void> reset() => _change((current) => current.reset());

  Future<void> _change(Future<DeviceId> Function(DeviceId) save) async {
    if (!available) throw StateError('无法访问统计设置');
    _changing = true;
    _syncTimer();
    _discardCounters();
    for (final token in _requests.toList()) {
      token.cancel();
    }
    try {
      _identity = await save(_identity!);
    } catch (_) {
      _identity = null;
      rethrow;
    } finally {
      _changing = false;
      _syncTimer();
    }
  }

  // 带标识的更新检查也需在关闭或重置时取消。
  CancelToken trackRequest() {
    final token = CancelToken();
    _requests.add(token);
    return token;
  }

  void finishRequest(CancelToken token) => _requests.remove(token);

  void recordSourcePlay(String source) {
    if (!enabled || source.isEmpty) return;
    final key = _sources.contains(source) ? source : 'other';
    _sourcePlays[key] = (_sourcePlays[key] ?? 0) + 1;
  }

  void recordPlayFailure(String code) {
    if (!enabled) return;
    final key = code == 'PLAYBACK' ? code : 'other';
    _playFailures[key] = (_playFailures[key] ?? 0) + 1;
  }

  void recordNetworkFailure({String source = 'unknown', String reason = 'other'}) {
    if (!enabled) return;
    const sources = {'github', 'proxy', 'cloud', 'unknown'};
    const reasons = {'timeout', 'network', 'http_403', 'http_4xx', 'http_5xx'};
    final src = sources.contains(source) ? source : 'other';
    final why = reasons.contains(reason) ? reason : 'other';
    _networkFailures++;
    _networkFailureSources[src] = (_networkFailureSources[src] ?? 0) + 1;
    _networkFailureReasons[why] = (_networkFailureReasons[why] ?? 0) + 1;
  }

  void start() {
    if (_started) return;
    _started = true;
    unawaited(initialize());
    _syncTimer();
  }

  void _syncTimer() {
    if (_started && enabled) {
      _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => flush());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void flushOnBackground() => flush();

  void _discardCounters() {
    _sourcePlays.clear();
    _playFailures.clear();
    _networkFailures = 0;
    _networkFailureSources.clear();
    _networkFailureReasons.clear();
  }

  Future<void> flush() async {
    final current = identity;
    if (current == null ||
        (_sourcePlays.isEmpty && _playFailures.isEmpty && _networkFailures == 0)) {
      return;
    }
    final data = {
      'sourcePlays': Map<String, int>.from(_sourcePlays),
      'playFailures': Map<String, int>.from(_playFailures),
      'networkFailures': _networkFailures,
      'networkFailureSources': Map<String, int>.from(_networkFailureSources),
      'networkFailureReasons': Map<String, int>.from(_networkFailureReasons),
    };
    _discardCounters();
    final token = trackRequest();
    try {
      await _client.post(
        _endpoint,
        data: data,
        cancelToken: token,
        options: Options(
          headers: {
            'X-Private-Device-Id': current.id,
            if (current.alias != null) 'X-Private-Device-Alias': current.alias!,
            'User-Agent': 'TingYou/${AppMeta.version}',
          },
          followRedirects: false,
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          sendTimeout: const Duration(seconds: 8),
        ),
      );
    } catch (_) {
      // 不重试，避免重复计数或在设置改变后补发。
    } finally {
      finishRequest(token);
    }
  }
}
