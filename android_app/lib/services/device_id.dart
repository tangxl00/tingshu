import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 统计选择和应用专用标识整体写入 Android 的 noBackupFilesDir。
/// 迁移后只读该文件，避免重置时再次关联旧版安装标识。
class DeviceId {
  const DeviceId._(this.enabled, this.id, this.alias);

  static const _key = 'tingshu.anonymous.device.id';
  static const _storage = MethodChannel('tingyou/statistics');
  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  final bool enabled;
  final String id;

  /// 老版本继续发送原来的随机 UUID，同时让服务端合并同一设备的派生标识。
  final String? alias;

  static Future<DeviceId> load() async {
    final saved = await _storage.invokeMethod<String>('read');
    if (saved != null) {
      final state = jsonDecode(saved) as Map<String, dynamic>;
      final id = state['id'] as String;
      final alias = state['alias'] as String?;
      if (!_uuid.hasMatch(id) || (alias != null && !_uuid.hasMatch(alias))) {
        throw const FormatException('无效的统计设置');
      }
      return DeviceId._(state['enabled'] as bool, id, alias);
    }

    // 只有首次安装或从旧版升级时才派生，用户关闭或重置后不再取系统标识。
    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(_key);
    String? derived;
    try {
      final value = await _storage.invokeMethod<String>('derive');
      if (value != null && _uuid.hasMatch(value)) derived = value;
    } on PlatformException {
      // 系统不支持或受限制，保留旧标识或首次生成一次随机 UUID。
    } on MissingPluginException {
      // 兼容尚未提供派生功能的宿主。
    }
    final id = legacy != null && _uuid.hasMatch(legacy)
        ? legacy
        : derived ?? _uuidV4();
    final current = await DeviceId._(true, id, derived == id ? null : derived)._save();
    if (legacy != null) await prefs.remove(_key);
    return current;
  }

  Future<DeviceId> _save() async {
    final ok = await _storage.invokeMethod<bool>('write', jsonEncode({
      'enabled': enabled,
      'id': id,
      if (alias != null) 'alias': alias,
    }));
    if (ok != true) throw StateError('无法保存统计设置');
    return this;
  }

  Future<DeviceId> setEnabled(bool value) => DeviceId._(value, id, alias)._save();

  Future<DeviceId> reset() => DeviceId._(enabled, _uuidV4(), null)._save();

  static String _uuidV4() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int n) => n.toRadixString(16).padLeft(2, '0');
    final value = bytes.map(hex).join();
    return [value.substring(0, 8), value.substring(8, 12), value.substring(12, 16),
        value.substring(16, 20), value.substring(20)].join('-');
  }
}
