import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'discover_screen.dart';
import 'hot_screen.dart';
import 'mine_screen.dart';
import 'playback_manager.dart';
import 'player_screen.dart';
import 'shelf_screen.dart';
import 'storage.dart';
import 'widgets.dart';

/// Windows 桌面两区外壳：左侧带标签导航 + 主内容 + 底部全局播放条。
/// 仅 Windows 使用；移动端仍走 app.dart 里的 HomeShell，行为完全不变。
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _TogglePlayIntent extends Intent {
  const _TogglePlayIntent();
}

class _SeekBackIntent extends Intent {
  const _SeekBackIntent();
}

class _SeekForwardIntent extends Intent {
  const _SeekForwardIntent();
}

class _PrevChapterIntent extends Intent {
  const _PrevChapterIntent();
}

class _NextChapterIntent extends Intent {
  const _NextChapterIntent();
}

class _FocusSearchIntent extends Intent {
  const _FocusSearchIntent();
}

class _FocusChaptersIntent extends Intent {
  const _FocusChaptersIntent();
}

class _DesktopShellState extends State<DesktopShell> {
  int _tab = 1;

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
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.space): _TogglePlayIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _SeekBackIntent(),
        SingleActivator(LogicalKeyboardKey.arrowRight): _SeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _PrevChapterIntent(),
        SingleActivator(LogicalKeyboardKey.arrowDown): _NextChapterIntent(),
        SingleActivator(LogicalKeyboardKey.keyF, control: true): _FocusSearchIntent(),
        SingleActivator(LogicalKeyboardKey.keyL, control: true): _FocusChaptersIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _TogglePlayIntent: CallbackAction<_TogglePlayIntent>(
            onInvoke: (_) => pm.togglePlayPause(),
          ),
          _SeekBackIntent: CallbackAction<_SeekBackIntent>(
            onInvoke: (_) => pm.seekRelative(-15000),
          ),
          _SeekForwardIntent: CallbackAction<_SeekForwardIntent>(
            onInvoke: (_) => pm.seekRelative(15000),
          ),
          _PrevChapterIntent: CallbackAction<_PrevChapterIntent>(
            onInvoke: (_) => pm.previousChapter(),
          ),
          _NextChapterIntent: CallbackAction<_NextChapterIntent>(
            onInvoke: (_) => pm.nextChapter(),
          ),
          // 桌面没有搜索框 FocusNode 句柄，先切到发现页；输入框内按键由
          // TextField 自身的 Shortcuts 消费，不会误触发这里的动作。
          _FocusSearchIntent: CallbackAction<_FocusSearchIntent>(
            onInvoke: (_) => setState(() => _tab = 1),
          ),
          // 桌面无独立章节列表焦点句柄，Ctrl+L 打开播放器章节页。
          _FocusChaptersIntent: CallbackAction<_FocusChaptersIntent>(
            onInvoke: (_) => _openPlayer(),
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      NavigationRail(
                        selectedIndex: _tab,
                        onDestinationSelected: (i) => setState(() => _tab = i),
                        labelType: NavigationRailLabelType.all,
                        destinations: const [
                          NavigationRailDestination(
                              icon: Icon(Icons.menu_book_outlined),
                              selectedIcon: Icon(Icons.menu_book),
                              label: Text('书架')),
                          NavigationRailDestination(
                              icon: Icon(Icons.explore_outlined),
                              selectedIcon: Icon(Icons.explore),
                              label: Text('发现')),
                          NavigationRailDestination(
                              icon: Icon(Icons.local_fire_department_outlined),
                              selectedIcon: Icon(Icons.local_fire_department),
                              label: Text('热播')),
                          NavigationRailDestination(
                              icon: Icon(Icons.person_outline),
                              selectedIcon: Icon(Icons.person),
                              label: Text('我的')),
                        ],
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: IndexedStack(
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
                      ),
                    ],
                  ),
                ),
                DesktopPlayerBar(onOpenPlayer: _openPlayer),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 桌面全局播放条：倍速 / 定时 / 章节 / 音量 / 收藏常驻，按钮在上、细进度条在下。
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    final store = context.watch<LocalStore>();
    if (!pm.hasMedia) return const SizedBox.shrink();
    final maxMs = pm.durationMs > 0 ? pm.durationMs.toDouble() : 1.0;
    final pos = pm.positionMs.clamp(0, pm.durationMs).toDouble();
    final isFavorite = store.isFavorite(pm.currentAlbum?.key ?? '');

    return Container(
      height: 92,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          top: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              CoverImage(url: pm.coverUrl, size: 44, radius: 7),
              const SizedBox(width: 10),
              SizedBox(
                width: 180,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      pm.currentAlbumTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      pm.currentChapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              IconButton(
                key: const ValueKey('desktop_favorite'),
                tooltip: isFavorite ? '取消收藏' : '收藏',
                onPressed: pm.toggleFavorite,
                icon: Icon(
                  isFavorite ? Icons.favorite : Icons.favorite_border,
                  size: 20,
                  color: isFavorite ? Theme.of(context).colorScheme.primary : null,
                ),
              ),
              IconButton(
                key: const ValueKey('desktop_prev_chapter'),
                tooltip: '上一章',
                onPressed: pm.previousChapter,
                icon: const Icon(Icons.skip_previous, size: 22),
              ),
              IconButton(
                key: const ValueKey('desktop_play_pause'),
                tooltip: pm.isPlaying ? '暂停' : '播放',
                onPressed: pm.togglePlayPause,
                icon: Icon(
                  pm.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill,
                  size: 38,
                ),
              ),
              IconButton(
                key: const ValueKey('desktop_next_chapter'),
                tooltip: '下一章',
                onPressed: pm.nextChapter,
                icon: const Icon(Icons.skip_next, size: 22),
              ),
              const Spacer(),
              _speedButton(context, pm),
              const SizedBox(width: 4),
              _sleepButton(context, pm),
              const SizedBox(width: 4),
              TextButton(
                key: const ValueKey('desktop_chapters'),
                onPressed: onOpenPlayer,
                child: const Text('章节'),
              ),
              const SizedBox(width: 4),
              const _VolumeButton(),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
            ),
            child: Slider(
              key: const ValueKey('desktop_progress'),
              value: pos,
              max: maxMs,
              onChanged: pm.durationMs > 0 ? (v) => pm.seek(v.toInt()) : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _speedButton(BuildContext context, PlaybackManager pm) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              children: [0.75, 1.0, 1.25, 1.5, 2.0, 3.0].map((s) {
                return ChoiceChip(
                  label: Text('${s.toString()}x'),
                  selected: (pm.speed - s).abs() < 0.01,
                  onSelected: (_) {
                    pm.setSpeed(s);
                    Navigator.of(sheetContext).pop();
                  },
                );
              }).toList(),
            ),
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text('${pm.speed.toStringAsFixed(1)}x',
            style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  Widget _sleepButton(BuildContext context, PlaybackManager pm) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('睡眠定时')),
              for (final entry in <SleepMode, String>{
                SleepMode.off: '关闭',
                SleepMode.chapterEnd: '本章结束',
                SleepMode.minutes15: '15 分钟',
                SleepMode.minutes30: '30 分钟',
                SleepMode.minutes45: '45 分钟',
                SleepMode.minutes60: '60 分钟',
              }.entries)
                ListTile(
                  title: Text(entry.value),
                  trailing: pm.sleepConfig.mode == entry.key
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    pm.applySleepTimer(SleepConfig(mode: entry.key));
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        ),
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text('定时', style: TextStyle(fontSize: 12)),
      ),
    );
  }
}

/// 音量：图标按钮 + hover 竖向气泡滑块（上下滑动调节）。
class _VolumeButton extends StatefulWidget {
  const _VolumeButton();

  @override
  State<_VolumeButton> createState() => _VolumeButtonState();
}

class _VolumeButtonState extends State<_VolumeButton> {
  bool _open = false;
  double _volume = 1.0;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _open = true),
      onExit: (_) => setState(() => _open = false),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          IconButton(
            key: const ValueKey('desktop_volume'),
            tooltip: '音量',
            onPressed: () => setState(() => _open = !_open),
            icon: const Icon(Icons.volume_up, size: 20),
          ),
          if (_open)
            Positioned(
              bottom: 42,
              child: Container(
                width: 46,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Theme.of(context).dividerColor),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x22000000),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${(_volume * 100).round()}%',
                        style: const TextStyle(fontSize: 10)),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 100,
                      child: RotatedBox(
                        quarterTurns: 3,
                        child: Slider(
                          value: _volume,
                          max: 1.0,
                          onChanged: (v) {
                            setState(() => _volume = v);
                            context.read<PlaybackManager>().setVolume(v);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
