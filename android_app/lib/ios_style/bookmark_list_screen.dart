import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'models.dart';
import 'playback_manager.dart';
import 'source_router.dart';
import 'storage.dart';

/// v2.0.10：时间戳书签列表——与 iOS BookmarkListScreen 对等。
/// 点击书签直达对应章节位置，可删除。
class BookmarkListScreen extends StatelessWidget {
  const BookmarkListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final bookmarks = store.bookmarks;
    return Scaffold(
      appBar: AppBar(title: const Text('书签')),
      body: bookmarks.isEmpty
          ? const Center(
              child: Text('还没有书签\n播放时点「书签」按钮记录时间点',
                  textAlign: TextAlign.center),
            )
          : ListView.builder(
              itemCount: bookmarks.length,
              itemBuilder: (context, idx) {
                final bm = bookmarks[idx];
                return ListTile(
                  leading: const Icon(Icons.bookmark_border),
                  title: Text(bm.albumTitle, maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  subtitle: Text('${bm.chapterTitle} · ${bm.positionText}',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => store.deleteBookmark(bm.createdAt),
                  ),
                  onTap: () => _jumpTo(context, bm),
                );
              },
            ),
    );
  }

  Future<void> _jumpTo(BuildContext context, BookmarkRecord bm) async {
    final pm = PlaybackManager.instance;
    final router = SourceRouter(
        importedBooks: () => LocalStore.instance.importedBooks);
    // 复用 SourceRouter 拉取章节后定位（与 iOS jumpTo 同口径）
    final album = bm.toAlbum();
    final chapters = await router.chapters(album);
    if (!context.mounted) return;
    if (bm.chapterIdx >= chapters.length) return;
    await pm.playQueue(album: album, chapters: chapters,
        start: bm.chapterIdx, startPosMs: bm.positionMs);
    Navigator.of(context).pop();
  }
}

extension BookmarkRecordX on BookmarkRecord {
  AppAlbum toAlbum() => AppAlbum(
        albumId: albumId,
        title: albumTitle,
        source: source,
      );
}
