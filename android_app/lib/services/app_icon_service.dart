import 'package:flutter/services.dart';

/// v2.5.9：App 图标切换（0 经典 / 1-9 备选）
/// 原生侧用 activity-alias + SharedPreferences 持久化。
class AppIconOption {
  const AppIconOption({
    required this.mode,
    required this.title,
    required this.asset,
  });

  final int mode;
  final String title;
  final String asset;
}

class AppIconService {
  AppIconService._();
  static final AppIconService instance = AppIconService._();

  static const _channel = MethodChannel('tingyou/app_icon');
  static const modeCount = 10;
  static const options = <AppIconOption>[
    AppIconOption(mode: 0, title: '经典', asset: 'assets/app_icons/classic.png'),
    AppIconOption(mode: 1, title: '现代', asset: 'assets/app_icons/modern.png'),
    AppIconOption(mode: 2, title: '橘色 黑', asset: 'assets/app_icons/orange_dark.png'),
    AppIconOption(mode: 3, title: '粉色', asset: 'assets/app_icons/pink.png'),
    AppIconOption(mode: 4, title: '青色', asset: 'assets/app_icons/cyan.png'),
    AppIconOption(mode: 5, title: '紫色 黑', asset: 'assets/app_icons/purple_dark.png'),
    AppIconOption(mode: 6, title: '青色 黑', asset: 'assets/app_icons/cyan_dark.png'),
    AppIconOption(mode: 7, title: '多彩', asset: 'assets/app_icons/colorful.png'),
    AppIconOption(mode: 8, title: '多彩 黑', asset: 'assets/app_icons/colorful_dark.png'),
    AppIconOption(mode: 9, title: '现代 2', asset: 'assets/app_icons/modern2.png'),
  ];

  Future<int> getMode() async {
    try {
      final v = await _channel.invokeMethod<int>('getMode') ?? 0;
      return (v >= 0 && v < modeCount) ? v : 0;
    } catch (_) {
      return 0;
    }
  }

  Future<bool> setMode(int mode) async {
    final safeMode = (mode >= 0 && mode < modeCount) ? mode : 0;
    try {
      final ok = await _channel.invokeMethod<bool>('setMode', {'mode': safeMode});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
