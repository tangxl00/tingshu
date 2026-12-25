import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'models.dart';
import 'chapter_picker.dart';
import 'listening_tools.dart';
import 'recommendation_service.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';
import 'playback_manager.dart';
import 'player_screen.dart';
import 'widgets.dart';

class AlbumScreen extends StatefulWidget {
  const AlbumScreen({super.key, required this.album});

  final AppAlbum album;

  @override
  State<AlbumScreen> createState() => _AlbumScreenState();
}

class _AlbumScreenState extends State<AlbumScreen> {
  List<AppChapter> _chapters = [];
  bool _loading = true;
  String? _error;
  bool _reversed = false;
  bool expanded = false;
  HistoryRecord? _cached;
  int? _resumeArrayPosition;
  int _resumeMs = 0;
  int revision = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool forceRefresh = false}) async {
    final request = ++revision;
    final router = context.read<SourceRouter>();
    if (forceRefresh && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final chapters = await router.chapters(
        widget.album,
        forceRefresh: forceRefresh,
      );
      if (!mounted || request != revision) return;
      setState(() {
        _cached = null;
        if (chapters.isNotEmpty) {
          final store = context.read<LocalStore>();
          if (store.number('new_${widget.album.key}') > 0) {
            store.setOption('new_${widget.album.key}', 0);
          }
          if (store.isFavorite(widget.album.key)) {
            store.setOption('total_${widget.album.key}', chapters.length);
          }
        }
        _resumeArrayPosition = null;
        _chapters = chapters;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || request != revision) return;
      setState(() {
        // v2.2.5：不向用户透出英文 cancelled/DioException 原文。
        final text = e.toString();
        _error =
            text.contains('CancelledError') ||
                text.toLowerCase().contains('cancel')
            ? '章节加载中断，请重新进入重试'
            : '章节加载失败：$e';
        _loading = false;
      });
    }
  }

  Future<void> _play(int n) async {
    final pm = context.read<PlaybackManager>();
    final store = context.read<LocalStore>();
    final h = store.historyFor(widget.album.key);
    final same =
        pm.currentAlbum?.key == widget.album.key &&
        pm.current?.chapterId == _chapters[n].chapterId &&
        pm.current?.title == _chapters[n].title &&
        (pm.isPlaying ||
            h == null ||
            h.locate(_chapters) != n ||
            (h.positionMs - pm.positionMs).abs() < 5000);
    if (same) {
      if (!pm.isPlaying) await pm.resume();
    } else {
      final pos = h != null && h.locate(_chapters) == n
          ? store.resume(
              h.positionMs,
              DateTime.now().millisecondsSinceEpoch - h.updatedAt,
            )
          : 0;
      await pm.playQueue(
        album: widget.album,
        chapters: _chapters,
        start: n,
        startPosMs: pos,
      );
    }
    if (mounted) {
      Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const PlayerScreen()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final history = store.historyFor(widget.album.key);
    if (!identical(_cached, history)) {
      _cached = history;
      final n = history?.locate(_chapters) ?? -1;
      _resumeArrayPosition = n >= 0 ? n : null;
      _resumeMs = history?.positionMs ?? 0;
    }
    final done = store.finished(widget.album.key);
    final listened = done.length;
    final active = context.select<PlaybackManager, int?>(
      (pm) => pm.currentAlbum?.key == widget.album.key
          ? pm.current?.chapterId
          : null,
    );
    // v2.0.10：相关推荐（本地收藏 + 历史，按作者/播音/音源匹配）
    final related = RecommendationService.related(
      album: RecommendationService(
        src: widget.album.source,
        albumId: widget.album.albumId,
        title: widget.album.title,
        author: widget.album.author,
        teller: widget.album.teller,
        playCount: widget.album.playCount,
      ),
      candidates: [
        for (final f in store.favorites)
          RecommendationService(
            src: f.source,
            albumId: f.albumId,
            title: f.title,
            author: f.author,
            teller: f.teller,
          ),
        for (final h in store.histories)
          RecommendationService(
            src: h.source,
            albumId: h.albumId,
            title: h.albumTitle,
          ),
      ],
    );
    final queued = store.queue.any((book) => book.key == widget.album.key);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.album.title),
        actions: [
          IconButton(
            tooltip: queued ? '移出播放队列' : '加入播放队列',
            icon: Icon(queued ? Icons.playlist_add_check : Icons.playlist_add),
            onPressed: () {
              store.enqueue(widget.album, remove: queued);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(queued ? '已移出播放队列' : '已加入播放队列，听完本书后自动接续')),
              );
            },
          ),
          IconButton(
            tooltip: '收藏',
            icon: Icon(
              store.isFavorite(widget.album.key)
                  ? Icons.favorite
                  : Icons.favorite_outline,
            ),
            onPressed: () {
              if (store.isFavorite(widget.album.key)) {
                store.removeFavorite(widget.album.key);
              } else {
                store.addFavorite(widget.album);
              }
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _load(forceRefresh: true),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverList.list(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CoverImage(url: widget.album.coverUrl, size: 90),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.album.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (widget.album.author != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                widget.album.author!,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                            if (widget.album.teller != null) ...[
                              const SizedBox(height: 2),
                              Text(
                                '播音：${widget.album.teller}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Theme.of(
                                  context,
                                ).colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                SourceRegistry.displayName(widget.album.source),
                                style: Theme.of(context).textTheme.labelSmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (_resumeArrayPosition != null &&
                    _resumeArrayPosition! < _chapters.length)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    child: FilledButton.tonalIcon(
                      key: const ValueKey('album_resume_button'),
                      onPressed: () => _play(_resumeArrayPosition!),
                      icon: const Icon(Icons.play_circle_fill),
                      label: Text(
                        '继续收听：${_chapters[_resumeArrayPosition!].title} · 本章 ${formatMs(_resumeMs)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                if (history != null &&
                    _resumeArrayPosition == null &&
                    !_loading &&
                    _error == null)
                  const ListTile(
                    leading: Icon(Icons.info_outline),
                    title: Text('原章节已变更，请从目录重新选择'),
                  ),
                if (_error != null || (!_loading && _chapters.isEmpty))
                  TextButton.icon(
                    icon: const Icon(Icons.swap_horiz),
                    label: const Text('查找其他音源'),
                    onPressed: () => switchEdition(
                      context,
                      widget.album,
                      AppChapter(
                        chapterId: 0,
                        index: 0,
                        title: history?.chapterTitle ?? '',
                      ),
                      (history?.ordinal ?? 1) - 1,
                      history?.positionMs ?? 0,
                    ),
                  ),
                if (widget.album.intro?.isNotEmpty == true)
                  ListTile(
                    onTap: () => setState(() => expanded = !expanded),
                    title: Text(
                      widget.album.intro!,
                      style: Theme.of(context).textTheme.bodyMedium,
                      maxLines: expanded ? null : 3,
                      overflow: expanded ? null : TextOverflow.ellipsis,
                    ),
                    trailing: Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                    ),
                  ),
                const Divider(),
                ListTile(
                  title: Text('目录 · ${_chapters.length} 章'),
                  subtitle: Text('已听完 $listened 章'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '查找章节',
                        icon: const Icon(Icons.search),
                        onPressed: _chapters.isEmpty
                            ? null
                            : () async {
                                final n = await pickChapter(
                                  context,
                                  widget.album.key,
                                  _chapters,
                                  _resumeArrayPosition ?? 0,
                                );
                                if (n != null && mounted) await _play(n);
                              },
                      ),
                      TextButton(
                        key: const ValueKey('album_chapter_order_toggle'),
                        onPressed: () => setState(() => _reversed = !_reversed),
                        child: Text(_reversed ? '倒序' : '正序'),
                      ),
                    ],
                  ),
                ),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ),
              ],
            ),
            if (!_loading && _error == null)
              SliverList.builder(
                itemCount: _chapters.length,
                itemBuilder: (_, i) {
                  final n = _reversed ? _chapters.length - 1 - i : i;
                  final c = _chapters[n];
                  final current = active == null
                      ? n == _resumeArrayPosition
                      : c.chapterId == active;
                  final heard = done.contains('${c.chapterId}');
                  return ListTile(
                    key: ValueKey('album_chapter_row_${c.index}'),
                    selected: current,
                    leading: Text('${n + 1}'),
                    title: Text(
                      c.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: c.durationSec == null
                        ? null
                        : Text(formatDuration(c.durationSec!)),
                    trailing: current
                        ? const Icon(Icons.volume_up)
                        : heard
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => _play(n),
                    onLongPress: () async {
                      final range = await showModalBottomSheet<bool>(
                        context: context,
                        builder: (ctx) => SafeArea(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ListTile(
                                title: Text(heard ? '本章标为未听' : '本章标为已听'),
                                onTap: () => Navigator.pop(ctx, false),
                              ),
                              ListTile(
                                title: Text('第 1 至 ${n + 1} 章标为已听'),
                                onTap: () => Navigator.pop(ctx, true),
                              ),
                            ],
                          ),
                        ),
                      );
                      if (range != null) {
                        await store.mark(
                          widget.album.key,
                          range
                              ? _chapters.take(n + 1).map((e) => e.chapterId)
                              : [c.chapterId],
                          range || !heard,
                        );
                      }
                    },
                  );
                },
              ),
            SliverList.list(
              children: [
                // v2.0.10：相关推荐（本地匹配，与 iOS 对等）
                if (related.isNotEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Text(
                      '相关推荐',
                      style: TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                  for (final r in related)
                    ListTile(
                      leading: const Icon(Icons.book_outlined),
                      title: Text(
                        r.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: r.author == null
                          ? null
                          : Text(
                              r.author!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AlbumScreen(album: r.toAlbum()),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
