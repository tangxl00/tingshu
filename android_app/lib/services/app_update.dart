import 'package:dio/dio.dart';

import '../core/app_meta.dart';
import 'apk_installer.dart';
import 'device_id.dart';
import 'required_update.dart';
import 'source_config.dart';
import 'usage_tracker.dart';
import 'wuyu_gateway.dart';

/// 检查更新：数据源走 GitHub Releases。
///
/// 仓库地址与 AppMeta.repoUrl 同源；发布时由 android.yml 在 tag 上创建 Release
/// 并附上 APK，App 读取 latest release 的 tag / body / assets 即可。
class UpdateResult {
  const UpdateResult({
    required this.configured,
    this.error,
    this.latestVersion,
    this.latestName,
    this.changelog,
    this.htmlUrl,
    this.apkUrl,
    this.publishedAt,
  });

  /// 是否已配置 GitHub 仓库（未配置时不会发起请求）
  final bool configured;
  final String? error;
  final String? latestVersion;
  final String? latestName;
  final String? changelog;
  final String? htmlUrl;
  final String? apkUrl;

  /// Release 发布日期，格式 yyyy-MM-dd
  final String? publishedAt;

  /// v2.0.6：首选镜像下载地址（非 GitHub 直链原样返回）。
  String? get apkDownloadUrl => DownloadMirrors.primary(apkUrl);

  /// v2.0.6：全部下载候选（镜像 + 原直链），供 UI 切换。
  List<String> get apkCandidates => DownloadMirrors.candidates(apkUrl);

  bool get hasNewer {
    if (!configured) return false;
    final v = latestVersion;
    if (v == null) return false;
    return _compareVersion(AppMeta.version, v) < 0;
  }
}

/// 国内下载加速镜像（v2.0.6），与 iOS DownloadMirrors 保持同源。
///
/// GitHub Release 直链在国内无代理环境下跨境链路慢、易超时；把 browser_download_url
/// 前置镜像域名走国内中转。只改下载链接，检查更新 API 仍走官方（请求体小）。
/// 镜像站可能失效，因此提供多个候选 + 原直链兜底，UI 允许用户手动切换。
class DownloadMirrors {
  DownloadMirrors._();

  /// 依次尝试的镜像前缀；拼接方式为 `前缀 + 原 GitHub 直链`。
  static const List<String> prefixes = <String>[
    'https://gh-proxy.com/',
    'https://ghproxy.net/',
  ];

  /// 把 GitHub 直链转成首选镜像链接；非 GitHub 链接原样返回。
  static String? primary(String? url) {
    if (url == null || url.isEmpty) return null;
    if (!isGitHubReleaseAsset(url)) return url;
    return prefixes.first + url;
  }

  /// 生成候选列表：各镜像 + 原直链兜底，去重保序。
  static List<String> candidates(String? url) {
    if (url == null || url.isEmpty) return <String>[];
    if (!isGitHubReleaseAsset(url)) return <String>[url];
    final result = prefixes.map((p) => p + url).toList();
    result.add(url);
    return result;
  }

  /// 只对 release 资产直链加速，api.github.com / Release 页面不动。
  static bool isGitHubReleaseAsset(String url) {
    return url.startsWith('https://github.com/') &&
        url.contains('/releases/download/');
  }
}

