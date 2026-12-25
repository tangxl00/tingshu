import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'playback_manager.dart';
import 'listening.dart';
import 'models.dart';
import 'source_registry.dart';

String formatMs(int ms) {
  final sec = ms ~/ 1000;
  final m = sec ~/ 60;
  final s = sec % 60;
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

String formatDuration(int seconds) {
  return formatMs(seconds * 1000);
}

String formatListeningTime(int ms) {
  final sec = ms ~/ 1000;
  final h = sec ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  if (h > 0) return '$h小时$m分';
  return '$m分钟';
}

class CoverImage extends StatelessWidget {
  const CoverImage({
    super.key,
    required this.url,
    this.size = 60,
    this.radius = 8,
  });

  final String? url;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(Icons.auto_stories, size: size * 0.42),
    );
    final value = url;
    if (value == null || value.isEmpty) return placeholder;
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      return placeholder;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CachedNetworkImage(
        imageUrl: value,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => placeholder,
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  const EmptyView({
    super.key,
    required this.icon,
    required this.title,
    this.message,
  });

  final IconData icon;
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 56,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    if (!pm.hasMedia) return const SizedBox.shrink();
    return GestureDetector(
      onVerticalDragEnd: (d) {
        if ((d.primaryVelocity ?? 0) < -90) onTap();
      },
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(14),
            elevation: 4,
            child: InkWell(
              onTap: onTap,
              onLongPress: () => showModalBottomSheet<void>(
                context: context,
                builder: (c) => SafeArea(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      ListTile(
                        title: const Text('切换收藏'),
                        leading: const Icon(Icons.favorite_outline),
                        onTap: () {
                          Navigator.pop(c);
                          pm.toggleFavorite();
                        },
                      ),
                      ListTile(
                        title: const Text('倍速'),
                        subtitle: Wrap(
                          spacing: 8,
                          children: [
                            for (final s in speeds)
                              ActionChip(
                                label: Text(speedLabel(s)),
                                onPressed: () {
                                  Navigator.pop(c);
                                  pm.setSpeed(s);
                                },
                              ),
                          ],
                        ),
                      ),
                      for (final choice in [
                        (SleepMode.chapterEnd, '本章结束'),
                        (SleepMode.minutes30, '30 分钟'),
                        (SleepMode.off, '关闭定时'),
                      ])
                        ListTile(
                          title: Text(choice.$2),
                          onTap: () {
                            pm.applySleepTimer(SleepConfig(mode: choice.$1));
                            Navigator.pop(c);
                          },
                        ),
                    ],
                  ),
                ),
              ),
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                child: Row(
                  children: [
                    CoverImage(url: pm.coverUrl, size: 40, radius: 7),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            pm.currentAlbumTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14),
                          ),
                          if (pm.durationMs > 0)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: LinearProgressIndicator(
                                minHeight: 2,
                                value: (pm.positionMs / pm.durationMs).clamp(
                                  0.0,
                                  1.0,
                                ),
                              ),
                            ),
                          Text(
                            pm.playbackError != null
                                ? '加载失败 · 点右侧重试'
                                : '${formatMs(pm.positionMs)} · ${pm.currentChapterTitle}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('mini_play_pause'),
                      tooltip: pm.isPlaying ? '暂停' : '播放',
                      icon: Icon(
                        pm.playbackError != null
                            ? Icons.refresh
                            : pm.isPlaying
                            ? Icons.pause
                            : Icons.play_arrow,
                      ),
                      onPressed: () => pm.togglePlayPause(),
                    ),
                    IconButton(
                      tooltip: '下一章',
                      icon: const Icon(Icons.skip_next),
                      onPressed:
                          pm.currentChapterIdx + 1 < pm.currentChapters.length
                          ? pm.nextChapter
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 同一套列宽用于所有音源、榜单、搜索和书架。大字号减少列数。
class BookGrid extends StatelessWidget {
  const BookGrid({super.key, required this.itemCount, required this.itemBuilder, this.embedded = false});
  final bool embedded;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context);
      final columns = scale.scale(14) > 21 || box.maxWidth < 310
          ? 2 : box.maxWidth < 600 ? 3 : 5;
      final width = (box.maxWidth - 24 - 12 * (columns - 1)) / columns;
      return GridView.builder(
        shrinkWrap: embedded,
        primary: embedded ? false : null,
        physics: embedded ? const NeverScrollableScrollPhysics() : const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(12),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 12,
          mainAxisSpacing: 14,
          mainAxisExtent: width + 10 + scale.scale(14) * 2.6 + scale.scale(12) * 2.7,
        ),
        itemCount: itemCount,
        itemBuilder: itemBuilder,
      );
    },
  );
}

