import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import '../core/app_meta.dart';
import '../core/network/bili_client.dart';
import '../services/app_update.dart';
import '../services/auto_update_checker.dart';
import '../services/home_shortcuts.dart';
import '../services/source_config.dart';
import '../services/usage_tracker.dart';
import '../services/wuyu_gateway.dart';
import 'audio_handler.dart';
import 'discover_screen.dart';
import 'hot_screen.dart';
import 'mine_screen.dart';
import 'playback_manager.dart';
import 'player_screen.dart';
import 'required_update_screen.dart';
import 'shelf_screen.dart';
import 'shelf_updates.dart';
import 'splash_screen.dart';
import 'source_registry.dart';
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
  // v2.2.6：加载网关配置 + 消费深链带来的 token（tingshu://settoken?jwt=...）。
  await GatewayConfigStore.load();
  try {
    final deepLinkToken = await const MethodChannel('tingyou/deeplink')
        .invokeMethod<String>('consumeGatewayToken');
    if (deepLinkToken != null && deepLinkToken.isNotEmpty) {
      // v2.3.4：深链 token 用本地强校验 isExact 通过即保存，验签不阻断。
      // v2.3.3 曾要求 verify 通过才落库，但验签依赖固定章节 section=29506622，
      // 该章节失效返回 403 → unknown → 拒绝保存，深链彻底失效。
      // isExact（332 字符/三段 36-251-43/HS256/32 字节签名/uid/exp）已能挡截断错码，
      // 单字符替换漏网码由播放时 401 TOKEN_INVALID 自动清除兜底。
      if (GatewayTokenStore.isExact(deepLinkToken)) {
        await GatewayTokenStore.save(deepLinkToken);
      }
    }
  } catch (_) {
    // 旧版原生/测试环境无该 channel，忽略即可
  }
  // v2.2.6：启动读取一次授权码快照，决定喜马拉雅/蜻蜓FM 是否显示
  //（用户粘贴授权码时本次运行不变，重启 App 才刷新）。
  SourceRegistry.snapshotAuthAtLaunch(await GatewayTokenStore.read() != null);
  // v2.5.8：冷启动换一组 B站热门大IP混排，避免每次打开内容相同
  BiliHotIps.rotate();

  // v2.1.3：启动自动更新检测前置到最前面——原实现在 bootstrap 尾部，被
  // AudioService.init 的 6s 超时、本地存储加载等串行阻塞，冷启动进入「我的」
  // 页时检测尚未发起（用户反馈未触发）。unawaited 不阻塞启动，6h 节流在
  // AutoUpdateChecker 内部，结果经 ValueNotifier 广播给徽标。
  // v2.2.5：只触发检测写「有更新」标记 + 我的页红点，不主动弹窗。
  // 用户需主动进「我的」→「检查更新」才看到更新面板。
  if (!const bool.fromEnvironment('TINGSHU_PREVIEW')) unawaited(AutoUpdateChecker.instance.autoCheckOnLaunch());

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
      handler.sync();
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
  final router = SourceRouter(importedBooks: () => LocalStore.instance.importedBooks);
  unawaited(router.warmupBili());
  // 仅在进程启动时执行一次，和启动页、书架重建、软件版本检查无关。
  unawaited(ShelfUpdates(LocalStore.instance, router).run());

  // v2.1.3：自动检测已前置到 bootstrap 开头（见上方），此处不再重复发起。
}

class TingYouApp extends StatefulWidget {
  const TingYouApp({super.key});

  @override
  State<TingYouApp> createState() => _TingYouAppState();
}

class _TingYouAppState extends State<TingYouApp> {
  StreamSubscription<dynamic>? _network;

  @override
  void initState() {
    super.initState();
    if (const bool.fromEnvironment('TINGSHU_PREVIEW')) return;
    AppUpdate.policy.requiredUpdate.addListener(_onPolicyChanged);
    _network = const EventChannel('tingyou/update_network')
        .receiveBroadcastStream()
        .listen((event) {
      if (event is bool) AppUpdate.policy.networkChanged(event);
    }, onError: (Object _) {
      // 无网络回调的宿主仍在启动和恢复前台时检查。
    });
  }

  void _onPolicyChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppUpdate.policy.requiredUpdate.removeListener(_onPolicyChanged);
    _network?.cancel();
    super.dispose();
  }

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
          final update = AppUpdate.policy.requiredUpdate.value;
          return MaterialApp(
            key: ValueKey(update != null),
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
            home: update == null
                ? const LaunchSplash(child: HomeShell())
                : RequiredUpdateScreen(update: update, policy: AppUpdate.policy),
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
  int _tab = LocalStore.instance.startup;
  /// v2.1.5：启动自动检测到更新 → 主动弹窗提示；「我的」Tab 红点。
  String _availableVersion = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // v2.4.6：启动匿名统计定时上报。
    UsageTracker.instance.start();
    final checker = AutoUpdateChecker.instance;
    checker.availableVersion.addListener(_onUpdateChanged);
    _availableVersion = checker.availableVersion.value;
  }

  @override
  void dispose() {
    final checker = AutoUpdateChecker.instance;
    checker.availableVersion.removeListener(_onUpdateChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onUpdateChanged() {
    if (mounted) setState(() => _availableVersion = AutoUpdateChecker.instance.availableVersion.value);
  }

  bool get _hasUpdateBadge =>
      _availableVersion.isNotEmpty && _availableVersion != AppMeta.version;

  // v2.2.5：启动/回前台不再弹更新弹窗；检测只写 availableVersion 供红点使用。

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      PlaybackManager.instance.flushProgress();
      // v2.4.6：退后台立即上报匿名统计。
      UsageTracker.instance.flushOnBackground();
    }
    // v2.1.9：从后台恢复前台时补一次更新检测（30 分钟短节流，checker 内部）。
    // 冷启动已由 bootstrap 无条件检测；这里覆盖「App 常驻后台、新版本发布后
    // 用户从后台切回」的场景。v2.2.5 只写标记不弹窗。
    if (state == AppLifecycleState.resumed) {
      if (!const bool.fromEnvironment('TINGSHU_PREVIEW')) unawaited(AutoUpdateChecker.instance.autoCheckOnForeground());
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
    final hasMedia = context.select<PlaybackManager,bool>((p)=>p.hasMedia);
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          ShelfScreen(active: _tab == 0),
          const DiscoverScreen(),
          const HotScreen(),
          MineScreen(onOpenPlayer: _openPlayer),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasMedia) MiniPlayerBar(onTap: _openPlayer),
          NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              const NavigationDestination(icon:Icon(Icons.menu_book_outlined),selectedIcon:Icon(Icons.menu_book),label:'书架'),
              NavigationDestination(
                  icon: Icon(Icons.explore_outlined),
                  selectedIcon: Icon(Icons.explore),
                  label: '发现'),
              const NavigationDestination(icon:Icon(Icons.local_fire_department_outlined),selectedIcon:Icon(Icons.local_fire_department),label:'热榜'),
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
