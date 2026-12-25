import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'chapter_picker.dart';
import 'listening_tools.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'listening.dart';
import 'playback_manager.dart';
import 'storage.dart';
import 'widgets.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  double? drag;
  String? paletteUrl;
  Color? tint;
  Future<void> palette(String url) async {
    try {
      final scheme = await ColorScheme.fromImageProvider(
        provider: CachedNetworkImageProvider(url),
      );
      if (mounted && paletteUrl == url) setState(() => tint = scheme.primary);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    final store = context.watch<LocalStore>();
    final album = pm.currentAlbum;
    if (album == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('暂无播放内容')),
      );
    }
    final colors = Theme.of(context).colorScheme;
    final maxMs = pm.durationMs > 0 ? pm.durationMs.toDouble() : 1.0;
    final pos = (drag ?? pm.positionMs.toDouble()).clamp(0.0, maxMs).toDouble();
    final step = store.step;
    if (paletteUrl != pm.coverUrl) {
      paletteUrl = pm.coverUrl;
      tint = null;
      if (paletteUrl?.isNotEmpty == true) palette(paletteUrl!);
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(album.title, style: const TextStyle(fontSize: 17)),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: '睡前模式',
            icon: const Icon(Icons.dark_mode_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NightPlayer()),
            ),
          ),
          IconButton(
            tooltip: '收藏',
            onPressed: pm.toggleFavorite,
            icon: Icon(
              store.isFavorite(album.key)
                  ? Icons.favorite
                  : Icons.favorite_outline,
              color: colors.primary,
            ),
          ),
          IconButton(
            tooltip: '播放设置',
            onPressed: () => _showSettings(context),
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                (tint ?? colors.primary).withValues(alpha: .17),
                colors.surface,
              ),
              colors.surface,
              colors.surface,
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) {
              final coverSize = (box.maxHeight - 370)
                  .clamp(110.0, 230.0)
                  .toDouble();
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 14,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  blurRadius: 22,
                                  offset: const Offset(0, 9),
                                  color: colors.shadow.withValues(alpha: .17),
                                ),
                              ],
                            ),
                            child: CoverImage(
                              url: pm.coverUrl,
                              size: coverSize,
                              radius: 16,
                            ),
                          ),
                        ),
                        Wrap(
                          alignment: WrapAlignment.center,
                          children: [
                            TextButton.icon(
                              onPressed: () => showQueue(context),
                              icon: const Icon(Icons.playlist_play),
                              label: Text('队列 ${store.queue.length}'),
                            ),
                            TextButton.icon(
                              onPressed: () => switchEdition(
                                context,
                                album,
                                pm.currentChapters[pm.currentChapterIdx],
                                pm.currentChapterIdx,
                                pm.positionMs,
                              ),
                              icon: const Icon(Icons.swap_horiz),
                              label: const Text('换源续听'),
                            ),
                          ],
                        ),
                        Text(
                          '第 ${pm.currentChapterIdx + 1} 章 / 共 ${pm.currentChapters.length} 章',
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          pm.currentChapterTitle,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w600),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                        ),
                        if (pm.playbackError != null) ...[
                          Text(
                            pm.playbackError!,
                            style: TextStyle(color: colors.error),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                          TextButton(
                            key: const ValueKey('player_retry'),
                            onPressed: pm.retryCurrentChapter,
                            child: const Text('重试'),
                          ),
                        ] else if (pm.isChapterLoading)
                          const LinearProgressIndicator(),
                        Slider(
                          key: const ValueKey('player_progress'),
                          value: pos,
                          max: maxMs,
                          onChanged: pm.durationMs > 0 && !pm.isChapterLoading
                              ? (v) => setState(() => drag = v)
                              : null,
                          onChangeEnd: (v) {
                            pm.seek(v.toInt());
                            setState(() => drag = null);
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: DefaultTextStyle(
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 13,
                              fontFeatures: const [
                                ui.FontFeature.tabularFigures(),
                              ],
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(formatMs(pos.toInt())),
                                if (pm.durationMs > 0)
                                  Flexible(
                                    child: Text(
                                      '还需 ${formatMs(((maxMs - pos) / pm.speed).ceil())}',
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                Text(formatMs(pm.durationMs)),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        // 播放器控制行 5 键：上/下章两端，15 秒后退/前进置于中间。
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            IconButton(
                              key: const ValueKey('player_previous_chapter'),
                              tooltip: '上一章',
                              onPressed: pm.previousChapter,
                              icon: const Icon(Icons.skip_previous, size: 30),
                            ),
                            IconButton(
                              key: const ValueKey('player_seek_back_15'),
                              tooltip: '后退$step秒',
                              onPressed: () => pm.seekRelative(-step * 1000),
                              icon: Stack(
                                alignment: Alignment.center,
                                children: [
                                  Icon(Icons.replay, size: 30),
                                  Text(
                                    '$step',
                                    style: TextStyle(fontSize: 9, height: 1.1),
                                  ),
                                ],
                              ),
                            ),
                            GestureDetector(
                              onLongPressStart: (_) => pm.boost(true),
                              onLongPressEnd: (_) => pm.boost(false),
                              onLongPressCancel: () => pm.boost(false),
                              child: IconButton(
                                key: const ValueKey('player_play_pause'),
                                tooltip: pm.isPlaying ? '暂停' : '播放',
                                onPressed: pm.togglePlayPause,
                                icon: Icon(
                                  pm.isPlaying
                                      ? Icons.pause_circle_filled
                                      : Icons.play_circle_fill,
                                  size: 64,
                                ),
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('player_seek_forward_15'),
                              tooltip: '前进$step秒',
                              onPressed: () => pm.seekRelative(step * 1000),
                              icon: Stack(
                                alignment: Alignment.center,
                                children: [
                                  Icon(Icons.forward, size: 30),
                                  Text(
                                    '$step',
                                    style: TextStyle(fontSize: 9, height: 1.1),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('player_next_chapter'),
                              tooltip: '下一章',
                              onPressed: pm.nextChapter,
                              icon: const Icon(Icons.skip_next, size: 30),
                            ),
                          ],
                        ),

                        const SizedBox(height: 14),
                        const Divider(indent: 10, endIndent: 10),
                        Row(
                          children: [
                            _tool(
                              const Icon(Icons.queue_music),
                              '章节',
                              () async {
                                final index = await pickChapter(
                                  context,
                                  album.key,
                                  pm.currentChapters,
                                  pm.currentChapterIdx,
                                );
                                if (index != null &&
                                    pm.currentAlbum?.key == album.key &&
                                    index != pm.currentChapterIdx) {
                                  await pm.playChapterAt(index);
                                }
                              },
                            ),
                            _tool(
                              const Icon(Icons.bookmark_add_outlined),
                              '书签',
                              () => _bookmarks(pm, store),
                            ),
                            _tool(
                              Icon(
                                Icons.bedtime_outlined,
                                color: pm.sleepConfig.mode == SleepMode.off
                                    ? null
                                    : colors.primary,
                              ),
                              pm.sleepLabel,
                              () => _showSleepTimer(context),
                            ),
                            _tool(
                              Text(
                                speedLabel(pm.speed),
                                style: TextStyle(
                                  color: colors.primary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              '倍速',
                              () => _showSpeedSheet(context),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _tool(Widget icon, String title, VoidCallback action) => Expanded(
    child: InkWell(
      onTap: action,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          children: [
            SizedBox(height: 26, child: Center(child: icon)),
            const SizedBox(height: 4),
            Text(title, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    ),
  );

  void _bookmarks(PlaybackManager pm, LocalStore store) {
    final here = pm.snapshot();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: .65,
          child: Consumer<LocalStore>(
            builder: (_, data, child) {
              final marks = data.bookmarks(here.key);
              final exists = marks.any(
                (m) =>
                    m.chapterId == here.chapterId &&
                    m.positionMs ~/ 1000 == here.positionMs ~/ 1000,
              );
              return Column(
                children: [
                  ListTile(
                    title: const Text('本书书签'),
                    subtitle: Text(here.chapterProgressText),
                    trailing: FilledButton.tonal(
                      onPressed: exists ? null : () => store.toggleMark(here),
                      child: Text(exists ? '已添加' : '添加书签'),
                    ),
                  ),
                  Expanded(
                    child: marks.isEmpty
                        ? const Center(child: Text('还没有书签'))
                        : ListView.builder(
                            itemCount: marks.length,
                            itemBuilder: (_, n) {
                              final m = marks[n];
                              final idx = pm.currentAlbum?.key == m.key
                                  ? m.locate(pm.currentChapters)
                                  : -1;
                              return ListTile(
                                title: Text(m.chapterTitle),
                                subtitle: Text(
                                  idx < 0
                                      ? '目录已变化，无法定位'
                                      : m.chapterProgressText,
                                ),
                                onTap: idx < 0
                                    ? null
                                    : () {
                                        Navigator.pop(ctx);
                                        pm.playChapterAt(
                                          idx,
                                          offset: m.positionMs,
                                        );
                                      },
                                trailing: IconButton(
                                  tooltip: '删除书签',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => store.toggleMark(m),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _showSpeedSheet(BuildContext context) {
    final pm = context.read<PlaybackManager>();
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('播放倍速')),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              children: speeds.map((s) {
                return ChoiceChip(
                  label: Text(speedLabel(s)),
                  selected: (pm.speed - s).abs() < 0.01,
                  onSelected: (_) {
                    pm.setSpeed(s);
                    Navigator.of(sheetContext).pop();
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  void _showSleepTimer(BuildContext context) {
    final pm = context.read<PlaybackManager>();
    final modes = [
      (SleepMode.off, '关闭'),
      (SleepMode.chapterEnd, '本章结束'),
      (SleepMode.twoChapters, '听完 2 章'),
      (SleepMode.threeChapters, '听完 3 章'),
      (SleepMode.minutes5, '5 分钟'),
      (SleepMode.minutes10, '10 分钟'),
      (SleepMode.minutes15, '15 分钟'),
      (SleepMode.minutes30, '30 分钟'),
      (SleepMode.minutes45, '45 分钟'),
      (SleepMode.minutes60, '60 分钟'),
      (SleepMode.minutes90, '90 分钟'),
    ];
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('睡眠定时')),
            ListTile(
              leading: const Icon(Icons.alarm),
              title: const Text('到指定时间停止'),
              trailing: pm.sleepConfig.mode == SleepMode.scheduled
                  ? const Icon(Icons.check)
                  : null,
              onTap: () async {
                final time = await showTimePicker(
                  context: sheetContext,
                  initialTime: TimeOfDay.now(),
                );
                if (time == null || !sheetContext.mounted) return;
                pm.applySleepTimer(
                  SleepConfig(
                    mode: SleepMode.scheduled,
                    scheduledAt: SleepConfig.nextClockTime(
                      DateTime.now(),
                      time.hour,
                      time.minute,
                    ),
                  ),
                );
                Navigator.of(sheetContext).pop();
              },
            ),
            for (final entry in modes)
              ListTile(
                title: Text(entry.$2),
                trailing: pm.sleepConfig.mode == entry.$1
                    ? const Icon(Icons.check)
                    : null,
                onTap: () {
                  pm.applySleepTimer(SleepConfig(mode: entry.$1));
                  Navigator.of(sheetContext).pop();
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showSettings(BuildContext context) {
    final pm = context.read<PlaybackManager>();
    final store = context.read<LocalStore>();
    var rewind = store.rewind;
    var step = store.step;
    var seconds = store.number('rewind_seconds');
    var normalize = store.flag('normalize'),
        silence = store.flag('skip_silence');
    var intro = pm.skipIntro.toDouble();
    var outro = pm.skipOutro.toDouble();
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (builderContext, setState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: ListView(
              shrinkWrap: true,
              children: [
                SwitchListTile(
                  title: const Text('续听自动回退'),
                  subtitle: const Text('暂停超过 30 秒后，按间隔回退 3–30 秒'),
                  value: rewind,
                  onChanged: (v) => setState(() => rewind = v),
                ),
                ListTile(
                  title: const Text('快进 / 后退'),
                  trailing: DropdownButton<int>(
                    value: step,
                    items: [
                      for (final n in [5, 10, 15, 30, 60])
                        DropdownMenuItem(value: n, child: Text('$n 秒')),
                    ],
                    onChanged: (n) => setState(() => step = n!),
                  ),
                ),
                if (rewind)
                  ListTile(
                    title: const Text('回退时长'),
                    trailing: DropdownButton<int>(
                      value: seconds,
                      items: [
                        for (final s in [0, 3, 5, 10, 15, 20, 30])
                          DropdownMenuItem(
                            value: s,
                            child: Text(s == 0 ? '自动' : '$s 秒'),
                          ),
                      ],
                      onChanged: (s) => setState(() => seconds = s!),
                    ),
                  ),
                SwitchListTile(
                  title: const Text('音量均衡'),
                  value: normalize,
                  onChanged: (v) => setState(() => normalize = v),
                ),
                SwitchListTile(
                  title: const Text('缩短长静音'),
                  subtitle: const Text('实验功能，可能影响进度显示。长按播放键可临时加速。'),
                  value: silence,
                  onChanged: (v) => setState(() => silence = v),
                ),
                Text('片头跳过：${intro.toInt()} 秒'),
                Slider(
                  value: intro,
                  max: 300,
                  divisions: 30,
                  onChanged: (v) => setState(() => intro = v),
                ),
                Text('片尾跳过：${outro.toInt()} 秒'),
                Slider(
                  value: outro,
                  max: 300,
                  divisions: 30,
                  onChanged: (v) => setState(() => outro = v),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    store.setOption('auto_rewind', rewind);
                    store.setOption('rewind_seconds', seconds);
                    store.setOption('normalize', normalize);
                    store.setOption('skip_silence', silence);
                    pm.applyFilters().then((ok) {
                      if (!ok && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('设备暂不支持此音频滤镜')),
                        );
                      }
                    });
                    store.setOption('seek_step', step);
                    pm.setIntroSkip(intro.toInt());
                    pm.setOutroSkip(outro.toInt());
                    Navigator.of(sheetContext).pop();
                  },
                  child: const Text('保存'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
