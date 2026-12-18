import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'source_registry.dart';
import 'ytysxs_index_updater.dart';
import 'source_router.dart';
import 'storage.dart';

/// 开屏动态封面（与 iOS SplashView 同构）。
/// v2.4.5：每次启动从六种形式随机选一——
/// 0 呼吸 Logo / 1 音波律动 / 2 涟漪扩散 / 3 旋转唱片 / 4 音符浮动 / 5 流光渐变。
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
  /// 音波柱：数量与相位（与 iOS SplashView 同构）。
  static const _barCount = 5;
  static const _barPhase = <double>[0, 0.7, 1.4, 2.1, 2.8];
  /// 50ms × 16 = 0.8s 最小展示，避免预热瞬间完成导致开屏一闪而过。
  static const _minTicks = 16;
  /// 50ms × 60 = 3s 兜底，预热失败/超时也不阻塞进入主界面。
  static const _totalTicks = 60;

  /// 六种开屏形式随机：state 构造时取一次，整个开屏周期固定。
  final int _variant = math.Random().nextInt(6);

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

  /// 柱高：中间高、两侧低；叠加 progress 正弦起伏（与 iOS 一致）。
  double _barHeight(int idx, double progress) {
    final edge = 1.0 - (idx - (_barCount - 1) / 2).abs() / _barCount;
    final wave = (math.sin(progress * 18 + _barPhase[idx]) + 1) / 2;
    return 12 + edge * 20 + wave * 16;
  }

  /// 六种开屏形式，统一由 progress 驱动，不额外起定时器（与 iOS 同构）。
  Widget _splashArt(double progress) {
    final color = Theme.of(context).colorScheme.primary;
    switch (_variant) {
      case 0:
        // 呼吸 Logo：光晕 + 书本图标同步缩放。
        final breath = 1 + (math.sin(progress * 18) + 1) * 0.06;
        return SizedBox(
          height: 56,
          child: Transform.scale(
            scale: breath,
            child: Icon(Icons.menu_book, size: 40, color: color),
          ),
        );
      case 1:
        // 音波律动：5 根柱按 tick 正弦起伏（与 iOS 同构）。
        return SizedBox(
          height: 56,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (var i = 0; i < _barCount; i++)
                Container(
                  width: 6,
                  height: _barHeight(i, progress),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ],
          ),
        );
      case 2:
        // 涟漪扩散：三圈同心波纹从中心扩散淡出（与 iOS 同构）。
        return SizedBox(
          height: 56,
          width: 56,
          child: Stack(
            alignment: Alignment.center,
            children: [
              for (var i = 0; i < 3; i++)
                Transform.scale(
                  scale: 1 + i * 0.45 + (math.sin(progress * 18 + i) + 1) / 2 * 0.3,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color.withValues(alpha: 0.75 - i * 0.18),
                        width: 2,
                      ),
                    ),
                  ),
                ),
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            ],
          ),
        );
      case 3:
        // 旋转唱片：黑胶盘随 tick 匀速旋转（与 iOS 同构）。
        return SizedBox(
          height: 56,
          child: Transform.rotate(
            angle: progress * math.pi * 8,
            child: Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: 0.15),
                border: Border.all(color: color.withValues(alpha: 0.6), width: 1),
              ),
              child: Center(
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                ),
              ),
            ),
          ),
        );
      case 4:
        // 音符浮动：三个音符上下错落浮动（与 iOS 同构）。
        return SizedBox(
          height: 56,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < 3; i++)
                Transform.translate(
                  offset: Offset(0, math.sin(progress * 18 + i * 1.5) * 8),
                  child: Icon(
                    Icons.music_note,
                    size: i == 1 ? 28 : 20,
                    color: color,
                  ),
                ),
            ],
          ),
        );
      default:
        // 流光渐变：渐变色带随 tick 缓慢流转，中心显示「听书」。
        return SizedBox(
          height: 56,
          child: Container(
            width: 84,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              gradient: LinearGradient(
                colors: [
                  color.withValues(alpha: 0.2),
                  color,
                  color.withValues(alpha: 0.2),
                ],
              ),
            ),
            child: Text(
              '听书',
              style: TextStyle(color: color, fontSize: 14),
            ),
          ),
        );
    }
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
            _splashArt(progress),
            const SizedBox(height: 16),
            Text(
              '听书',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 24),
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
