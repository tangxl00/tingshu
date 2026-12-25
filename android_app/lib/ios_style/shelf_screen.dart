import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'import_organizer.dart';
import 'models.dart';
import 'playback_manager.dart';

import 'storage.dart';
import 'widgets.dart';

class ShelfScreen extends StatefulWidget {
  const ShelfScreen({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> {
  int _tab = 0;
  String? group;
  int sort = 0;
  int state = 0;
  final selected = <String>{};
  Future<void> _organize(LocalStore store) async {
    var name = '';
    final groups = store.favorites
        .map((f) => store.group(f.key))
        .where((g) => g.isNotEmpty)
        .toSet();
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('管理 ${selected.length} 本书'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                maxLength: 16,
                decoration: const InputDecoration(hintText: '新建分组'),
                onChanged: (v) => name = v.trim(),
              ),
              Wrap(
                spacing: 6,
                children: [
                  for (final g in groups)
                    ActionChip(
                      label: Text(g),
                      onPressed: () => Navigator.pop(ctx, 'g$g'),
                    ),
                ],
              ),
              ListTile(
                title: const Text('移出分组'),
                onTap: () => Navigator.pop(ctx, 'g'),
              ),
              ListTile(
                title: const Text('置顶'),
                onTap: () => Navigator.pop(ctx, 'pin'),
              ),
              ListTile(
                title: const Text('取消置顶'),
                onTap: () => Navigator.pop(ctx, 'unpin'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              if (name.isNotEmpty) Navigator.pop(ctx, 'g$name');
            },
            child: const Text('新建并移入'),
          ),
        ],
      ),
    );
    if (choice == null) return;
    for (final k in selected.toList()) {
      if (choice.startsWith('g')) {
        await store.setOption('group_$k', choice.substring(1));
      } else {
        await store.setOption('pin_$k', choice == 'pin');
      }
    }
    if (mounted) {
      setState(() {
        selected.clear();
        group = null;
      });
    }
  }

  void _select(String key) => setState(() {
    if (!selected.add(key)) selected.remove(key);
  });

  final TextEditingController _importController = TextEditingController();

  @override
  void dispose() {
    _importController.dispose();
    super.dispose();
  }

