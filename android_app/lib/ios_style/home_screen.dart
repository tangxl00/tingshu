import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'album_screen.dart';
import 'audio_cache.dart';
import 'source_registry.dart';
import 'package:flutter/services.dart';
import 'hot_screen.dart';
import 'models.dart';
import 'playback_manager.dart';
import 'source_router.dart';
import 'storage.dart';
import 'widgets.dart';

class ListeningHome extends StatefulWidget {
  const ListeningHome({
    super.key,
    required this.onDiscover,
    required this.onPlayer,
    required this.onShelf,
  });
  final VoidCallback onDiscover, onPlayer, onShelf;
  @override
  State<ListeningHome> createState() => _ListeningHomeState();
}

class _ListeningHomeState extends State<ListeningHome> {
  bool busy = false;
  List<AppAlbum> picks = [];
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final store = context.read<LocalStore>();
      for (final f in store.favorites) {
        final n = store.number('new_${f.key}');
        if (n > 0) changes[f.key] = n;
      }
      if (store.favorites.isNotEmpty &&
          store.flag('auto_updates') &&
          DateTime.now().millisecondsSinceEpoch - store.number('checked_at') >
              6 * 3600000) {
        check();
      }
      recommend();
    });
  }

  Future<void> recommend() async {
    final store = context.read<LocalStore>();
    final router = context.read<SourceRouter>();
    final books = store.favorites;
    final latest = store.histories.firstOrNull;
    final seed =
        books.where((b) => b.key == latest?.key).firstOrNull ??
        books.firstOrNull;
    final source = seed?.source ?? latest?.source ?? SourceRegistry.bili;
    if (source == 'import' ||
        !store.isSourceEnabled(source) ||
        SourceRegistry.visible([source]).isEmpty) {
      return;
    }
    try {
      final word = seed?.author ?? seed?.teller ?? latest?.albumTitle;
      final list = word != null && word.isNotEmpty
          ? await router.search(source, word)
          : (await router.discoverCategory(source, 'hot')).items;
      final fresh =
          list
              .where(
                (b) =>
                    store.historyFor(b.key) == null && !store.isFavorite(b.key),
              )
              .toList()
            ..shuffle();
      if (mounted) setState(() => picks = fresh.take(9).toList());
    } catch (_) {}
  }

  Future<bool> wifi() async {
    try {
      return await const MethodChannel(
            'tingshu/connection',
          ).invokeMethod<bool>('wifi') ??
          false;
    } catch (_) {
      return false;
    }
  }

  void options() {
    showModalBottomSheet<void>(
      context: context,
      builder: (c) {
        final store = c.watch<LocalStore>();
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text('收藏追更'),
                subtitle: Text('启动时至多每 6 小时检查一次，每本最多缓存 5 个新章节'),
              ),
              for (final item in [
                ('auto_updates', '自动检查'),
                ('wifi_only', '仅在 Wi-Fi 下检查和缓存'),
                ('cache_updates', '自动缓存新章节'),
              ])
                SwitchListTile(
                  title: Text(item.$2),
                  value: store.flag(item.$1, fallback: item.$1 == 'wifi_only'),
                  onChanged: (v) => store.setOption(item.$1, v),
                ),
            ],
          ),
        );
      },
    );
  }

  bool checking = false;
  final changes = <String, int>{};
  String? status;
  Future<void> check() async {
    if (checking) return;
    final store = context.read<LocalStore>();
    final router = context.read<SourceRouter>();
    setState(() {
      checking = true;
      status = null;
    });
    final restricted = store.flag('wifi_only', fallback: true);
    if (restricted && !await wifi()) {
      if (mounted) {
        setState(() {
          checking = false;
          status = '等待 Wi-Fi 连接，可在追更设置中调整';
        });
      }
      return;
    }
    await store.setOption('checked_at', DateTime.now().millisecondsSinceEpoch);
    var failed = 0, checked = 0;
    for (final f in store.favorites) {
      if (!mounted) return;
      if (f.source == 'import' ||
          !store.isSourceEnabled(f.source) ||
          SourceRegistry.visible([f.source]).isEmpty) {
        continue;
      }
      if (restricted && !await wifi()) break;
      try {
        final chapters = await router
            .chapters(f.toAlbum(), forceRefresh: true)
            .timeout(const Duration(seconds: 15));
        if (!mounted) return;
        if (chapters.isEmpty) {
          failed++;
          continue;
        }
        final old = store.baseline(f);
        if (old != null && old > 0 && chapters.length > old) {
          final delta = chapters.length - old + store.number('new_${f.key}');
          changes[f.key] = delta;
          await store.setOption('new_${f.key}', delta);
          if (store.flag('cache_updates')) {
            for (final chapter
                in chapters.skip(old).where((c) => !c.paid).take(5)) {
              if (!mounted || restricted && !await wifi()) break;
              try {
                final audio = await router.playUrl(f.toAlbum(), chapter);
                if (restricted && !await wifi()) break;
                await AudioCache.instance.prefetch(
                  key: AudioCache.keyFor(f.key, chapter.index),
                  audio: audio,
                );
              } catch (_) {}
            }
          }
        }
        if (old == null || chapters.length > old) {
          await store.setOption('total_${f.key}', chapters.length);
        }
        checked++;
      } catch (_) {
        failed++;
      }
    }
    if (mounted) {
      setState(() {
        checking = false;
        status =
            '已检查 $checked 本，${changes.length} 本更新${failed == 0 ? "" : "，$failed 本暂不可用"}';
      });
    }
  }

  void album(AppAlbum book) => Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => AlbumScreen(album: book)),
  );
  Future<void> play(HistoryRecord h) async {
    if (busy) return;
    setState(() => busy = true);
    final pm = context.read<PlaybackManager>();
    try {
      if (pm.currentAlbum?.key == h.key &&
          (pm.isPlaying ||
              (h.locate(pm.currentChapters) == pm.currentChapterIdx &&
                  (pm.positionMs - h.positionMs).abs() < 5000))) {
        if (!pm.isPlaying) await pm.resume();
      } else if (!await pm.openHistory(h)) {
        if (mounted) album(h.toAlbum());
        return;
      }
      if (mounted) widget.onPlayer();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法续听，请检查网络后重试')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final books = store.histories;
    changes.removeWhere(
      (key, _) => store.number('new_$key') == 0 || !store.isFavorite(key),
    );
    for (final f in store.favorites) {
      if (store.number('new_${f.key}') > 0) {
        changes[f.key] = store.number('new_${f.key}');
      }
    }
    final latest = books.firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          '听书',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 26),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HotScreen()),
            ),
            icon: const Icon(Icons.local_fire_department_outlined),
            label: const Text('热播榜'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        children: [
          SearchBar(
            hintText: '搜索书名、作者或主播',
            leading: const Icon(Icons.search),
            elevation: const WidgetStatePropertyAll(0),
            onTap: widget.onDiscover,
            readOnly: true,
          ),
          const SizedBox(height: 20),
          if (latest != null)
            Material(
              color: colors.primaryContainer,
              borderRadius: BorderRadius.circular(20),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => play(latest),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      CoverImage(url: latest.coverUrl, size: 84, radius: 12),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '继续收听',
                              style: TextStyle(
                                color: colors.onPrimaryContainer,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              latest.albumTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              latest.chapterProgressText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (latest.durationMs > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: LinearProgressIndicator(
                                  value: latest.percent / 100,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      busy
                          ? const SizedBox.square(
                              dimension: 24,
                              child: CircularProgressIndicator(),
                            )
                          : Icon(
                              Icons.play_circle_fill,
                              color: colors.primary,
                              size: 38,
                            ),
                    ],
                  ),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: FilledButton.icon(
                onPressed: widget.onDiscover,
                icon: const Icon(Icons.explore),
                label: const Text('去发现第一本书'),
              ),
            ),
          if (books.length > 1) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('最近收听'),
              trailing: TextButton(
                onPressed: widget.onShelf,
                child: const Text('书架 ›'),
              ),
            ),
            SizedBox(
              height: 112 + MediaQuery.textScalerOf(context).scale(40),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: (books.length - 1).clamp(0, 10),
                separatorBuilder: (_, i) => const SizedBox(width: 12),
                itemBuilder: (_, n) {
                  final book = books[n + 1];
                  return InkWell(
                    onTap: () => play(book),
                    child: SizedBox(
                      width: 100,
                      child: Column(
                        children: [
                          CoverImage(url: book.coverUrl, size: 100),
                          const SizedBox(height: 6),
                          Text(
                            book.albumTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (store.favorites.isNotEmpty) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('收藏追更'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: checking ? null : check,
                    child: Text(checking ? '检查中…' : '检查更新'),
                  ),
                  IconButton(
                    tooltip: '追更设置',
                    onPressed: options,
                    icon: const Icon(Icons.settings_outlined),
                  ),
                ],
              ),
            ),
            if (checking) const LinearProgressIndicator(),
            if (status != null) Text(status!, style: theme.textTheme.bodySmall),
            for (final f
                in store.favorites
                    .where((f) => changes.containsKey(f.key))
                    .followedBy(
                      store.favorites
                          .where((f) => !changes.containsKey(f.key))
                          .take(3),
                    ))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CoverImage(url: f.coverUrl, size: 48),
                title: Text(
                  f.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  store.historyFor(f.key)?.chapterProgressText ?? '待听',
                ),
                trailing: changes[f.key] == null
                    ? null
                    : Text(
                        '新增 ${changes[f.key]} 集',
                        style: TextStyle(color: colors.primary),
                      ),
                onTap: () => album(f.toAlbum()),
              ),
          ],
          if (picks.isNotEmpty) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                books.isEmpty && store.favorites.isEmpty ? '热门精选' : '猜你喜欢',
              ),
              trailing: TextButton(
                onPressed: recommend,
                child: const Text('换一批'),
              ),
            ),
            SizedBox(
              height: 118 + MediaQuery.textScalerOf(context).scale(45),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: picks.length,
                separatorBuilder: (_, i) => const SizedBox(width: 12),
                itemBuilder: (_, n) {
                  final book = picks[n];
                  return InkWell(
                    onTap: () => album(book),
                    child: SizedBox(
                      width: 100,
                      child: Column(
                        children: [
                          CoverImage(url: book.coverUrl, size: 100),
                          const SizedBox(height: 6),
                          Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
