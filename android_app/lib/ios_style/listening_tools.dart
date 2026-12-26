import 'package:flutter/material.dart';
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
