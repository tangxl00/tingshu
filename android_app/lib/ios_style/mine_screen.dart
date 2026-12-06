import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/app_meta.dart';
import '../services/app_update.dart';
import '../services/auto_update_checker.dart';
import '../services/feedback_service.dart';
import '../services/browser.dart';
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

  Future<void> _checkUpdate(BuildContext context) async {
    if (_checking) return;
    setState(() => _checking = true);
    final result = await AppUpdate.check();
    if (!context.mounted) return;
    setState(() => _checking = false);
    if (result.error != null) {
      _toast(context, result.error!);
      return;
    }
    if (!result.hasNewer) {
      await AutoUpdateChecker.instance.clear();
      _updateAvailableVersion = '';
      _toast(context, '已是最新版本');
      return;
    }
    // v2.0.13：记住目标版本，检查更新行常驻「有更新」提示（升级后自动消失）
    // v2.1.1：统一经 AutoUpdateChecker 写入，prefs + 广播同步。
    final latest = result.latestVersion ?? '';
    await AutoUpdateChecker.instance.markFromManualCheck(latest);
    setState(() => _updateAvailableVersion = latest);
    // v2.0.6：优先用国内镜像加速链接，镜像列表可在弹窗内切换（含原直链兜底）。
    final candidates = result.apkCandidates;
    int mirrorIndex = 0;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('发现新版本'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '当前 ${AppMeta.version} → ${result.latestVersion ?? ''}\n\n'
                  '${result.changelog ?? ''}',
                  maxLines: 12,
                  overflow: TextOverflow.ellipsis,
                ),
                if (candidates.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('下载源（点选切换，镜像失败可换下一个）',
                      style: TextStyle(fontSize: 12)),
                  ...candidates.asMap().entries.map((e) {
                    final idx = e.key;
                    final isLast = idx == candidates.length - 1;
                    final selected = mirrorIndex == idx;
                    return InkWell(
                      onTap: () => setDialogState(() => mirrorIndex = idx),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              selected ? Icons.check_circle : Icons.circle_outlined,
                              size: 14,
                              color: selected ? Colors.blue : Colors.grey,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${isLast ? '原直链' : '加速 ${idx + 1}'} · ${e.value}',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: selected
                                      ? Colors.black87
                                      : Colors.grey,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('稍后'),
            ),
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                if (candidates.isEmpty) return;
                final url = candidates[mirrorIndex];
                final ok = await Browser.open(url);
                if (!ok) await Share.share(url);
              },
              child: const Text('下载安装'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openFeedback(BuildContext context) async {
    final controller = TextEditingController();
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
      _toast(context, '反馈已发送，感谢你的建议');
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
                const Text('检查更新'),
                if (_hasNewerVersion)
                  Container(
                    margin: const EdgeInsets.only(left: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: Colors.orange,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text('有更新',
                        style: TextStyle(color: Colors.white, fontSize: 11)),
                  ),
              ],
            ),
            subtitle: Text(
              '当前 v${AppMeta.version} · 对比 GitHub Release',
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
                : null,
            onTap: () => _checkUpdate(context),
          ),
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
