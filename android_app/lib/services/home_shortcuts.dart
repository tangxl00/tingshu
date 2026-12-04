import 'dart:io';

import 'package:flutter/services.dart';

/// v2.0.10：桌面/锁屏快捷入口——用原生 ShortcutManager 动态快捷方式
/// （长按桌面图标 / 锁屏 MediaSession 由 audio_service 提供）。
/// 不引入 AppWidget（避免原生布局 + 数据同步的额外复杂度）。
class HomeShortcuts {
  static const MethodChannel _channel = MethodChannel('tingyou/shortcuts');

  /// 刷新动态快捷方式。若原生侧未实现则静默降级（不影响 App）。
  static Future<bool> refresh({
    required int streakDays,
    required String? lastAlbumTitle,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final result = await _channel.invokeMethod<bool>('setDynamicShortcuts', {
        'streakDays': streakDays,
        'lastAlbumTitle': lastAlbumTitle ?? '',
      });
      return result ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
