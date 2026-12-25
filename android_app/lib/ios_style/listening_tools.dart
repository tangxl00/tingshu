import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'models.dart';
import 'storage.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'playback_manager.dart';
import 'chapter_picker.dart';
import 'widgets.dart';

void notice(BuildContext context, String text) {
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}

Future<void> showQueue(BuildContext context) async {
  final pm = context.read<PlaybackManager>();
  await showModalBottomSheet<void>(
    context: context,
    builder: (c) {
      final store = c.watch<LocalStore>();
      final queue = store.queue;
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('播放队列'),
              subtitle: Text('在书籍详情页添加，听完当前书后依次播放'),
            ),
            for (final b in queue)
              ListTile(
                leading: CoverImage(url: b.coverUrl, size: 44),
                title: Text(b.title),
                trailing: IconButton(
                  tooltip: '移除',
                  icon: const Icon(Icons.close),
                  onPressed: () => store.enqueue(b, remove: true),
                ),
                onTap: () async {
                  Navigator.pop(c);
                  try {
                    if (await pm.startBook(b)) return;
                  } catch (_) {}
                  if (context.mounted) notice(context, '暂时无法续听，请在详情页重新选择章节');
                },
              ),
          ],
        ),
      );
    },
  );
}

class NightPlayer extends StatelessWidget {
  const NightPlayer({super.key});
  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    final store = context.watch<LocalStore>();
    final start = store.text('sleep_start');
    return Theme(
      data: ThemeData.dark(),
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          title: const Text('睡前模式'),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Opacity(
                    opacity: .35,
                    child: CoverImage(url: pm.coverUrl, size: 116, radius: 16),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    pm.currentAlbumTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.grey),
                  ),
                  Text(
                    pm.currentChapterTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 22, color: Colors.white70),
                  ),
                  IconButton(
                    iconSize: 100,
                    color: Colors.white60,
                    onPressed: pm.togglePlayPause,
                    icon: Icon(
                      pm.isPlaying ? Icons.pause_circle : Icons.play_circle,
                    ),
                  ),
                  Text(
                    pm.sleepLabel,
                    style: const TextStyle(fontSize: 24, color: Colors.white60),
                  ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      for (final opt in [
                        (SleepMode.chapterEnd, '1 章'),
                        (SleepMode.twoChapters, '2 章'),
                        (SleepMode.threeChapters, '3 章'),
                        (SleepMode.minutes30, '30 分钟'),
                        (SleepMode.off, '关闭'),
                      ])
                        ChoiceChip(
                          label: Text(opt.$2),
                          selected: pm.sleepConfig.mode == opt.$1,
                          onSelected: (_) =>
                              pm.applySleepTimer(SleepConfig(mode: opt.$1)),
                        ),
                    ],
                  ),
                  if (start.isNotEmpty)
                    TextButton(
                      onPressed: () async {
                        final h = HistoryRecord.fromJson(jsonDecode(start));
                        try {
                          final chapters = await context
                              .read<SourceRouter>()
                              .chapters(h.toAlbum());
                          final idx = h.locate(chapters);
                          if (!context.mounted) return;
                          if (idx < 0) {
                            notice(context, '章节已变化，请重新选择');
                            return;
                          }
                          pm.applySleepTimer(
                            const SleepConfig(mode: SleepMode.off),
                          );
                          await pm.playQueue(
                            album: h.toAlbum(),
                            chapters: chapters,
                            start: idx,
                            startPosMs: h.positionMs,
                          );
                        } catch (_) {
                          if (context.mounted) notice(context, '暂时无法回到睡前位置');
                        }
                      },
                      child: const Text('回到上次设置定时时的位置'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

int closestChapter(List<AppChapter> list, String title, int ordinal) {
  final match = list.indexWhere(
    (c) => c.title.trim() == title.trim() && title.trim().isNotEmpty,
  );
  if (match >= 0) return match;
  String clean(String s) =>
      s.replaceFirst(RegExp(r'^\s*第?\s*\d+\s*[章回集节]?\s*[-·:：、. ]*'), '').trim();
  final key = clean(title);
  final similar = key.length < 2
      ? -1
      : list.indexWhere((c) => clean(c.title) == key);
  return similar >= 0
      ? similar
      : list.isEmpty
      ? -1
      : ordinal.clamp(0, list.length - 1);
}

Future<void> switchEdition(
  BuildContext context,
  AppAlbum original,
  AppChapter chapter,
  int ordinal,
  int position,
) async {
  final router = context.read<SourceRouter>(),
      store = context.read<LocalStore>(),
      pm = context.read<PlaybackManager>();
  final sources = SourceRegistry.visible(
    store.enabledSearchSources(),
  ).where((s) => s != original.source).toList();
  final future = router.aggregateSearch(original.title, sources);
  final choice = await showModalBottomSheet<AppAlbum>(
    context: context,
    builder: (c) => SafeArea(
      child: FutureBuilder<AggregateOutcome>(
        future: future,
        builder: (_, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final list = (snap.data?.albums ?? [])
              .where(
                (b) =>
                    b.title.contains(original.title) ||
                    original.title.contains(b.title) && b.title.isNotEmpty,
              )
              .toList();
          int score(AppAlbum b) =>
              (b.title == original.title ? 4 : 0) +
              (b.author != null && b.author == original.author ? 2 : 0) +
              (b.teller != null && b.teller == original.teller ? 1 : 0);
          list.sort((a, b) => score(b).compareTo(score(a)));
          return ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: const Text('其他音源'),
                subtitle: Text(
                  list.isEmpty
                      ? '未找到同名版本，可在音源管理中检查已启用的音源'
                      : '当前播放 · ${chapter.title}',
                ),
              ),
              for (final b in list)
                ListTile(
                  title: Text(b.title),
                  subtitle: Text(
                    [
                      SourceRegistry.displayName(b.source),
                      b.author,
                      b.teller,
                      if (b.chapterCount != null) '${b.chapterCount} 集',
                    ].whereType<String>().join(' · '),
                  ),
                  onTap: () => Navigator.pop(c, b),
                ),
            ],
          );
        },
      ),
    ),
  );
  if (choice == null || !context.mounted) return;
  try {
    final list = await router.chapters(choice);
    if (!context.mounted) return;
    var idx = closestChapter(list, chapter.title, ordinal);
    if (idx < 0) {
      notice(context, '此版本没有可用章节');
      return;
    }
    while (true) {
      if (!context.mounted) return;
      final target = list[idx];
      final same =
          target.title.trim() == chapter.title.trim() &&
          chapter.title.trim().isNotEmpty;
      final action = await showDialog<int>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(choice.title),
          content: Text(
            '${SourceRegistry.displayName(choice.source)} · ${choice.teller ?? "主播未知"}\n原章节 ${chapter.title}\n建议第 ${idx + 1} 章 · ${target.title}\n不同录制版本的进度可能有偏差。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, -1),
              child: const Text('选章'),
            ),
            if (!target.paid)
              TextButton(
                onPressed: () => Navigator.pop(c, 0),
                child: const Text('从章首播放'),
              ),
            if (!target.paid && same && position > 0)
              FilledButton(
                onPressed: () => Navigator.pop(c, position),
                child: Text('从 ${formatMs(position)} 续听'),
              ),
          ],
        ),
      );
      if (action == null || !context.mounted) return;
      if (action >= 0) {
        if (pm.currentAlbum?.key != original.key ||
            pm.current?.chapterId != chapter.chapterId) {
          notice(context, '播放章节已变化，请重新选择版本');
          return;
        }
        await pm.playQueue(
          album: choice,
          chapters: list,
          start: idx,
          startPosMs: action,
        );
        return;
      }
      final picked = await pickChapter(context, choice.key, list, idx);
      if (picked == null) return;
      idx = picked;
    }
  } catch (_) {
    if (context.mounted) notice(context, '此音源暂不可用，请换一个版本');
  }
}

