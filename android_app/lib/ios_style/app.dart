import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/app_meta.dart';
import '../core/network/bili_client.dart';
import '../services/apk_installer.dart';
import '../services/app_update.dart';
import '../services/auto_update_checker.dart';
import '../services/browser.dart';
import '../services/home_shortcuts.dart';
import '../services/source_config.dart';
import 'audio_handler.dart';
import 'discover_screen.dart';
import 'hot_screen.dart';
import 'mine_screen.dart';
import 'playback_manager.dart';
import 'player_screen.dart';
import 'shelf_screen.dart';
import 'source_router.dart';
import 'storage.dart';
import 'widgets.dart';

Future<void> bootstrap() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await SystemChrome.setPreferredOrientations(DeviceOrientation.values);

  // v2.2.2：启动即加载持久化的音源配置（主域/fallback/白名单），使首批音源
  // 请求就用上换域后的新端点；随后 autoCheckOnLaunch 拉取云函数新配置覆盖。
  await SourceConfigStore.load();

  // v2.1.3：启动自动更新检测前置到最前面——原实现在 bootstrap 尾部，被
  // AudioService.init 的 6s 超时、本地存储加载等串行阻塞，冷启动进入「我的」
  // 页时检测尚未发起（用户反馈未触发）。unawaited 不阻塞启动，6h 节流在
  // AutoUpdateChecker 内部，结果经 ValueNotifier 广播给徽标。
  // v2.1.5：结果同时写入 launchUpdateResult，HomeShell 监听后主动弹窗提示。
  unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch().then((result) {
    if (result != null) {
      AutoUpdateChecker.instance.launchUpdateResult.value = result;
    }
  }));

  await Future.wait([
    LocalStore.instance.load(),
    BiliClient.instance.initLocal(),
  ]);

  try {
    final handler = await AudioService.init(
      builder: () => IosAudioHandler(PlaybackManager.instance),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.pages.tingyou.channel.audio',
        androidNotificationChannelName: '听书',
        androidNotificationChannelDescription: '播放有声小说',
        androidNotificationIcon: 'mipmap/ic_launcher',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
        androidNotificationClickStartsActivity: true,
      ),
    ).timeout(const Duration(seconds: 6));
    PlaybackManager.instance.addListener(() {
      if (handler is IosAudioHandler) handler.sync();
    });
  } catch (e) {
    debugPrint('[bootstrap] audio service failed: $e');
  }

  // v2.0.10：刷新桌面/锁屏快捷入口（失败静默降级）
  unawaited(HomeShortcuts.refresh(
    streakDays: LocalStore.instance.streakDays,
    lastAlbumTitle: PlaybackManager.instance.currentAlbumTitle.isEmpty
        ? null
        : PlaybackManager.instance.currentAlbumTitle,
  ));

  unawaited(PlaybackManager.instance.restoreLastSession());
  unawaited(SourceRouter(importedBooks: () => LocalStore.instance.importedBooks)
      .warmupBili());

  // v2.1.3：自动检测已前置到 bootstrap 开头（见上方），此处不再重复发起。
}

class TingYouApp extends StatelessWidget {
  const TingYouApp({super.key});

