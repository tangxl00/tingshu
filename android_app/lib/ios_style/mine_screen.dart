import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_meta.dart';
import '../services/apk_installer.dart';
import '../services/app_update.dart';
import '../services/auto_update_checker.dart';
import '../services/feedback_service.dart';
import '../services/browser.dart';
import '../services/wuyu_gateway.dart';
import 'cache_cleaner.dart';
import 'disclaimer_screen.dart';
import 'source_manage_screen.dart';
import 'storage.dart';
import 'widgets.dart';

class MineScreen extends StatefulWidget {
  const MineScreen({super.key, required this.onOpenShelf});

  final VoidCallback onOpenShelf;

  @override
  State<MineScreen> createState() => _MineScreenState();
}

class _MineScreenState extends State<MineScreen> {
  bool _checking = false;
  bool _sendingFeedback = false;
  int _cacheBytes = 0;
  /// v2.0.13：检查更新发现新版本后记住目标版本，在「检查更新」行常驻「有更新」提示。
  String _updateAvailableVersion = '';

  // v2.2.1：对齐「读书」的检查更新设置——页内常驻面板 + 三按钮 + 暂不更新记忆。
  /// 手动检查结果（供页内面板展示，不随弹窗销毁）。
  UpdateResult? _updateResult;
  /// 是否展开检查更新面板（读书：页内展开而非遮罩弹窗）。
  bool _updatePanelOpen = false;
  /// 失败/无更新消息（面板内消息行，不再用 toast 一闪而过）。
  String _updateMessage = '';
  /// 当前选中的下载镜像索引。
  int _mirrorIndex = 0;
  /// 下载安装中（显示进度）。
  bool _installing = false;
  static const _dismissedKey = 'updateDismissedVersion';

  @override
  void initState() {
    super.initState();
    _refreshCacheSize();
    _loadUpdateFlag();
    // v2.1.1：监听启动自动检测结果，检测完成时即时刷新「有更新」徽标。
    AutoUpdateChecker.instance.availableVersion.addListener(_onAutoUpdateChanged);
  }

  @override
  void dispose() {
    AutoUpdateChecker.instance.availableVersion.removeListener(_onAutoUpdateChanged);
    super.dispose();
  }

  void _onAutoUpdateChanged() {
    if (!mounted) return;
    setState(() => _updateAvailableVersion = AutoUpdateChecker.instance.availableVersion.value);
  }

  Future<void> _loadUpdateFlag() async {
    // v2.1.1：统一经 AutoUpdateChecker 读取（含 bootstrap 自动检测写入的标记）。
    await AutoUpdateChecker.instance.loadFlag();
    if (!mounted) return;
    setState(() => _updateAvailableVersion = AutoUpdateChecker.instance.availableVersion.value);
  }

  bool get _hasNewerVersion =>
      _updateAvailableVersion.isNotEmpty &&
      _updateAvailableVersion != AppMeta.version;

