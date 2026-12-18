import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'source_registry.dart';
import 'ytysxs_index_updater.dart';
import 'source_router.dart';
import 'storage.dart';

/// 开屏动态封面（与 iOS SplashView 同构）。
///
/// - 期间并行预热三源发现页第一页；检测更新 / 恢复播放由 bootstrap 承担，
///   与开屏同时进行，成功后由「我的」页红点 + 页内卡片呈现。
/// - 预热完成即提前进主页（最小展示 0.8s = 16 tick）；预热失败/超时走 3s 兜底，
///   不阻塞进入主界面。
class LaunchSplash extends StatefulWidget {
  final Widget child;

  const LaunchSplash({super.key, required this.child});

  @override
  State<LaunchSplash> createState() => _LaunchSplashState();
}

class _LaunchSplashState extends State<LaunchSplash> {
  static const _steps = <String>['正在准备书架', '正在整理音源', '正在检查更新', '即将开始'];
  /// 50ms × 16 = 0.8s 最小展示，避免预热瞬间完成导致开屏一闪而过。
  static const _minTicks = 16;
  /// 50ms × 60 = 3s 兜底，预热失败/超时也不阻塞进入主界面。
  static const _totalTicks = 60;

  Timer? _timer;
  int _tick = 0;
  bool _preloadDone = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (!mounted) return;
      _tick++;
      // 预热完成且已过最小展示 → 提前结束；否则等到 3s 兜底。
      if (_tick >= _totalTicks || (_tick >= _minTicks && _preloadDone)) {
        _timer?.cancel();
        setState(() => _done = true);
        return;
      }
      setState(() {});
    });
    unawaited(_preload());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _preload() async {
    final router = SourceRouter(
      importedBooks: () => LocalStore.instance.importedBooks,
    );
    await Future.wait([
      _warm(router, SourceRegistry.tingyou, 'recommend'),
      _warm(router, SourceRegistry.ytysxs, 'yanqing'),
    ]);
    // v2.4.1：每日一次拉取悦听远程索引（新书无需等发版）。非阻塞、测试宿主跳过，
    // 不拖慢开屏、不污染 CI；失败静默回退随包索引。
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(YtysxsIndexUpdater.refreshIfNeeded());
    }
    if (!mounted) return;
    setState(() => _preloadDone = true);
  }

  Future<void> _warm(SourceRouter router, String source, String category) async {
    try {
      await router.discoverCategory(source, category, page: 1);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;
    final progress = _tick / _totalTicks;
    final stepIndex = (_tick * _steps.length ~/ _totalTicks).clamp(0, _steps.length - 1);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 96,
              height: 96,
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 4,
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: 180,
              child: LinearProgressIndicator(value: progress),
            ),
            const SizedBox(height: 16),
            Text(
              _steps[stepIndex],
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              key: const Key('splash_step'),
            ),
          ],
        ),
      ),
    );
  }
}