/// GitHub 语义化版本比较：等价返回 0，a 大返回 1，a 小返回 -1
int _compareVersion(String a, String b) {
  int toInt(String s) => int.tryParse(s.replaceAll(RegExp(r'\D'), '')) ?? 0;
  final pa = a.split('.');
  final pb = b.split('.');
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? toInt(pa[i]) : 0;
    final y = i < pb.length ? toInt(pb[i]) : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

class AppUpdate {
  AppUpdate._();

  /// GitHub 仓库（检查更新数据源）
  static const String githubOwner = 'tangxl00';
  static const String githubRepo = 'tingshu';

  static bool get configured => githubOwner.isNotEmpty && githubRepo.isNotEmpty;

  /// 检查更新 API 候选（v2.0.8），与 iOS AppUpdate.apiURLs 同源。
  ///
  /// GitHub 匿名 API 限额 60 次/小时/IP；国内蜂窝/宽带共享 NAT 出口极易触发 HTTP 403。
  /// 官方优先，403 / 超时 / 解析失败自动切下一个源；实测 gh-proxy.com 的 API 代理
  /// 返回完整 JSON（约 1s）。ghproxy.net 不支持 API 代理，故不列入。
  static const List<String> apiUrls = <String>[
    'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/latest',
    'https://api.github.com/repos/tangxl00/tingshu/releases/latest',
    'https://gh-proxy.com/https://api.github.com/repos/tangxl00/tingshu/releases/latest',
  ];

  static const _proxyHost = '1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com';

  static const _ownLatest = 'https://$_proxyHost/latest';

  // 强制门槛只从自有 HTTPS 接口读取，普通更新仍按三源最高版本展示。
  static final policy = UpdatePolicyController(
    fetch: (sendStatistics) => _request(_ownLatest, sendStatistics),
    supportsRelease: ApkInstaller.supportsOfficialRelease,
  );

  static Future<ReleaseResponse> _request(String apiUrl, bool sendStatistics) async {
    final tracker = UsageTracker.instance;
    if (sendStatistics) await tracker.initialize();
    final identity = sendStatistics ? tracker.identity : null;
    final stats = statisticsHeaders(apiUrl, identity);
    final token = stats.isEmpty ? null : tracker.trackRequest();
    final own = apiUrl == _ownLatest;
    try {
      final resp = await Dio().get(
        apiUrl,
        cancelToken: token,
        options: Options(
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'TingYou/${AppMeta.version}',
            ...stats,
          },
          followRedirects: !own,
          responseType: ResponseType.json,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
      if (own && (resp.statusCode != 200 || resp.redirects.isNotEmpty ||
          resp.realUri.toString() != _ownLatest)) {
        throw const FormatException('无效的更新来源');
      }
      final data = resp.data as Map;
      if (!own) return ReleaseResponse(data);
      return ReleaseResponse(
        data,
        cache: resp.headers.value('x-cache'),
        age: resp.headers.value('x-cache-age'),
        date: resp.headers.value('date'),
      );
    } catch (e) {
      if (identity != null && identical(identity, tracker.identity) &&
          !(e is DioException && CancelToken.isCancel(e))) {
        UsageTracker.instance.recordNetworkFailure(
          source: _updateSourceCode(apiUrl),
          reason: _updateFailureCode(e),
        );
      }
      rethrow;
    } finally {
      if (token != null) tracker.finishRequest(token);
    }
  }

  static Map<String, String> statisticsHeaders(String url, DeviceId? identity) {
    if (identity == null || !identity.enabled || url != _ownLatest) {
      return const {};
    }
    return {
      'X-Private-Device-Id': identity.id,
      if (identity.alias != null) 'X-Private-Device-Alias': identity.alias!,
    };
  }

  /// v2.5.1：更新源短码（只存分类，不存 URL）。
  static String _updateSourceCode(String url) {
    if (url.contains('gh-proxy.com')) return 'proxy';
    if (url.contains('api.github.com')) return 'github';
    if (url.contains('1519991450-0vywqjh2s7')) return 'cloud';
    return 'other';
  }

  /// v2.5.1：失败原因短码（只存分类，不存错误原文）。
  static String _updateFailureCode(Object e) {
    if (e is DioException) {
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return 'timeout';
        case DioExceptionType.connectionError:
          return 'network';
        case DioExceptionType.badResponse:
          final code = e.response?.statusCode ?? 0;
          if (code == 403) return 'http_403';
          return code >= 500 ? 'http_5xx' : 'http_4xx';
        default:
          return 'other';
      }
    }
    return 'other';
  }

  static String get _downloadBase =>
      'https://github.com/$githubOwner/$githubRepo/releases/latest';

  /// v2.2.1：对齐「读书」双保险——遍历全部 API 源，取版本最高者。
  ///
  /// 中转源（云函数）元数据可能滞后；只看首个成功源会把新版本误判为「已是最新」。
  /// 因此所有源都请求，以版本号最高者为准；全部失败才返回错误。
  static Future<UpdateResult> check() async {
    if (!configured) {
      return const UpdateResult(configured: false);
    }
    UpdateResult? best;
    for (final apiUrl in apiUrls) {
      try {
        final data = apiUrl == _ownLatest
            ? await policy.refresh(sendStatistics: true)
            : (await _request(apiUrl, true)).data;
        if (data == null) continue;
        // v2.2.2：顺带刷新音源配置。云函数 /latest 附带 source_config，
        // 其余源（GitHub/gh-proxy）无此字段，跳过即可。任一次检查拿到新配置
        // 即覆盖本地缓存；换域时只改云函数配置，已安装用户冷启动即自动切域。
        if (data['source_config'] != null) {
          await SourceConfigStore.apply(data['source_config']);
        }
        // v2.2.6：付费网关配置随 /latest 下发给 App（地址/路径/鉴权/响应字段）。
        // 网关改版只改云端配置；缺失即跳过，付费章节行为不变。
        if (data['gateway'] != null) {
          await GatewayConfigStore.apply(data['gateway']);
        }
        String? apkUrl;
        final assets = data['assets'] as List? ?? const [];
        for (final a in assets) {
          final m = a as Map?;
          final name = '${m?['name'] ?? ''}';
          if (name.endsWith('.apk')) {
            apkUrl = '${m?['browser_download_url'] ?? ''}';
            break;
          }
        }
        final tag = '${data['tag_name'] ?? ''}';
        final published = '${data['published_at'] ?? ''}';
        final candidate = UpdateResult(
          configured: true,
          latestVersion: tag.isEmpty ? null : tag.replaceFirst(RegExp(r'^v'), ''),
          latestName: '${data['name'] ?? ''}',
          changelog: '${data['body'] ?? ''}'.trim(),
          htmlUrl: '${data['html_url'] ?? _downloadBase}',
          apkUrl: apkUrl?.isEmpty == true ? null : apkUrl,
          publishedAt: published.length >= 10 ? published.substring(0, 10) : null,
        );
        final cv = candidate.latestVersion ?? '';
        final bv = best?.latestVersion ?? '';
        if (best == null || _compareVersion(cv, bv) > 0) {
          best = candidate;
        }
      } catch (_) {
        continue;
      }
    }
    return best ?? UpdateResult(configured: true, error: '检查更新失败，请稍后重试');
  }
}