  Future<void> _refreshCacheSize() async {
    final size = await CacheCleaner.instance.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = size);
  }

  Future<void> _clearCache(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理缓存'),
        content: const Text(
          '将清理临时缓存（音频预取、封面图片），不影响已添加的离线下载与收听记录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清理'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final freed = await CacheCleaner.instance.clear();
    await _refreshCacheSize();
    if (context.mounted) {
      _toast(context, '已清理 ${CacheCleaner.formatBytes(freed)} 缓存');
    }
  }

  /// v2.2.1：对齐「读书」——检查结果落到页内常驻面板，不再用遮罩弹窗。
  Future<void> _checkUpdate(BuildContext context) async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _updateMessage = '';
    });
    final result = await AppUpdate.check();
    if (!mounted) return;
    setState(() => _checking = false);

    if (result.error != null) {
      // 失败：面板内消息行显示原因（读书：不静默吞）
      setState(() {
        _updateResult = null;
        _updatePanelOpen = false;
        _updateMessage = '检查更新失败：${result.error}';
      });
      return;
    }
    if (!result.hasNewer) {
      await AutoUpdateChecker.instance.clear();
      setState(() {
        _updateAvailableVersion = '';
        _updatePanelOpen = false;
        _updateResult = result;
        _updateMessage = '已是最新版本 v${AppMeta.version} · 中转加速，GitHub 归档';
      });
      return;
    }

    // v2.0.13/v2.1.1：记住目标版本，行内常驻「有更新」提示（升级后自动消失）。
    final latest = result.latestVersion ?? '';
    final prefs = await SharedPreferences.getInstance();
    final dismissed = prefs.getString(_dismissedKey) ?? '';
    await AutoUpdateChecker.instance.markFromManualCheck(latest);
    if (!mounted) return;
    setState(() {
      _updateAvailableVersion = latest;
      _updateResult = result;
      _mirrorIndex = 0;
      // 「暂不更新」记忆：同版本且用户已暂缓时不自动展开，但仍可点行手动展开。
      _updatePanelOpen = dismissed != latest;
      _updateMessage = '';
    });
  }

  /// v2.2.1：应用内直接下载并安装 APK（对齐读书 UpdaterPlugin）。
  /// 下载到应用私有目录后用 FileProvider 拉起系统安装器；原生失败回退浏览器直链。
  Future<void> _downloadAndInstall(UpdateResult info) async {
    final candidates = info.apkCandidates;
    if (candidates.isEmpty) return;
    final idx = _mirrorIndex.clamp(0, candidates.length - 1).toInt();
    final url = candidates[idx];
    if (!mounted) return;
    setState(() => _installing = true);
    var handledByNative = false;
    try {
      if (ApkInstaller.isSupported) {
        final dl = await ApkInstaller.download(
          url: url,
          fileName: 'tingyou-${info.latestVersion ?? 'update'}.apk',
        );
        final res = await ApkInstaller.install(dl.path);
        handledByNative = true;
        if (res.needPermission && mounted) {
          _toast(context, '请允许「安装未知应用」后再次点击立即更新');
        }
      }
    } on PlatformException catch (_) {
      handledByNative = false; // 原生下载/安装失败 → 回退浏览器
    } catch (_) {
      handledByNative = false;
    } finally {
      if (mounted) setState(() => _installing = false);
    }
    if (!handledByNative && mounted) {
      final ok = await Browser.open(url);
      if (!ok) await Share.share(url);
    }
  }

  /// v2.2.1：GitHub 备用直链（读书：中转不可用时用户主动选择）。
  Future<void> _openGithubAsset(UpdateResult info) async {
    final url = info.apkUrl;
    if (url == null || url.isEmpty) return;
    final ok = await Browser.open(url);
    if (!ok) await Share.share(url);
  }

  /// v2.2.1：「暂不更新」——记住版本，同版本不再自动弹出面板。
  Future<void> _dismissUpdate(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_dismissedKey, version);
    if (!mounted) return;
    setState(() => _updatePanelOpen = false);
  }

  /// v2.2.1：读书式检查更新页内面板。
  Widget _updatePanel(BuildContext context) {
    final info = _updateResult;
    if (info == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final candidates = info.apkCandidates;
    final hasNewer = info.hasNewer;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            hasNewer
                ? '发现新版本 v${info.latestVersion ?? ''}'
                : '已是最新版本',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: hasNewer ? theme.colorScheme.primary : null,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '当前版本 v${AppMeta.version} → 最新版本 v${info.latestVersion ?? AppMeta.version}',
            style: theme.textTheme.bodySmall,
          ),
          if (info.publishedAt != null) ...[
            const SizedBox(height: 2),
            Text('发布于 ${info.publishedAt}', style: theme.textTheme.bodySmall),
          ],
          if (hasNewer && (info.changelog ?? '').isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              info.changelog!,
              maxLines: 10,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
          ],
          if (_updateMessage.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_updateMessage,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error)),
          ],
          if (hasNewer) ...[
            const SizedBox(height: 12),
            // 下载源切换（镜像优先，原直链兜底）
            Text('下载源（点选切换，镜像失败可换下一个）',
                style: theme.textTheme.labelSmall),
            ...candidates.asMap().entries.map((e) {
              final idx = e.key;
              final isLast = idx == candidates.length - 1;
              final selected = _mirrorIndex == idx;
              return InkWell(
                onTap: () => setState(() => _mirrorIndex = idx),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        selected ? Icons.check_circle : Icons.circle_outlined,
                        size: 14,
                        color: selected ? theme.colorScheme.primary : Colors.grey,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${isLast ? '原直链' : '加速 ${idx + 1}'} · ${e.value}',
                          style: TextStyle(
                            fontSize: 10,
                            color: selected
                                ? theme.colorScheme.onSurface
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
            const SizedBox(height: 12),
            // 三按钮：立即更新（主） / GitHub 备用直链 / 暂不更新
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _installing ? null : () => _downloadAndInstall(info),
                icon: _installing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_rounded),
                label: Text(_installing
                    ? '正在下载并安装…'
                    : '立即更新 · ${info.latestVersion ?? ''}'),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _openGithubAsset(info),
                    child: const Text('GitHub 备用直链'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextButton(
                    onPressed: () => _dismissUpdate(info.latestVersion ?? ''),
                    child: const Text('暂不更新'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _openFeedback(BuildContext context) async {
    final controller = TextEditingController();
    var savedAuthCode = false;
    String? authVerifyMessage; // v2.2.8：验签失败时弹窗内提示，不关闭对话框
    final sent = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('建议反馈'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('写下你的建议或问题，我们会通过 Telegram 收到。\n也可在此粘贴授权码（eyJ…），提交后本地保存，重启 App 生效。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                maxLines: 5,
                minLines: 3,
                decoration: const InputDecoration(
                  hintText: '请输入建议或问题…',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: _sendingFeedback
                  ? null
                  : () async {
                      final text = controller.text.trim();
                      if (text.isEmpty) {
                        _toast(ctx, '请先输入反馈内容');
                        return;
                      }
                      // v2.2.6：反馈框即授权码入口——粘贴 eyJ 三段式 JWT 提交时本地保存，
                      // 不上传 Telegram（token 只留在用户设备）；下次启动生效。
                      // v2.2.8：保存前即时验签——结构校验 + 网关第一跳；无效不保存。
                      final jwt = GatewayTokenStore.extractJWT(text);
                      if (jwt != null) {
                        setDialogState(() => _sendingFeedback = true);
                        final result = await WuyuGateway().verify(jwt);
                        if (ctx.mounted) {
                          setDialogState(() => _sendingFeedback = false);
                        }
                        if (result == TokenVerifyResult.valid) {
                          await GatewayTokenStore.save(jwt);
                          savedAuthCode = true;
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } else if (result == TokenVerifyResult.unknown &&
                            GatewayTokenStore.isWellFormed(jwt)) {
                          // 网络不可达：结构校验已过则仍保存，不阻断配置
                          await GatewayTokenStore.save(jwt);
                          savedAuthCode = true;
                          if (ctx.mounted) Navigator.pop(ctx, true);
                        } else {
                          authVerifyMessage = result == TokenVerifyResult.authNotSent
                              ? '授权码未能送达验证服务器，请检查网络后重试'
                              : (result == TokenVerifyResult.unknown
                                  ? '授权码格式不完整，请重新复制完整的 332 字符授权码'
                                  : '授权码无效：请重新复制完整的 332 字符授权码，不要遗漏字符');
                          if (ctx.mounted) {
                            _toast(ctx, authVerifyMessage!);
                          }
                        }
                        return;
                      }
                      setDialogState(() => _sendingFeedback = true);
                      try {
                        await FeedbackService.send(text);
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (ctx.mounted) _toast(ctx, '发送失败：$e');
                      } finally {
                        if (ctx.mounted) {
                          setDialogState(() => _sendingFeedback = false);
                        }
                      }
                    },
              child: _sendingFeedback
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('发送'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (sent == true && context.mounted) {
      _toast(context, savedAuthCode
          ? '授权码已保存，重启 App 后生效'
          : '反馈已发送，感谢你的建议');
    }
  }

  void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    return Scaffold(
      // v2.0.1：顶部留白减半（toolbarHeight 56→28）
      appBar: AppBar(toolbarHeight: 28, title: const Text('')),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('听书数据',
                style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.headphones),
            title: const Text('总时长'),
            trailing: Text(formatListeningTime(store.totalListeningMs)),
          ),
          ListTile(
            leading: const Icon(Icons.schedule),
            title: const Text('今日时长'),
            trailing: Text(formatListeningTime(store.todayListeningMs)),
          ),
          ListTile(
            leading: const Icon(Icons.local_fire_department),
            title: const Text('连续听书'),
            trailing: Text('${store.streakDays} 天'),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('外观', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.brightness_6),
            title: const Text('外观模式'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const ThemePickerScreen(),
              ),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('音源', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.source),
            title: const Text('音源管理'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SourceManageScreen(),
              ),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('缓存', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.cleaning_services),
            title: const Text('清理缓存'),
            subtitle: Text('当前缓存 ${CacheCleaner.formatBytes(_cacheBytes)}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _clearCache(context),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('授权', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.key),
            title: const Text('授权码'),
            subtitle: const Text('粘贴授权码并即时验签，一次保存长期生效'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const GatewayTokenScreen(),
              ),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('反馈', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.feedback),
            title: const Text('建议反馈'),
            subtitle: const Text('通过 Telegram 发送给开发者'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openFeedback(context),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('版本', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: Icon(Icons.system_update_alt_rounded,
                color: Theme.of(context).colorScheme.primary),
            title: Row(
              children: [
                Text(_checking ? '正在检查…' : '检查更新'),
                if (_hasNewerVersion)
                  Container(
                    margin: const EdgeInsets.only(left: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF4D4F),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text('有更新',
                        style: TextStyle(color: Colors.white, fontSize: 11)),
                  ),
              ],
            ),
            subtitle: Text(
              '当前 v${AppMeta.version} · 中转加速，GitHub 归档',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            trailing: _checking
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Theme.of(context).colorScheme.primary),
                  )
                : Icon(_updatePanelOpen
                    ? Icons.expand_less
                    : Icons.chevron_right),
            onTap: () {
              // 已展开时点行收起；否则触发检查（读书：点击检查后展开面板）。
              if (_updatePanelOpen && _updateResult != null) {
                setState(() => _updatePanelOpen = false);
              } else {
                _checkUpdate(context);
              }
            },
          ),
          if (_updatePanelOpen) _updatePanel(context),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('免责声明', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            leading: const Icon(Icons.gavel),
            title: const Text('免责声明'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const DisclaimerScreen(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// v2.2.9：独立授权码入口——粘贴时即时显示长度/uid 校验，保存前网关验签。
/// 建议反馈与深链入口保持兼容，用户仍可在旧位置配置。
class GatewayTokenScreen extends StatefulWidget {
  const GatewayTokenScreen({super.key});

  @override
  State<GatewayTokenScreen> createState() => _GatewayTokenScreenState();
}

class _GatewayTokenScreenState extends State<GatewayTokenScreen> {
  final TextEditingController _controller = TextEditingController();
  String? _saved;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() {}));
    GatewayTokenStore.read().then((v) {
      if (mounted) setState(() => _saved = v);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _jwt => GatewayTokenStore.extractJWT(_controller.text) ?? '';

  bool get _wellFormed => _jwt.isNotEmpty && GatewayTokenStore.isWellFormed(_jwt);

  String get _status {
    final text = _controller.text.trim();
    if (_jwt.isEmpty) {
      return text.isEmpty
          ? '粘贴或输入以 eyJ 开头的授权码'
          : '未识别到授权码（需 eyJ 开头的三段式）';
    }
    final parts = _jwt.split('.');
    final shape = parts.map((p) => p.length).join('/');
    final suffix = _uidSuffix == null ? '' : ' · uid 尾号 $_uidSuffix';
    return _wellFormed
        ? '已识别 ${_jwt.length} 字符 · 三段 $shape$suffix · 结构有效'
        : '已识别 ${_jwt.length} 字符 · 三段 $shape$suffix · 结构不完整';
  }

  String? get _uidSuffix {
    if (_jwt.isEmpty) return null;
    final parts = _jwt.split('.');
    if (parts.length != 3) return null;
    try {
      var t = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      while (t.length % 4 != 0) { t += '='; }
      final payload = jsonDecode(utf8.decode(base64.decode(t)));
      final uid = payload is Map ? payload['uid'] : null;
      return uid is String && uid.isNotEmpty ? uid.substring(uid.length - 4) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _save() async {
    final jwt = _jwt;
    if (jwt.isEmpty) {
      _toast(context, '请先粘贴授权码');
      return;
    }
    setState(() => _saving = true);
    final result = await WuyuGateway().verify(jwt);
    if (!mounted) return;
    setState(() => _saving = false);
    if (result == TokenVerifyResult.valid) {
      await GatewayTokenStore.save(jwt);
      if (!mounted) return;
      setState(() => _saved = jwt);
      _toast(context, '授权码已保存，重启 App 后生效');
      return;
    }
    if (result == TokenVerifyResult.unknown && GatewayTokenStore.isWellFormed(jwt)) {
      await GatewayTokenStore.save(jwt);
      if (!mounted) return;
      setState(() => _saved = jwt);
      _toast(context, '授权码已保存，重启 App 后生效（当前无法联网验签）');
      return;
    }
    _toast(context, result == TokenVerifyResult.authNotSent
        ? '授权码未能送达验证服务器，请检查网络后重试'
        : (result == TokenVerifyResult.invalid
            ? '授权码无效：请重新复制完整的 332 字符授权码，不要遗漏字符'
            : '授权码格式不完整，请重新复制完整的 332 字符授权码'));
  }

  Future<void> _clear() async {
    await GatewayTokenStore.clear();
    if (!mounted) return;
    setState(() {
      _saved = null;
      _controller.clear();
    });
    _toast(context, '授权码已清除');
  }

  void _toast(BuildContext context, String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('授权码')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('当前状态', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 6),
                  Text(_saved == null
                      ? '尚未保存授权码'
                      : '已保存 · 尾号 ${_saved!.substring(_saved!.length - 8)}',
                      style: theme.textTheme.bodyMedium),
                  if (_saved != null)
                    TextButton.icon(
                      onPressed: _clear,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('清除授权码'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text('输入授权码', style: theme.textTheme.labelLarge),
          const SizedBox(height: 8),
          TextField(
            controller: _controller,
            maxLines: 6,
            minLines: 4,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(
              hintText: '粘贴以 eyJ 开头的授权码…',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Text(_status,
              style: theme.textTheme.bodySmall?.copyWith(
                  color: _wellFormed ? theme.colorScheme.primary : null)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save),
            label: Text(_saving ? '正在验签…' : '保存授权码'),
          ),
        ],
      ),
    );
  }
}

class ThemePickerScreen extends StatelessWidget {
  const ThemePickerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final modes = [
      (0, '浅色'),
      (1, '深色'),
      (2, '跟随系统'),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('外观模式')),
      body: ListView(
        children: [
          for (final entry in modes)
            ListTile(
              title: Text(entry.$2),
              trailing: store.themeMode == entry.$1
                  ? const Icon(Icons.check)
                  : null,
              selected: store.themeMode == entry.$1,
              onTap: () => store.setThemeMode(entry.$1),
            ),
        ],
      ),
    );
  }
}