  void _openAlbum(AppAlbum album) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => AlbumScreen(album: album)));
  }

  Future<void> _resumeHistory(HistoryRecord history) async {
    try {
      final ok = await context.read<PlaybackManager>().openHistory(history);
      if (!mounted) return;
      if (ok) {
        widget.onOpenPlayer();
      } else {
        _openAlbum(history.toAlbum());
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('恢复播放失败：$e')));
    }
  }

  Future<void> _pickLocalFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.audio,
      );
      if (!mounted || result == null || result.files.isEmpty) return;
      final files = result.files
          .where((f) => f.path != null && f.path!.isNotEmpty)
          .toList();
      if (files.isEmpty) return;
      final names = files.map((f) => f.name).toList();
      final sorted = names.asMap().entries.toList()
        ..sort((a, b) => naturalCompare(a.value, b.value));
      final title = suggestBookTitle(sorted.map((e) => e.value).toList());
      final links = sorted
          .map((e) => (uri: files[e.key].path!, title: chapterTitle(e.value)))
          .toList();
      await context.read<LocalStore>().importLinks(title, links);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已导入《$title》（${links.length} 集）')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('导入失败：$e')));
    }
  }

  Future<void> _parseOnlineImport() async {
    final result = parseDirectLinks(_importController.text);
    if (result.badLines.isNotEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已拒绝非 https 链接：${result.badLines.first}')),
      );
      return;
    }
    if (result.links.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('未解析到有效链接')));
      return;
    }
    final title = suggestBookTitle(
      result.links.map((l) => l.title ?? l.url).toList(),
    );
    await context.read<LocalStore>().importLinks(
      title,
      result.links
          .map((l) => (uri: l.url, title: l.title ?? chapterTitle(l.url)))
          .toList(),
    );
    _importController.clear();
    if (!mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已导入《$title》（${result.links.length} 条）')),
    );
  }

  void _showOnlineImport() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('在线导入', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text(
              '一行一条 https 直链（可多行）。也支持一条 .m3u8 播放列表链接。仅接受 https；不支持网盘分享页。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _importController,
              maxLines: 6,
              decoration: const InputDecoration(
                hintText: 'https://example.com/01.mp3',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: _parseOnlineImport,
                  child: const Text('解析'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showImportedBooks() {
    final store = context.read<LocalStore>();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(sheetContext).size.height * 0.65,
          child: Column(
            children: [
              const ListTile(title: Text('导入书籍')),
              Expanded(
                child: store.importedBooks.isEmpty
                    ? const EmptyView(icon: Icons.folder_open, title: '暂无导入书籍')
                    : ListView.builder(
                        itemCount: store.importedBooks.length,
                        itemBuilder: (_, i) {
                          final book = store.importedBooks[i];
                          return ListTile(
                            title: Text(book.title),
                            subtitle: Text('${book.chapters.length} 集'),
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              _openAlbum(book.toAlbum());
                            },
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () =>
                                  store.deleteImportedBook(book.id),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    return Scaffold(
      appBar: AppBar(
        title: Text(selected.isEmpty ? '书架' : '已选 ${selected.length} 本'),
        actions: [
          if (selected.isEmpty) ...[
            IconButton(
              tooltip: '导入书籍',
              onPressed: () => showModalBottomSheet(
                context: context,
                builder: (ctx) => SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        title: const Text('本地导入'),
                        onTap: () {
                          Navigator.pop(ctx);
                          _pickLocalFiles();
                        },
                      ),
                      ListTile(
                        title: const Text('在线导入'),
                        onTap: () {
                          Navigator.pop(ctx);
                          _showOnlineImport();
                        },
                      ),
                    ],
                  ),
                ),
              ),
              icon: const Icon(Icons.add),
            ),
            _moreMenu(),
          ] else ...[
            TextButton(
              onPressed: () => _organize(store),
              child: const Text('管理'),
            ),
            IconButton(
              tooltip: '取消选择',
              onPressed: () => setState(selected.clear),
              icon: const Icon(Icons.close),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          // v2.0.1 · 需求 4：书架布局对齐 iOS——分段控件与「更多」菜单同一行，
          // 纵向 padding 8（iOS .padding(.vertical, 8) 口径）。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<int>(
                    segments: [
                      ButtonSegment(
                        value: 0,
                        label: Text('收藏 (${store.favorites.length})'),
                      ),
                      ButtonSegment(
                        value: 1,
                        label: Text('历史 (${store.histories.length})'),
                      ),
                    ],
                    selected: {_tab},
                    onSelectionChanged: (s) => setState(() {
                      _tab = s.first;
                      selected.clear();
                    }),
                  ),
                ),
                if (_tab == 0)
                  PopupMenuButton<int>(
                    tooltip: '排序',
                    icon: const Icon(Icons.sort),
                    initialValue: sort,
                    onSelected: (v) => setState(() => sort = v),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 0, child: Text('最近收藏')),
                      PopupMenuItem(value: 1, child: Text('最近收听')),
                      PopupMenuItem(value: 2, child: Text('书名')),
                    ],
                  ),
              ],
            ),
          ),
          if (_tab == 0 && store.favorites.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(left: 16, bottom: 8),
              child: Row(
                children: [
                  for (final pair in [
                    '全部',
                    '在听',
                    '待听',
                    '已听完',
                    '追更',
                    '隐藏已听完',
                  ].indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(pair.$2),
                        selected: state == pair.$1 && group == null,
                        onSelected: (_) => setState(() {
                          state = pair.$1;
                          group = null;
                        }),
                      ),
                    ),
                  for (final g
                      in store.favorites
                          .map((f) => store.group(f.key))
                          .where((v) => v.isNotEmpty)
                          .toSet())
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(g),
                        selected: group == g,
                        onSelected: (_) => setState(() {
                          group = g;
                          state = 0;
                        }),
                      ),
                    ),
                ],
              ),
            ),
          Expanded(child: _tab == 0 ? _favorites(store) : _histories(store)),
        ],
      ),
    );
  }

  /// v2.0.1 · 需求 4：原 AppBar actions 的「更多」菜单迁到分段控件同一行，
  /// 与 iOS ShelfScreen 的 Picker + ellipsis.circle 布局对齐。
  Widget _moreMenu() {
    return PopupMenuButton<String>(
      onSelected: (value) {
        switch (value) {
          case 'list':
            context.read<LocalStore>().setOption('shelf_grid', false);
            break;
          case 'grid':
            context.read<LocalStore>().setOption('shelf_grid', true);
            break;
          case 'local':
            _pickLocalFiles();
            break;
          case 'online':
            _showOnlineImport();
            break;
          case 'imported':
            _showImportedBooks();
            break;
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'list', child: Text('列表')),
        const PopupMenuItem(value: 'grid', child: Text('九宫格')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'local', child: Text('本地导入')),
        const PopupMenuItem(value: 'online', child: Text('在线导入')),
        const PopupMenuItem(value: 'imported', child: Text('导入书籍')),
      ],
      icon: const Icon(Icons.more_horiz),
    );
  }

  Widget _favorites(LocalStore store) {
    if (store.favorites.isEmpty) {
      return const EmptyView(
        icon: Icons.menu_book,
        title: '还没有收藏',
        message: '在发现页浏览并收藏书籍',
      );
    }
    final histories = {for (final h in store.histories) h.key: h};
    final items =
        store.favorites.where((f) {
          final h = histories[f.key];
          if (group != null) return store.group(f.key) == group;
          final complete =
              h != null &&
              (h.total ?? 0) > 0 &&
              store.finished(f.key).length >= h.total!;
          return switch (state) {
            1 => h != null && !complete,
            2 => h == null,
            3 => complete,
            4 => store.number("new_${f.key}") > 0,
            5 => !complete,
            _ => true,
          };
        }).toList()..sort((x, y) {
          if (store.pinned(x.key) != store.pinned(y.key)) {
            return store.pinned(x.key) ? -1 : 1;
          }
          if (sort == 1) {
            return (histories[y.key]?.updatedAt ?? 0).compareTo(
              histories[x.key]?.updatedAt ?? 0,
            );
          }
          if (sort == 2) return x.title.compareTo(y.title);
          return y.createdAt.compareTo(x.createdAt);
        });
    if (items.isEmpty) return const Center(child: Text('此分组暂无书籍'));
    Widget item(BuildContext context, int n) {
      final f = items[n];
      final h = histories[f.key];
      final added = store.number('new_${f.key}');
      final caption = added > 0
          ? '新增 $added 集'
          : h?.chapterProgressText ?? '未开始';
      final title = Text(
        '${store.pinned(f.key) ? "置顶 · " : ""}${f.title}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      );
      final checked = selected.contains(f.key);
      void tap() =>
          selected.isNotEmpty ? _select(f.key) : _openAlbum(f.toAlbum());
      if (store.grid) {
        return Material(
          color: checked
              ? Theme.of(context).colorScheme.primaryContainer
              : Colors.transparent,
          child: InkWell(
            onLongPress: () => _select(f.key),
            onTap: tap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (_, b) => Center(
                      child: CoverImage(
                        url: f.coverUrl,
                        size: b.biggest.shortestSide,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                title,
                Text(
                  caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
        );
      }
      return Dismissible(
        key: ValueKey(f.key),
        direction: selected.isEmpty
            ? DismissDirection.endToStart
            : DismissDirection.none,
        background: Container(
          color: Theme.of(context).colorScheme.errorContainer,
          alignment: Alignment.centerRight,
          child: const Icon(Icons.delete_outline),
        ),
        onDismissed: (_) {
          store.removeFavorite(f.key);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('已移除《${f.title}》'),
              action: SnackBarAction(
                label: '撤销',
                onPressed: () => store.addFavorite(f.toAlbum()),
              ),
            ),
          );
        },
        child: ListTile(
          selected: checked,
          leading: CoverImage(url: f.coverUrl, size: 56),
          title: title,
          onTap: tap,
          onLongPress: () => _select(f.key),
          trailing: selected.isNotEmpty
              ? Icon(checked ? Icons.check_circle : Icons.circle_outlined)
              : null,
          subtitle: Text(
            [
              if (f.author?.isNotEmpty == true) f.author!,
              caption,
              if (h != null) h.progressLabel,
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
    }

    if (!store.grid) {
      return ListView.builder(itemCount: items.length, itemBuilder: item);
    }
    return GridView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 138,
        mainAxisExtent: 138 + MediaQuery.textScalerOf(context).scale(46),
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
      ),
      itemCount: items.length,
      itemBuilder: item,
    );
  }

  Widget _histories(LocalStore store) {
    if (store.histories.isEmpty) {
      return const EmptyView(
        icon: Icons.history,
        title: '暂无播放历史',
        message: '开始收听吧',
      );
    }
    return Column(
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () {
              showDialog<void>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('清空播放历史'),
                  content: Text(
                    '将删除全部 ${store.histories.length} 条播放记录，且无法恢复。确定吗？',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      child: const Text('取消'),
                    ),
                    TextButton(
                      onPressed: () {
                        store.clearHistories();
                        Navigator.of(dialogContext).pop();
                      },
                      child: const Text('清空'),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: store.histories.length,
            itemBuilder: (context, i) {
              final h = store.histories[i];
              return Dismissible(
                key: ValueKey('${h.key}-${h.updatedAt}'),
                background: Container(color: Colors.red),
                onDismissed: (_) => store.deleteHistory(h.key),
                // v2.0.1 · 需求 4：对齐 iOS HistoryRow——封面 60 + 标题 / 章节 / 进度三行。
                child: ListTile(
                  leading: CoverImage(url: h.coverUrl, size: 60),
                  title: Text(
                    h.albumTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        h.chapterTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                      Text(
                        '${h.chapterProgressText} · ${h.progressLabel}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ],
                  ),
                  onTap: () => _resumeHistory(h),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
