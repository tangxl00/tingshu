import 'audio_cache.dart';
import 'models.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';

/// 每次冷启动刷新收藏。目录和音频各自串行，慢下载不阻塞下一本的追更。
class ShelfUpdates {
  ShelfUpdates(this.store, this.router, {this.download});

  final LocalStore store;
  final SourceRouter router;
  final Future<void> Function(AppAlbum, AppChapter)? download;
  static const maxNewChapters = 5;

  bool _eligible(FavoriteRecord book) =>
      book.source != 'import' &&
      store.isFavorite(book.key) &&
      store.isSourceEnabled(book.source) &&
      SourceRegistry.visible([book.source]).isNotEmpty;

  Future<void> _cache(FavoriteRecord book, List<AppChapter> chapters) async {
    for (final chapter in chapters) {
      if (!_eligible(book)) return;
      try {
        final album = book.toAlbum();
        if (download != null) {
          await download!(album, chapter);
          continue;
        }
        final key = AudioCache.keyFor(book.key, chapter.index);
        if (await AudioCache.instance.cachedFile(key) != null) continue;
        final audio = await router.playUrl(album, chapter);
        if (!_eligible(book)) return;
        await AudioCache.instance.prefetch(key: key, audio: audio);
      } catch (_) {
        // 单章付费、离线或链接不可用，继续处理后续章节。
      }
    }
  }

  Future<void> run() async {
    var downloads = Future<void>.value();
    final histories = store.histories;
    final priority = AudioCache.instance.priorityAlbum ??
        (histories.isEmpty ? null : histories.first.key);
    final books = store.favorites;
    final snapshot = {
      for (final f in books.where((f) => f.key == priority)) f: store.baseline(f),
      for (final f in books.where((f) => f.key != priority)) f: store.baseline(f),
    };
    final checked = <String>{};
    for (final entry in snapshot.entries) {
      final book = entry.key;
      if (!checked.add(book.key) || !_eligible(book)) continue;
      try {
        final chapters = await router
            .chapters(book.toAlbum(), forceRefresh: true)
            .timeout(const Duration(seconds: 30));
        if (chapters.isEmpty || !_eligible(book)) continue;

        // 详情页可能已读到本次更新。只给尚未看到的增量加角标，不回退章数。
        final prior = entry.value ?? 0;
        final seen = store.baseline(book) ?? 0;
        if (chapters.length > seen) {
          final writes = [
            store.setOption('total_${book.key}', chapters.length),
            if (seen > 0)
              store.setOption('new_${book.key}',
                  store.number('new_${book.key}') + chapters.length - seen),
          ];
          await Future.wait(writes);
        }
        // 无旧章数先建基线，不能把整本书视为新增。
        if (prior <= 0 || chapters.length <= prior) continue;
        final fresh = chapters.skip(prior).where((c) => !c.paid)
            .take(maxNewChapters).toList();
        downloads = downloads.then((_) => _cache(book, fresh));
      } catch (_) {
        // 单个音源超时不影响其他收藏，也不清除已有的更新标记。
      }
    }
    await downloads;
  }
}
