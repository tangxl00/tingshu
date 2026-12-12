#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
听书 · 音源配置单一真源生成器 (v2.2.2)

从仓库根 source_config.json 生成双端内置基线常量文件：
  iOS  : ios/tingshu/tingshu/Services/SourceConfig.swift
  Android: android_app/lib/services/source_config.dart

设计要点：
- 生成物是「内置兜底基线」——云函数 /latest 下发的运行时配置优先，
  内置基线仅在配置拉取失败/无网络时兜底，保证离线首启仍可用。
- 运行时配置与内置基线共用同一份 schema（apiBase/fallback/headers/allowedHosts），
  换域只改云函数一份 JSON + 重新生成本地基线，双端端点不漂移。
- CI 守卫：生成后 git diff 应为空（生成物与源一致），杜绝手改生成物。

用法： python tools/gen_source_config.py [--repo-root PATH]
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ROOT = os.path.dirname(HERE)


def load_config(root):
    path = os.path.join(root, "source_config.json")
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
    ty = cfg["tingyou"]
    api_base = ty["apiBase"]
    fallback = list(ty.get("fallback", []))
    headers = dict(ty.get("headers", {}))
    allowed = list(ty.get("allowedHosts", []))
    # 归一化：主域永远排第一，fallback 去重剔除主域
    bases = [api_base] + [b for b in fallback if b != api_base]
    seen = set()
    bases = [b for b in bases if not (b in seen or seen.add(b))]
    assert api_base.endswith("/"), "apiBase 必须以 / 结尾（路径拼接依赖）"
    assert allowed, "allowedHosts 不得为空（fail-closed 白名单需要基线）"
    return {
        "apiBase": api_base,
        "bases": bases,
        "headers": headers,
        "allowedHosts": allowed,
        "version": int(cfg.get("version", 1)),
    }


def swift_list(items, indent="        "):
    return "\n".join(indent + '"%s",' % s for s in items)


def render_swift(c):
    tz = c["headers"].get("x-listening-timezone", "Asia/Shanghai")
    return '''import Foundation

/// 听友FM 音源配置（v2.2.2 生成物，请勿手改——改 source_config.json 后运行
/// `python tools/gen_source_config.py` 重新生成）。
///
/// 双保险：运行时由云函数 /latest 下发同构配置覆盖；本文件是内置兜底基线，
/// 仅在配置拉取失败/离线首启时生效。换域只改云函数配置 + 重新生成本基线。
enum SourceConfigBaseline {
    static let version = %d
    /// API 主域（必须以 / 结尾）
    static let apiBase = "%s"
    /// 端点候选：主域优先，其后为回退域；请求失败按顺序切换。
    static let apiBases: [String] = [
%s
    ]
    /// 听友FM 必需请求头（新域 play 接口缺 timezone 头会 404）
    static let headers: [String: String] = [
        "x-listening-timezone": "%s",
    ]
    /// 出站白名单基线后缀（fail-closed：内置基线 ∪ 运行时配置）
    static let allowedHosts: [String] = [
%s
    ]
}

/// 运行时音源配置（与云函数 /latest 的 source_config 字段同构）。
struct RemoteSourceConfig: Codable, Equatable {
    var apiBase: String
    var fallback: [String]
    var headers: [String: String]
    var allowedHosts: [String]

    /// 合并去重后的端点候选：主域永远第一，fallback 剔除主域与空串。
    var bases: [String] {
        var out = [apiBase]
        for b in fallback where !b.isEmpty && b != apiBase && !out.contains(b) {
            out.append(b)
        }
        return out
    }

    /// 内置基线（拉取失败时兜底）
    static let baseline = RemoteSourceConfig(
        apiBase: SourceConfigBaseline.apiBase,
        fallback: Array(SourceConfigBaseline.apiBases.dropFirst()),
        headers: SourceConfigBaseline.headers,
        allowedHosts: SourceConfigBaseline.allowedHosts
    )

    /// 从云函数下发的 JSON 解析；字段缺失/类型不符时用基线值补齐（宽松解析，
    /// 单点字段坏不丢弃整份配置）。
    static func from(_ json: [String: Any]) -> RemoteSourceConfig? {
        guard let base = json["apiBase"] as? String, base.hasPrefix("https://"), base.hasSuffix("/") else {
            return nil
        }
        let fb = (json["fallback"] as? [String]) ?? []
        var headers = SourceConfigBaseline.headers
        if let h = json["headers"] as? [String: String] {
            for (k, v) in h { headers[k] = v }
        }
        let allowed = (json["allowedHosts"] as? [String]) ?? SourceConfigBaseline.allowedHosts
        // 运行时白名单必须包含内置基线（防下发配置遗漏导致 fail-closed 拦截基线域）
        var merged = Set(SourceConfigBaseline.allowedHosts)
        merged.formUnion(allowed)
        return RemoteSourceConfig(apiBase: base, fallback: fb, headers: headers, allowedHosts: Array(merged))
    }
}

/// 运行时配置缓存：UserDefaults 持久化，冷启动拉到新配置即覆盖，失败用上次缓存或基线。
enum SourceConfigStore {
    static let cacheKey = "tingyouSourceConfigV1"

    static var current: RemoteSourceConfig {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cfg = RemoteSourceConfig.from(obj) else {
            return .baseline
        }
        return cfg
    }

    /// 拉取成功后写入缓存（同版本重复写无害）
    static func apply(_ json: [String: Any]) {
        guard let cfg = RemoteSourceConfig.from(json) else { return }
        if let data = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }
}
''' % (
        c["version"],
        c["apiBase"],
        swift_list(c["bases"]),
        tz,
        swift_list(c["allowedHosts"]),
    )


