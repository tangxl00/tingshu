import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/app_meta.dart';
import '../services/apk_installer.dart';
import '../services/app_icon_service.dart';
import '../services/app_update.dart';
import '../services/auto_update_checker.dart';
import '../services/feedback_service.dart';
import '../services/browser.dart';
import '../services/wuyu_gateway.dart';
import 'existing_books.dart';
import 'cache_cleaner.dart';
import 'disclaimer_screen.dart';
import 'history_screen.dart';
import 'listening_trend_screen.dart';
import 'source_manage_screen.dart';
import 'storage.dart';
import 'widgets.dart';

class MineScreen extends StatefulWidget {
  const MineScreen({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  State<MineScreen> createState() => _MineScreenState();
}

class _MineScreenState extends State<MineScreen> {
  static const _tabs = ['书架', '发现', '热榜', '我的'];

  void _pickTab(LocalStore store) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final entry in _tabs.indexed)
            ListTile(
              title: Text(entry.$2),
              trailing: entry.$1 == store.startup ? const Icon(Icons.check) : null,
              onTap: () {
                store.setOption('start_tab_v2', entry.$1);
                Navigator.pop(sheet);
              },
            ),
        ]),
      ),
    );
  }

  bool _checking = false;
  bool _sendingFeedback = false;
  int _cacheBytes = 0;
  /// 优化·缓存清理量化
  int _lastFreedBytes = 0;
  String _lastClearAt = '';
  /// v2.0.13：检查更新发现新版本后记住目标版本，在「检查更新」行常驻「有更新」提示。
  String _updateAvailableVersion = '';

  // v2.2.1：对齐「读书」的检查更新设置——页内常驻面板 + 三按钮 + 暂不更新记忆。
  /// 手动检查结果（供页内面板展示，不随弹窗销毁）。
  UpdateResult? _updateResult;
  /// 是否展开检查更新面板（读书：页内展开而非遮罩弹窗）。
  bool _updatePanelOpen = false;
  /// 自动检测结果只自动展开一次，避免每次进「我的」重复打云函数。
  bool _didAutoPresentUpdate = false;
  /// 失败/无更新消息（面板内消息行，不再用 toast 一闪而过）。
  String _updateMessage = '';
  /// 当前选中的下载镜像索引。
  int _mirrorIndex = 0;
  /// v2.5.4：应用内下载安装中（显示进度并禁用按钮）。
  bool _installing = false;
  /// 下载安装中（显示进度）。
  /// v2.4.2：「暂不更新」仅当次启动有效——实例字段，重新进入 App 后失效。
  String _dismissedVersion = '';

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
    final v = AutoUpdateChecker.instance.availableVersion.value;
    setState(() => _updateAvailableVersion = v);
    // 冷启动/开屏预加载已检测到新版本（红点）→ 进入「我的」自动展开页内卡片。
    // 用户点过「暂不更新」的同版本不自动展开；每个页面实例只自动展开一次。
    // v2.4.2：暂不更新改为内存态（_dismissedVersion），重新进入 App 后失效。
    if (!const bool.fromEnvironment('TINGSHU_PREVIEW') &&
        v.isNotEmpty &&
        v != AppMeta.version &&
        !_didAutoPresentUpdate &&
        _dismissedVersion != v &&
        mounted) {
      _didAutoPresentUpdate = true;
      await _checkUpdate(context);
    }
  }

  bool get _hasNewerVersion =>
      _updateAvailableVersion.isNotEmpty &&
      _updateAvailableVersion != AppMeta.version;

  Future<void> _refreshCacheSize() async {
    int size;
    try {
      size = await CacheCleaner.instance.cacheSizeBytes();
    } on Exception {
      // 系统临时目录不可用时仍可打开听书历史。
      return;
    }
    final rec = await CacheCleaner.instance.lastClearRecord();
    if (mounted) {
      setState(() {
        _cacheBytes = size;
        _lastFreedBytes = rec.$1;
        _lastClearAt = rec.$2;
      });
    }
  }

  Future<void> _clearCache(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理缓存'),
        content: Text(
          '将清理临时缓存（音频预取、封面图片），不影响已添加的离线下载与收听记录。'
          '${_lastClearAt.isEmpty ? "" : "\n上次清理 $_lastClearAt · 释放 ${CacheCleaner.formatBytes(_lastFreedBytes)}"}',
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
    await CacheCleaner.instance.saveLastClear(freed);
    await _refreshCacheSize();
    if (context.mounted) {
      _toast(context, '已释放 ${CacheCleaner.formatBytes(freed)} 缓存 · 上次清理 $_lastClearAt');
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
    await AutoUpdateChecker.instance.markFromManualCheck(latest);
    if (!mounted) return;
    setState(() {
      _updateAvailableVersion = latest;
      _updateResult = result;
      _mirrorIndex = 0;
      // v2.4.2：「暂不更新」仅当次有效——内存态同版本不再自动展开，
      // 也不弹消息（用户反馈手动检查仍弹窗重复打扰）。
      _updatePanelOpen = _dismissedVersion != latest;
      _updateMessage = '';
    });
  }

  /// v2.5.4：主按钮恢复应用内下载 + 拉起系统安装器（安卓先做，iOS 仍跳浏览器）。
  /// 复用 v2.2.1 落地的 tingyou/apk_installer Channel；镜像切换仍生效。
  /// 下载/安装失败回退浏览器直链，再失败回退分享直链。
  Future<void> _downloadAndInstall(UpdateResult info) async {
    final candidates = info.apkCandidates;
    if (candidates.isEmpty) return;
    final idx = _mirrorIndex.clamp(0, candidates.length - 1).toInt();
    final url = candidates[idx];

    // 非 Android（或 Channel 不可用）回退浏览器直链。
    if (!ApkInstaller.isSupported) {
      final ok = await Browser.open(url);
      if (!ok) await SharePlus.instance.share(ShareParams(text: url));
      return;
    }

    // Android 8+ 未知来源权限：未授权先引导设置页，用户返回后需再次点击。
    if (!await ApkInstaller.canInstallUnknownApps()) {
      await ApkInstaller.openInstallSettings();
      if (mounted) _toast(context, '请先允许「安装未知应用」，再点立即更新');
      return;
    }

    if (_installing) return;
    setState(() => _installing = true);
    try {
      final dl = await ApkInstaller.download(url: url);
      final res = await ApkInstaller.install(dl.path);
      if (res.needPermission) {
        if (mounted) _toast(context, '授权「安装未知应用」后，再点立即更新');
        return;
      }
      if (res.installed) {
        if (mounted) _toast(context, '已拉起安装，请确认完成更新');
        return;
      }
      throw Exception(res.message ?? 'install failed');
    } catch (e) {
      // 下载/安装失败：回退浏览器直链，再失败回退分享。
      final ok = await Browser.open(url);
      if (!ok) await SharePlus.instance.share(ShareParams(text: url));
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  /// v2.2.1：GitHub 备用直链（读书：中转不可用时用户主动选择）。
  Future<void> _openGithubAsset(UpdateResult info) async {
    final url = info.apkUrl;
    if (url == null || url.isEmpty) return;
    final ok = await Browser.open(url);
    if (!ok) await SharePlus.instance.share(ShareParams(text: url));
  }

  /// v2.4.2：「暂不更新」仅当次启动有效——内存态，不写 SharedPreferences。
  void _dismissUpdate(String version) {
    if (!mounted) return;
    setState(() {
      _dismissedVersion = version;
      _updatePanelOpen = false;
    });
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
                icon: Icon(_installing
                    ? Icons.downloading
                    : Icons.system_update_rounded),
                label: Text(_installing
                    ? '正在下载安装…'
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
            // v2.4.3：镜像/原生安装均失败时，显式提供复制下载链接兜底（双端对齐 iOS）。
            if (hasNewer && candidates.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.copy_all_outlined, size: 14),
                  label: const Text('复制下载链接'),
                  onPressed: () async {
                    final idx = _mirrorIndex.clamp(0, candidates.length - 1).toInt();
                    await SharePlus.instance.share(ShareParams(text: candidates[idx]));
                  },
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _openFeedback(BuildContext context) async {
    final controller = TextEditingController();
    var savedAuthCode = false;
    File? attachedImage; // 优化·建议反馈加图片
    final sent = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('建议反馈'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('写下你的建议或问题，我们会通过 Telegram 收到。',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                maxLines: 5,
                minLines: 3,
                // v2.3.0：输入时实时刷新严格诊断（字符数/三段长度是否达标）。
                onChanged: (_) => setDialogState(() {}),
                decoration: const InputDecoration(
                  hintText: '请输入建议或问题…',
                  border: OutlineInputBorder(),
                ),
              ),
              // 优化·建议反馈加图片
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.image_outlined, size: 16),
                label: Text(attachedImage == null ? '添加图片（可选）' : '更换图片'),
                onPressed: () async {
                  final picker = ImagePicker();
                  final x = await picker.pickImage(source: ImageSource.gallery, imageQuality: 80);
                  if (x != null && ctx.mounted) {
                    setDialogState(() => attachedImage = File(x.path));
                  }
                },
              ),
              if (attachedImage != null) ...[
                const SizedBox(height: 6),
                Row(children: [
                  Image.file(attachedImage!, width: 44, height: 44, fit: BoxFit.cover),
                  const SizedBox(width: 8),
                  const Text('已附图片', style: TextStyle(fontSize: 12)),
                  const Spacer(),
                  TextButton(
                    onPressed: () => setDialogState(() => attachedImage = null),
                    child: const Text('移除'),
                  ),
                ]),
              ],
              // v2.3.0：反馈框内即时诊断——粘贴时就标出是否 332/36-251-43，
              // 杜绝 v2.2.8「331 错版仍显示结构有效」的误导。
              if (GatewayTokenStore.extractJWT(controller.text) != null) ...[
                const SizedBox(height: 8),
                Text(
                  GatewayTokenStore.diagnostic(
                      GatewayTokenStore.extractJWT(controller.text)!),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: GatewayTokenStore.isExact(
                            GatewayTokenStore.extractJWT(controller.text)!)
                        ? Colors.green
                        : Colors.red,
                  ),
                ),
              ],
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
                      // v2.3.0：保存前先严格长度校验（332 字符 + 三段 36/251/43），
                      // 在验签前就拦截 331 错版并把实际字符数/三段长度回显给用户。
                      final jwt = GatewayTokenStore.extractJWT(text);
                      if (jwt != null) {
                        if (!GatewayTokenStore.isExact(jwt)) {
                          _toast(ctx, '授权码不完整：${GatewayTokenStore.diagnostic(jwt)}');
                          return;
                        }
                        // v2.3.4：本地强校验通过即保存，验签不阻断。
                        // v2.3.3 曾改为「只有网关验签通过才落库」，但验签依赖固定章节
                        // section=29506622，该章节一旦失效返回 403 → verify 判 unknown →
                        // 拒绝保存，连完全正确的授权码都存不进去，播放时报「尚未设置授权码」。
                        // 现改为纯本地 isExact 强校验（332 字符/三段 36-251-43/HS256/32 字节签名/
                        // uid 非空/exp 未过期）通过即保存，不依赖任何外网章节；
                        // 单字符替换等漏网坏码由播放时的 401 TOKEN_INVALID 自动清除兜底。
                        await GatewayTokenStore.save(jwt);
                        savedAuthCode = true;
                        if (ctx.mounted) Navigator.pop(ctx, true);
                        return;
                      }
                      setDialogState(() => _sendingFeedback = true);
                      try {
                        if (attachedImage != null) {
                          final bytes = await attachedImage!.readAsBytes();
                          await FeedbackService.sendPhoto(text, bytes);
                        } else {
                          await FeedbackService.send(text);
                        }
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
      appBar: AppBar(
        automaticallyImplyLeading: false,
        centerTitle: true,
        title: const Text('我的'),
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('听书数据',
                style: Theme.of(context).textTheme.labelLarge),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const ListeningTrendScreen(),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        Text(formatListeningTime(store.totalListeningMs),
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 4),
                        const Text('总时长',
                            style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Text(formatListeningTime(store.todayListeningMs),
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 4),
                        const Text('今日时长',
                            style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Text('${store.streakDays} 天',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 4),
                        const Text('连续听书',
                            style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('常用', style: Theme.of(context).textTheme.labelLarge),
          ),
          ListTile(
            title: const Text('听书历史'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HistoryScreen(onOpenPlayer: widget.onOpenPlayer),
              ),
            ),
          ),
          ListTile(
            title: const Text('启动页面'),
            trailing: Text(_tabs[store.startup]),
            onTap: () => _pickTab(store),
          ),
          ListTile(
            title: const Text('外观模式'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const ThemePickerScreen(),
              ),
            ),
          ),
          ListTile(
            title: const Text('应用图标'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const AppIconPickerScreen(),
              ),
            ),
          ),
          if (store.importedBooks.isNotEmpty)
            ListTile(
              title: const Text('本地书籍'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showExistingBooks(context),
            ),
          ListTile(
            title: const Text('音源管理'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const SourceManageScreen(),
              ),
            ),
          ),
          ListTile(
            title: const Text('清理缓存'),
            subtitle: Text(_lastClearAt.isEmpty
                ? '当前缓存 ${CacheCleaner.formatBytes(_cacheBytes)}'
                : '当前 ${CacheCleaner.formatBytes(_cacheBytes)} · 上次清理 $_lastClearAt 释放 ${CacheCleaner.formatBytes(_lastFreedBytes)}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _clearCache(context),
          ),
          ListTile(
            title: const Text('建议反馈'),
            subtitle: const Text('想法与问题，欢迎反馈'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openFeedback(context),
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child:
                Text('关于', style: Theme.of(context).textTheme.labelLarge),
          ),
          if (const bool.fromEnvironment('TINGSHU_PREVIEW'))
            const ListTile(title: Text('当前版本'), trailing: Text('v${AppMeta.version}-preview'))
          else ListTile(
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
              '当前 v${AppMeta.version}',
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
          if (!const bool.fromEnvironment('TINGSHU_PREVIEW') && _updatePanelOpen)
            _updatePanel(context),
          ListTile(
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

/// v2.5.9：应用图标选择（经典 + 9 款备选，截图式缩略图列表）
class AppIconPickerScreen extends StatefulWidget {
  const AppIconPickerScreen({super.key});

  @override
  State<AppIconPickerScreen> createState() => _AppIconPickerScreenState();
}

class _AppIconPickerScreenState extends State<AppIconPickerScreen> {
  int _mode = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    AppIconService.instance.getMode().then((v) {
      if (mounted) setState(() { _mode = v; _loading = false; });
    });
  }

  Future<void> _select(int mode) async {
    if (mode == _mode) return;
    final ok = await AppIconService.instance.setMode(mode);
    if (!mounted) return;
    if (ok) {
      setState(() => _mode = mode);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('切换失败，请稍后重试')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(title: const Text('应用图标')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              itemCount: AppIconService.options.length,
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 106),
              itemBuilder: (context, index) {
                final entry = AppIconService.options[index];
                final selected = _mode == entry.mode;
                return ListTile(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.asset(
                      entry.asset,
                      width: 44,
                      height: 44,
                      fit: BoxFit.cover,
                    ),
                  ),
                  title: Text(
                    entry.title,
                    style: TextStyle(color: selected ? primary : null),
                  ),
                  trailing: selected
                      ? Icon(Icons.check, color: primary)
                      : null,
                  selected: selected,
                  onTap: () => _select(entry.mode),
                );
              },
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
