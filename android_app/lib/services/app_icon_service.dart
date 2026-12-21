import 'package:flutter/services.dart';

/// v2.5.8：App 图标切换（0 现有 / 1 深底 / 2 浅底）
/// 原生侧用 activity-alias + SharedPreferences 持久化。
class AppIconService {
  AppIconService._();
  static final AppIconService instance = AppIconService._();

  static const _channel = MethodChannel('tingyou/app_icon');
  static const modeCurrent = 0;
  static const modeDark = 1;
  static const modeLight = 2;

  Future<int> getMode() async {
    try {
      final v = await _channel.invokeMethod<int>('getMode');
      return v ?? modeCurrent;
    } catch (_) {
      return modeCurrent;
    }
  }

  Future<bool> setMode(int mode) async {
    try {
      final ok = await _channel.invokeMethod<bool>('setMode', {'mode': mode});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
