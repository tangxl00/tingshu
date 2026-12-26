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
  /// 节流窗口：6 小时（保留供历史守卫与纯函数使用；冷启动不再受此约束）。
  /// v2.1.9：冷启动无条件检测——此前 6h 节流把「新版本发布后首次冷启动」
  /// 直接跳过，正是用户反馈 2.1.7 打开没提示、手动检查才弹 2.1.8 的根因。
  static const int intervalMs = 6 * 60 * 60 * 1000;
  /// v2.1.9：前台恢复检测的短节流窗口（30 分钟）。
  static const int foregroundIntervalMs = 30 * 60 * 1000;

  /// 有新版本时的版本号；MineScreen 监听此值刷新徽标。
  final ValueNotifier<String> availableVersion = ValueNotifier<String>('');

  /// v2.1.5：启动自动检测发现的更新结果；HomeShell 监听后主动弹窗提示。
  /// 此前只写 availableVersion 标记（静默），用户感知不到「自动检测已实装」。
  final ValueNotifier<UpdateResult?> launchUpdateResult =
      ValueNotifier<UpdateResult?>(null);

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

  /// 启动自动检测（v2.1.9：冷启动无条件检测；v2.1.5 起返回结果供主动弹窗）。
  /// 失败时不写节流时间戳——v2.1.4 先写时间戳导致一次网络失败静默 6h，
  /// 正是用户反馈「自动检测未实装」的主因。
  /// v2.1.9：冷启动不再受 6h 节流约束（云函数自有服务、无 GitHub 限流），
  /// 节流仅用于前台恢复场景，避免「新版本发布后首次冷启动被跳过」。
  Future<UpdateResult?> autoCheckOnLaunch() async {
    return _performAutoCheck(enforceThrottle: false);
  }

  /// v2.1.9：从后台恢复前台时触发的检测（30 分钟短节流）。
  Future<UpdateResult?> autoCheckOnForeground() async {
    return _performAutoCheck(enforceThrottle: true);
  }

  /// 自动检测统一实现。
  Future<UpdateResult?> _performAutoCheck({required bool enforceThrottle}) async {
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = prefs.getInt(lastCheckKey) ?? 0;
    if (enforceThrottle &&
        !shouldRunAutoCheck(
            nowMs: now, lastCheckMs: last, interval: foregroundIntervalMs)) {
      // 普通多源检查仍节流，回前台时单独刷新强制策略，不附统计标识。
      await AppUpdate.policy.refresh();
      return null;
    }
    final result = await AppUpdate.check();
    if (result.error != null) return null; // 静默降级，不写时间戳
    // 仅在请求成功后写时间戳：失败不惩罚下一次冷启动。
    await prefs.setInt(lastCheckKey, now);
    if (result.hasNewer) {
      final v = result.latestVersion ?? '';
      await prefs.setString(availableVersionKey, v);
      availableVersion.value = v;
      return result;
    }
    await prefs.remove(availableVersionKey);
    availableVersion.value = '';
    return null;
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
