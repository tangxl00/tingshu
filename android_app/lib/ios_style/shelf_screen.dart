import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'models.dart';
import 'storage.dart';
import 'widgets.dart';
import 'shelf_updates.dart';

class ShelfScreen extends StatefulWidget {
  const ShelfScreen({super.key, this.active = true});

  final bool active;

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> {
  final selected = <String>{};
  bool showUpdates = false;
  bool saving = false;
  bool get selecting => selected.isNotEmpty;

  @override
  void didUpdateWidget(covariant ShelfScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) selected.clear();
  }

  void _finishSelection() => setState(selected.clear);

  void _select(String key) => setState(() {
    if (!selected.add(key)) selected.remove(key);
  });

  void _manage() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) {
        final store = sheet.watch<LocalStore>();
        Widget option(String title, List<String> choices, String key, bool fallback) {
          final control = BookSegments(
            padding: EdgeInsets.zero,
            labels: choices,
            selected: store.flag(key, fallback: fallback) ? 1 : 0,
            onChanged: (index) => store.setOption(key, index == 1),
          );
          final label = Text(title, style: Theme.of(sheet).textTheme.titleMedium);
          if (MediaQuery.textScalerOf(sheet).scale(16) > 22) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [label, const SizedBox(height: 10), control],
            );
          }
          return Row(children: [
            Expanded(flex: 2, child: label),
            Expanded(flex: 3, child: control),
          ]);
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('管理', style: Theme.of(sheet).textTheme.titleLarge),
                const SizedBox(height: 18),
                option('书架排列', const ['列表', '宫格'], 'shelf_grid', true),
                const Divider(height: 28),
                option('书籍排序', const ['时间', '名字'], 'shelf_by_name', false),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _delete(LocalStore store) async {
    if (!selecting || saving) return;
    final keys = Set<String>.of(selected);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('从书架删除 ${keys.length} 本书？'),
        content: const Text('仅移除收藏，保留收听历史。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(dialog).colorScheme.error),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || !widget.active || confirmed != true) return;
    setState(() {
      saving = true;
      selected.clear();
    });
    try {
      final removed = await store.removeFavorites(keys);
      if (!mounted || removed.isEmpty) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('已从书架删除 ${removed.length} 本'),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () async {
              try {
                await store.restoreFavorites(removed);
              } catch (_) {
                _showSaveError();
              }
            },
          ),
        ));
    } catch (_) {
      _showSaveError();
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void _showSaveError() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('书架保存失败，请重试')),
    );
  }

  void _openAlbum(AppAlbum album) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => AlbumScreen(album: album)));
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
              const ListTile(title: Text('本地书籍')),
              Expanded(
                child: sheetContext.watch<LocalStore>().importedBooks.isEmpty
                    ? const EmptyView(icon: Icons.folder_open, title: '暂无本地书籍')
                    : BookGrid(
                        itemCount: store.importedBooks.length,
                        itemBuilder: (_, i) {
                          final book = store.importedBooks[i];
                          return BookTile(
                            album: book.toAlbum(),
                            detail: '${book.chapters.length} 集',
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              _openAlbum(book.toAlbum());
                            },
                            action: IconButton(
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
    final favorites = store.favorites;
    selected.retainAll(favorites.map((book) => book.key).toSet());
    return PopScope<Object?>(
      canPop: !selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && selecting) _finishSelection();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(selecting ? '已选 ${selected.length} 本' : '书架'),
          actions: [
            if (selecting) ...[
              TextButton(onPressed: _finishSelection, child: const Text('取消')),
              TextButton(
                onPressed: () => _delete(store),
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                child: const Text('删除'),
              ),
            ] else ...[
              TextButton(onPressed: _manage, child: const Text('管理')),
              _moreMenu(store),
            ],
          ],
        ),
        body: Column(
          children: [
            if (favorites.isNotEmpty)
              Offstage(
                offstage: !showUpdates || selecting,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: ShelfUpdates(),
                ),
              ),
            Expanded(
              child: IgnorePointer(
                ignoring: saving,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  // 书籍按钮优先赢得点按，只有空白区域才会取消选择。
                  onTap: selecting ? _finishSelection : null,
                  child: _favorites(store, favorites),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _moreMenu(LocalStore store) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      onSelected: (value) {
        if (value == 'updates') setState(() => showUpdates = !showUpdates);
        if (value == 'existing') _showImportedBooks();
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem<String>(
          value: 'updates',
          checked: showUpdates,
          enabled: store.favorites.isNotEmpty,
          child: const Text('收藏追更'),
        ),
        if (store.importedBooks.isNotEmpty)
          const PopupMenuItem(value: 'existing', child: Text('本地书籍')),
      ],
      icon: const Icon(Icons.more_horiz),
    );
  }

  Widget _indicator(bool checked) => IgnorePointer(
    child: DecoratedBox(
      decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
      child: Icon(checked ? Icons.check_circle : Icons.radio_button_unchecked,
          color: Theme.of(context).colorScheme.primary, size: 22),
    ),
  );

  Widget _favorites(LocalStore store, List<FavoriteRecord> favorites) {
    if (favorites.isEmpty) {
      return const EmptyView(
        icon: Icons.menu_book,
        title: '还没有收藏',
        message: '在发现页浏览并收藏书籍',
      );
    }
    final grid = store.flag('shelf_grid', fallback: true);
    final histories = {for (final h in store.histories) h.key: h};
    final items = favorites.toList();
    if (store.flag('shelf_by_name')) {
      items.sort((a, b) {
        final order = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        return order != 0 ? order : b.createdAt.compareTo(a.createdAt);
      });
    }
    Widget item(BuildContext context, int n) {
      final f = items[n];
      final h = histories[f.key];
      final added = store.number('new_${f.key}');
      final caption = h == null ? '未开始' : [h.chapterProgressText, h.progressLabel].join(' · ');
      final checked = selected.contains(f.key);
      void tap() => selecting ? _select(f.key) : _openAlbum(f.toAlbum());
      void hold() => _select(f.key);
      final update = added > 0 ? '新增 $added 集' : null;
      return Semantics(
        key: ValueKey(f.key),
        selected: selecting ? checked : null,
        child: grid
            ? Stack(
                fit: StackFit.expand,
                children: [
                  BookTile(
                    album: f.toAlbum(),
                    label: selecting ? null : update,
                    detail: caption,
                    onTap: tap,
                    onLongPress: hold,
                  ),
                  if (selecting) Positioned(top: 4, right: 4, child: _indicator(checked)),
                ],
              )
            : ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                leading: CoverImage(url: f.coverUrl, size: 56),
                title: Text(f.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(update == null ? caption : '$update · $caption',
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: selecting ? _indicator(checked) : const Icon(Icons.chevron_right),
                onTap: tap,
                onLongPress: hold,
              ),
      );
    }

    if (grid) return BookGrid(itemCount: items.length, itemBuilder: item);
    return ListView.separated(
      itemCount: items.length,
      itemBuilder: item,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 88, endIndent: 16),
    );
  }
}
