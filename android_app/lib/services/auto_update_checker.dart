import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_update.dart';

/// v2.1.1：打开软件自动检测更新（静默）。
///
/// 与 iOS AppUpdate 的 autoCheckOnLaunch 双端对称：
/// - 6 小时节流窗口，避免频繁冷启动反复打 GitHub API；
/// - 静默降级：网络失败不动标记、不弹窗、不提示；
/// - 有新版本写「有更新」标记（updateAvailableVersion），「我的」页检查更新行显示徽标；
/// - 无新版本清除标记，升级完成后徽标自动消失。
///
/// 通过 [availableVersion] 广播结果，确保 MineScreen 在自动检测完成后即时刷新徽标
/// （bootstrap 中的自动检测是异步的，可能晚于 MineScreen.initState）。
class AutoUpdateChecker {
  AutoUpdateChecker._();

  static final AutoUpdateChecker instance = AutoUpdateChecker._();

  /// 「有更新」标记 key——与 MineScreen / iOS 同源。
  static const String availableVersionKey = 'updateAvailableVersion';
  /// 上次自动检测时间戳 key。
  static const String lastCheckKey = 'lastAutoUpdateCheckAt';
  /// 节流窗口：6 小时。
  static const int intervalMs = 6 * 60 * 60 * 1000;

  /// 有新版本时的版本号；MineScreen 监听此值刷新徽标。
  final ValueNotifier<String> availableVersion = ValueNotifier<String>('');

  /// 纯函数：是否应执行本次自动检测（lastCheckMs <= 0 表示从未检测过）。
  static bool shouldRunAutoCheck({
    required int nowMs,
    required int lastCheckMs,
    int interval = intervalMs,
  }) {
    if (lastCheckMs <= 0) return true;
    return nowMs - lastCheckMs >= interval;
  }

  /// 加载已有标记（MineScreen.initState 调用，兼容手动检查写下的旧值）。
  Future<void> loadFlag() async {
    final prefs = await SharedPreferences.getInstance();
    availableVersion.value = prefs.getString(availableVersionKey) ?? '';
  }

  /// 启动自动检测：静默，不弹窗、不提示失败。
  Future<void> autoCheckOnLaunch() async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = prefs.getInt(lastCheckKey) ?? 0;
    if (!shouldRunAutoCheck(nowMs: now, lastCheckMs: last)) return;
    // 先写时间戳再请求：即便失败也节流 6h，避免每次冷启动都发失败请求。
    await prefs.setInt(lastCheckKey, now);
    final result = await AppUpdate.check();
    if (result.error != null) return; // 静默降级
    if (result.hasNewer) {
      final v = result.latestVersion ?? '';
      await prefs.setString(availableVersionKey, v);
      availableVersion.value = v;
    } else {
      await prefs.remove(availableVersionKey);
      availableVersion.value = '';
    }
  }

  /// 手动「检查更新」发现新版本时同步标记（prefs + 广播）。
  Future<void> markFromManualCheck(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(availableVersionKey, version);
    availableVersion.value = version;
  }

  /// 已是最新版本时清除标记（prefs + 广播）。
  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(availableVersionKey);
    availableVersion.value = '';
  }
}