  @override
  Widget build(BuildContext context) {
    final router = SourceRouter(
      importedBooks: () => LocalStore.instance.importedBooks,
    );
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: LocalStore.instance),
        ChangeNotifierProvider.value(value: PlaybackManager.instance),
        Provider<SourceRouter>.value(value: router),
      ],
      child: Consumer<LocalStore>(
        builder: (context, store, _) {
          ThemeMode themeMode;
          switch (store.themeMode) {
            case 0:
              themeMode = ThemeMode.light;
              break;
            case 1:
              themeMode = ThemeMode.dark;
              break;
            default:
              themeMode = ThemeMode.system;
          }
          return MaterialApp(
            title: '听书',
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              useMaterial3: true,
              colorSchemeSeed: const Color(0xFF3F6ED8),
              brightness: Brightness.light,
            ),
            darkTheme: ThemeData(
              useMaterial3: true,
              colorSchemeSeed: const Color(0xFF3F6ED8),
              brightness: Brightness.dark,
            ),
            themeMode: themeMode,
            home: const HomeShell(),
          );
        },
      ),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _tab = 1;
  /// v2.1.5：启动自动检测到更新 → 主动弹窗提示；「我的」Tab 红点。
  String _availableVersion = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final checker = AutoUpdateChecker.instance;
    checker.availableVersion.addListener(_onUpdateChanged);
    checker.launchUpdateResult.addListener(_onLaunchUpdate);
    _availableVersion = checker.availableVersion.value;
    if (checker.launchUpdateResult.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onLaunchUpdate());
    }
  }

  @override
  void dispose() {
    final checker = AutoUpdateChecker.instance;
    checker.availableVersion.removeListener(_onUpdateChanged);
    checker.launchUpdateResult.removeListener(_onLaunchUpdate);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onUpdateChanged() {
    if (mounted) setState(() => _availableVersion = AutoUpdateChecker.instance.availableVersion.value);
  }

  bool get _hasUpdateBadge =>
      _availableVersion.isNotEmpty && _availableVersion != AppMeta.version;

  void _onLaunchUpdate() async {
    final result = AutoUpdateChecker.instance.launchUpdateResult.value;
    if (!mounted || result == null) return;
    AutoUpdateChecker.instance.launchUpdateResult.value = null;
    // v2.2.1：对齐「读书」——「暂不更新」记忆，同版本不再主动弹窗（红点仍保留）。
    final prefs = await SharedPreferences.getInstance();
    final dismissed = prefs.getString('updateDismissedVersion') ?? '';
    if (dismissed == (result.latestVersion ?? '')) return;
    if (!mounted) return;
    // v2.2.3：启动/回前台弹窗对齐「读书」——versionLine + changelog + 三按钮，
    // 与「我的」页检查更新面板同源（立即更新 / GitHub 备用直链 / 暂不更新）。
    final date = result.publishedAt ?? '';
    final versionLine = 'v${AppMeta.version} → v${result.latestVersion ?? ''}'
        '${date.isEmpty ? '' : ' · $date'}';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('发现新版本'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(versionLine),
              const SizedBox(height: 12),
              Text((result.changelog ?? '').isEmpty ? '暂无更新说明' : result.changelog!),
            ],
          ),
        ),
        actions: [
          // 暂不更新：记住版本，同版本不再主动弹窗（红点仍保留）。
          TextButton(
            onPressed: () async {
              await prefs.setString('updateDismissedVersion', result.latestVersion ?? '');
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('暂不更新'),
          ),
          // GitHub 备用直链（中转/镜像不可用时使用）。
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              final url = result.apkUrl ?? result.htmlUrl;
              if (url != null && url.isNotEmpty) unawaited(Browser.open(url));
            },
            child: const Text('GitHub 备用直链'),
          ),
          // 立即更新：应用内下载安装，失败回退浏览器。
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_installFromLaunch(result));
            },
            child: const Text('立即更新'),
          ),
        ],
      ),
    );
  }

  /// v2.2.1：启动弹窗「立即更新」——应用内直接下载并安装，失败回退浏览器。
  Future<void> _installFromLaunch(UpdateResult result) async {
    final url = result.apkDownloadUrl;
    if (url == null || url.isEmpty) return;
    try {
      if (ApkInstaller.isSupported) {
        final dl = await ApkInstaller.download(
          url: url,
          fileName: 'tingyou-${result.latestVersion ?? 'update'}.apk',
        );
        await ApkInstaller.install(dl.path);
        return;
      }
    } on PlatformException catch (_) {
      // 回退浏览器直链
    } catch (_) {
      // 回退浏览器直链
    }
    await Browser.open(url);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      PlaybackManager.instance.flushProgress();
    }
    // v2.1.9：从后台恢复前台时补一次更新检测（30 分钟短节流，checker 内部）。
    // 冷启动已由 bootstrap 无条件检测；这里覆盖「App 常驻后台、新版本发布后
    // 用户从后台切回」的场景。结果复用 launchUpdateResult 广播主动弹窗。
    if (state == AppLifecycleState.resumed) {
      unawaited(AutoUpdateChecker.instance.autoCheckOnForeground().then((result) {
        if (result != null) {
          AutoUpdateChecker.instance.launchUpdateResult.value = result;
        }
      }));
    }
  }

  void _openPlayer() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const PlayerScreen(),
        fullscreenDialog: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          ShelfScreen(onOpenPlayer: _openPlayer),
          const DiscoverScreen(),
          const HotScreen(),
          MineScreen(
            onOpenShelf: () => setState(() => _tab = 0),
          ),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pm.hasMedia) MiniPlayerBar(onTap: _openPlayer),
          NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              NavigationDestination(
                  icon: Icon(Icons.menu_book_outlined),
                  selectedIcon: Icon(Icons.menu_book),
                  label: '书架'),
              NavigationDestination(
                  icon: Icon(Icons.explore_outlined),
                  selectedIcon: Icon(Icons.explore),
                  label: '发现'),
              NavigationDestination(
                  icon: Icon(Icons.local_fire_department_outlined),
                  selectedIcon: Icon(Icons.local_fire_department),
                  label: '热播'),
              NavigationDestination(
                  icon: _hasUpdateBadge
                      ? const Badge(child: Icon(Icons.person_outline))
                      : const Icon(Icons.person_outline),
                  selectedIcon: _hasUpdateBadge
                      ? const Badge(child: Icon(Icons.person))
                      : const Icon(Icons.person),
                  label: '我的'),
            ],
          ),
        ],
      ),
    );
  }
}
