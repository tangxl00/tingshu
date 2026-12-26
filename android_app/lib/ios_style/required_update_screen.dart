import 'dart:async';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/app_meta.dart';
import '../services/apk_installer.dart';
import '../services/app_update.dart';
import '../services/browser.dart';
import '../services/required_update.dart';
import 'update_layout.dart';

/// 代替整个应用导航栈，避免播放器、弹层或系统返回键绕过有效的强制升级。
class RequiredUpdateScreen extends StatefulWidget {
  const RequiredUpdateScreen({super.key, required this.update, required this.policy});

  final RequiredUpdate update;
  final UpdatePolicyController policy;

  @override
  State<RequiredUpdateScreen> createState() => _RequiredUpdateScreenState();
}

class _RequiredUpdateScreenState extends State<RequiredUpdateScreen>
    with WidgetsBindingObserver {
  bool _installing = false;
  bool _checking = false;
  Timer? _refreshTimer;
  String _message = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _scheduleChecks();
  }

  void _scheduleChecks() {
    _refreshTimer ??= Timer.periodic(
      const Duration(minutes: 10),
      (_) => unawaited(_check()),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _scheduleChecks();
      unawaited(_check());
    } else {
      _refreshTimer?.cancel();
      _refreshTimer = null;
    }
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    await widget.policy.refresh();
    if (mounted) setState(() => _checking = false);
  }

  void _status(String text) {
    if (mounted) setState(() => _message = text);
  }

  Future<void> _alternate() async {
    final url = widget.update.apkUrl;
    try {
      if (!await Browser.open(url) && mounted) {
        await SharePlus.instance.share(ShareParams(text: url));
      }
    } catch (_) {
      _status('暂时无法打开下载链接，请稍后重试。');
    }
  }

  Future<void> _install() async {
    if (_installing) return;
    setState(() => _installing = true);
    final url = widget.update.apkUrl;
    try {
      final allowed = await ApkInstaller.canInstallUnknownApps();
      if (!mounted || widget.update.apkUrl != url) return;
      if (!allowed) {
        _status('请先允许安装未知应用，返回后再点立即更新。');
        await ApkInstaller.openInstallSettings();
        return;
      }
      _status('正在下载安装包…');
      final download = await ApkInstaller.download(
        url: DownloadMirrors.primary(url)!,
        fileName: 'tingyou-required-${widget.update.version}.apk',
      );
      if (!mounted ||
          widget.update.apkUrl != url ||
          widget.policy.requiredUpdate.value?.apkUrl != url) {
        return;
      }
      if (download.size != widget.update.apkSize) {
        _status('安装包不完整，请尝试备用下载。');
        return;
      }
      final result = await ApkInstaller.install(
        download.path,
        expectedVersion: widget.update.version,
      );
      if (result.needPermission) {
        _status('请先允许安装未知应用，返回后再点立即更新。');
      } else if (result.installed) {
        _status('请在系统安装界面确认更新。');
      } else {
        _status('安装未完成，请尝试备用下载。');
      }
    } catch (_) {
      _status('更新未完成，请尝试备用下载。');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = UpdatePalette(context);
    final update = widget.update;
    return PopScope(
      canPop: false,
      child: UpdatePage(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(17),
                  child: Image.asset('assets/logo.png', width: 62, height: 62,
                      semanticLabel: AppMeta.name),
                ),
              ),
              const SizedBox(height: 23),
              Text('需要更新才能继续使用', style: colors.heading, textAlign: TextAlign.center),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 24,
                runSpacing: 4,
                children: [
                  Text('当前版本 ${AppMeta.version}', style: colors.body),
                  Text('新版本 ${update.version}', style: colors.body),
                ],
              ),
              if (update.minimum != update.version)
                Text('最低支持版本 ${update.minimum}', style: colors.body,
                    textAlign: TextAlign.center),
              const SizedBox(height: 15),
              Text('新版本已发布满 3 天，请更新后继续使用。', style: colors.body,
                  textAlign: TextAlign.center),
              const SizedBox(height: 36),
              UpdateActions(
                primaryLabel: _installing ? '正在下载安装…' : '立即更新',
                onInstall: _installing || _checking ? null : _install,
                onAlternate: _installing ? null : _alternate,
                finalLabel: _checking ? '正在检查…' : '重新检查',
                onFinal: _checking ? null : _check,
              ),
              if (_message.isNotEmpty)
                Text(_message, textAlign: TextAlign.center, style: colors.body),
            ],
          ),
        ),
      ),
    );
  }
}