class SampleButton extends StatelessWidget {
  const SampleButton(this.book, {super.key});
  final AppAlbum book;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '试听 30 秒',
    icon: const Icon(Icons.headphones_outlined),
    onPressed: () async {
      final router = context.read<SourceRouter>(),
          pm = context.read<PlaybackManager>();
      final player = Player();
      Timer? timer;
      bool closed = false;
      final status = ValueNotifier('正在加载试听…');
      Future<void> load() async {
        try {
          await pm.pause();
          final chapters = await router.chapters(book);
          if (closed) return;
          final first = chapters.firstWhere((c) => !c.paid);
          final audio = await router.playUrl(book, first);
          if (closed) return;
          await player.open(Media(audio.url, httpHeaders: audio.headers));
          if (closed) return;
          status.value = '试听中 · ${first.title}';
          timer = Timer(const Duration(seconds: 30), () {
            player.pause();
            status.value = '试听结束';
          });
        } catch (_) {
          if (!closed) status.value = '暂时无法试听';
        }
      }

      unawaited(load());
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(book.title),
          content: ValueListenableBuilder<String>(
            valueListenable: status,
            builder: (_, s, child) => Text(s),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('结束试听'),
            ),
          ],
        ),
      );
      closed = true;
      timer?.cancel();
      await player.dispose();
      status.dispose();
    },
  );
}
