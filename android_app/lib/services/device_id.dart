import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// v2.4.4：匿名设备标识。仅用于检查更新代理按设备去重统计 DAU/新增/累计，
/// 不含任何个人信息、不绑定账号、不用于登录。卸载重装会重新生成（视为新设备）。
class DeviceId {
  DeviceId._();

  static const String _key = 'tingshu.anonymous.device.id';

  /// 首次调用生成 UUID v4 并持久化到 SharedPreferences，后续直接读回。
  /// - Note: 云函数侧只接收其 SHA-256 摘要，原始 UUID 不出本机。
  static Future<String> current() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_key);
    if (existing != null && existing.isNotEmpty) return existing;
    final fresh = _uuidV4();
    await prefs.setString(_key, fresh);
    return fresh;
  }

  static String _uuidV4() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int n) => n.toRadixString(16).padLeft(2, '0');
    return '${hex(bytes[0])}${hex(bytes[1])}${hex(bytes[2])}${hex(bytes[3])}-'
        '${hex(bytes[4])}${hex(bytes[5])}-${hex(bytes[6])}${hex(bytes[7])}-'
        '${hex(bytes[8])}${hex(bytes[9])}-'
        '${hex(bytes[10])}${hex(bytes[11])}${hex(bytes[12])}${hex(bytes[13])}${hex(bytes[14])}${hex(bytes[15])}';
  }
}