class BookTile extends StatelessWidget {
  const BookTile({
    super.key, required this.album, required this.onTap,
    this.rank, this.action, this.label, this.detail, this.onLongPress,
    this.showSource = false,
  });
  final AppAlbum album;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final int? rank;
  final Widget? action;
  final String? label;
  final String? detail;
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final info = [
      if (showSource) SourceRegistry.displayName(album.source),
      if (album.teller?.isNotEmpty == true) album.teller!
      else if (album.author?.isNotEmpty == true) album.author!,
      if (album.chapterCount != null) '${album.chapterCount}集',
      if (album.status == 0) '已完结',
      if (album.source == SourceRegistry.ytysxs && (album.playCount ?? 0) > 0)
        '${album.playCount}次浏览',
    ];
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                LayoutBuilder(builder: (_, box) => Center(child: CoverImage(
                  url: album.coverUrl, size: box.biggest.shortestSide, radius: 10,
                ))),
                if (rank != null || label != null)
                  Positioned(
                    left: 3, top: 3, right: 3,
                    child: Align(alignment: Alignment.topLeft, child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: rank != null && rank! <= 3 ? Colors.deepOrange : Colors.black.withValues(alpha: .72),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: Text(label ?? '$rank', maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                      ),
                    )),
                  ),
                if (action != null)
                  Positioned(right: 2, bottom: 2, child: Material(
                    color: colors.surface.withValues(alpha: .93), shape: const CircleBorder(), child: action,
                  )),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(album.title, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, height: 1.3, fontWeight: FontWeight.w600)),
          const SizedBox(height: 3),
          Text(detail ?? info.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, height: 1.35, color: colors.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class ChapterTile extends StatelessWidget {
  const ChapterTile({
    super.key, required this.chapter, required this.ordinal, required this.current,
    required this.heard, required this.onTap, required this.onLongPress, this.onMark,
  });

  final AppChapter chapter;
  final int ordinal;
  final bool current, heard;
  final VoidCallback onTap, onLongPress;
  final VoidCallback? onMark;

  static SliverGridDelegateWithFixedCrossAxisCount grid(BuildContext context) {
    final media = MediaQuery.of(context);
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: media.size.width >= 600 ? 4 : 2,
      mainAxisSpacing: 10, crossAxisSpacing: 10,
      mainAxisExtent: 68 + media.textScaler.scale(38),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final icon = Icon(current ? Icons.volume_up : heard ? Icons.check_circle : Icons.circle_outlined,
        size: 18, color: current || heard ? colors.primary : colors.outline);
    return Material(
      color: current ? colors.primaryContainer : colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap, onLongPress: onLongPress, borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(height: 48, child: Row(children: [
                Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft,
                  child: Text('第 $ordinal 章', style: const TextStyle(fontSize: 12)))),
                if (chapter.durationSec != null)
                  Flexible(child: FittedBox(fit: BoxFit.scaleDown,
                    child: Text(formatDuration(chapter.durationSec!), style: const TextStyle(fontSize: 11)))),
                if (onMark != null)
                  IconButton(tooltip: heard ? '标为未听' : '标为已听', onPressed: onMark, icon: icon)
                else if (current || heard) icon,
              ])),
              Text(chapter.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, height: 1.3,
                  color: current ? colors.onPrimaryContainer : heard ? colors.onSurfaceVariant : colors.onSurface)),
            ],
          ),
        ),
      ),
    );
  }
}