def dart_list(items, indent="      "):
    return "\n".join(indent + "'%s'," % s for s in items)


def render_dart(c):
    tz = c["headers"].get("x-listening-timezone", "Asia/Shanghai")
    return '''import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// 听友FM 音源配置（v2.2.2 生成物，请勿手改——改 source_config.json 后运行
/// `python tools/gen_source_config.py` 重新生成）。内置兜底基线 + 运行时云函数下发覆盖。
class SourceConfigBaseline {
  SourceConfigBaseline._();

  static const int version = %d;
  static const String apiBase = '%s';
  static const List<String> apiBases = <String>[
%s
  ];
  static const Map<String, String> headers = <String, String>{
    'x-listening-timezone': '%s',
  };
  static const List<String> allowedHosts = <String>[
%s
  ];
}

/// 运行时配置（与 iOS RemoteSourceConfig / 云函数 source_config 同构）。
class RemoteSourceConfig {
  RemoteSourceConfig({
    required this.apiBase,
    required this.fallback,
    required this.headers,
    required this.allowedHosts,
  });

  final String apiBase;
  final List<String> fallback;
  final Map<String, String> headers;
  final List<String> allowedHosts;

  List<String> get bases {
    final out = <String>[apiBase];
    for (final b in fallback) {
      if (b.isNotEmpty && b != apiBase && !out.contains(b)) out.add(b);
    }
    return out;
  }

  static RemoteSourceConfig get baseline => RemoteSourceConfig(
        apiBase: SourceConfigBaseline.apiBase,
        fallback: SourceConfigBaseline.apiBases.skip(1).toList(),
        headers: Map<String, String>.from(SourceConfigBaseline.headers),
        allowedHosts: List<String>.from(SourceConfigBaseline.allowedHosts),
      );

  static RemoteSourceConfig? fromMap(Object? value) {
    if (value is! Map) return null;
    final base = value['apiBase'];
    if (base is! String || !base.startsWith('https://') || !base.endsWith('/')) return null;
    final fb = (value['fallback'] as List?)?.whereType<String>().toList() ?? <String>[];
    final headers = <String, String>{...SourceConfigBaseline.headers};
    final h = value['headers'] as Map?;
    if (h != null) h.forEach((k, v) => headers['$k'] = '$v');
    final allowed = (value['allowedHosts'] as List?)?.whereType<String>().toList() ??
        SourceConfigBaseline.allowedHosts;
    final merged = <String>{...SourceConfigBaseline.allowedHosts, ...allowed};
    return RemoteSourceConfig(
      apiBase: base,
      fallback: fb,
      headers: headers,
      allowedHosts: merged.toList(),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'apiBase': apiBase,
        'fallback': fallback,
        'headers': headers,
        'allowedHosts': allowedHosts,
      };
}

/// 运行时配置缓存（SharedPreferences 持久化）。
class SourceConfigStore {
  SourceConfigStore._();

  static const String cacheKey = 'tingyouSourceConfigV1';
  static RemoteSourceConfig _current = RemoteSourceConfig.baseline;

  static RemoteSourceConfig get current => _current;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(cacheKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final obj = jsonDecode(raw);
      final cfg = RemoteSourceConfig.fromMap(obj);
      if (cfg != null) _current = cfg;
    } catch (_) {
      // 坏缓存忽略，用基线
    }
  }

  static Future<void> apply(Object? jsonValue) async {
    final cfg = RemoteSourceConfig.fromMap(jsonValue);
    if (cfg == null) return;
    _current = cfg;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(cacheKey, jsonEncode(cfg.toMap()));
  }

  /// 测试用重置
  static void resetForTest() => _current = RemoteSourceConfig.baseline;
}
''' % (
        c["version"],
        c["apiBase"],
        dart_list(c["bases"]),
        tz,
        dart_list(c["allowedHosts"]),
    )


def main():
    root = DEFAULT_ROOT
    if "--repo-root" in sys.argv:
        root = sys.argv[sys.argv.index("--repo-root") + 1]
    c = load_config(root)

    targets = [
        (os.path.join(root, "ios/tingshu/tingshu/Services/SourceConfig.swift"), render_swift(c)),
        (os.path.join(root, "android_app/lib/services/source_config.dart"), render_dart(c)),
    ]
    for path, content in targets:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(content)
        print("WROTE", os.path.relpath(path, root))


if __name__ == "__main__":
    main()
