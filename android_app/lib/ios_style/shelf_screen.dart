import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'models.dart';
import 'storage.dart';
import 'widgets.dart';
import 'shelf_updates.dart';

class ShelfScreen extends StatefulWidget {
  const ShelfScreen({super.key});

  @override
  State<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends State<ShelfScreen> {
  String? group;
  int sort = 0;
  int state = 0;
  bool managing = false;
  final selected = <String>{};
  static const filters = ['全部', '在听', '待听', '已听完', '追更', '隐藏已听完'];
  static const sorts = ['添加时间', '最近收听', '书名'];

  void _finishManaging() {
    managing = false;
    selected.clear();
  }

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
        _finishManaging();
        group = null;
      });
    }
  }

  void _select(String key) => setState(() {
    managing = true;
    if (!selected.add(key)) selected.remove(key);
  });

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
    return Scaffold(
      appBar: AppBar(
        title: Text(managing ? '已选 ${selected.length} 本' : '书架'),
        actions: [
          if (!managing) ...[
            TextButton(
              onPressed: store.favorites.isEmpty ? null : () => setState(() => managing = true),
              child: const Text('管理'),
            ),
            _moreMenu(store),
          ] else ...[
            TextButton(
              onPressed: selected.isEmpty ? null : () => _organize(store),
              child: const Text('管理'),
            ),
            IconButton(
              tooltip: '取消选择',
              onPressed: () => setState(_finishManaging),
              icon: const Icon(Icons.close),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          if (store.favorites.isNotEmpty)
            Offstage(
              offstage: state != 4 || group != null || managing,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: ShelfUpdates(),
              ),
            ),
          Expanded(child: _favorites(store)),
        ],
      ),
    );
  }

  Future<void> _chooseView(LocalStore store, {required bool sorting}) async {
    final groups = store.favorites
        .map((f) => store.group(f.key))
        .where((name) => name.isNotEmpty)
        .toSet().toList()..sort();
    final options = sorting ? sorts : [...filters, ...groups];
    final selectedIndex = sorting
        ? sort
        : group == null ? state : filters.length + groups.indexOf(group!);
    final index = await showModalBottomSheet<int>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final (n, label) in options.indexed)
              ListTile(
                title: Text(label),
                selected: n == selectedIndex,
                trailing: n == selectedIndex ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(sheet, n),
              ),
          ],
        ),
      ),
    );
    if (!mounted || index == null) return;
    setState(() {
      if (sorting) {
        sort = index;
      } else {
        state = index < filters.length ? index : 0;
        group = index < filters.length ? null : groups[index - filters.length];
      }
    });
  }

  Widget _moreMenu(LocalStore store) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      onSelected: (value) {
        switch (value) {
          case 'filter':
            _chooseView(store, sorting: false);
            break;
          case 'sort':
            _chooseView(store, sorting: true);
            break;
          case 'updates':
            setState(() {
              group = null;
              state = 4;
            });
            break;
          case 'existing':
            _showImportedBooks();
            break;
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'filter', child: Text('分组与筛选')),
        const PopupMenuItem(value: 'sort', child: Text('排序')),
        if (store.favorites.isNotEmpty)
          const PopupMenuItem(value: 'updates', child: Text('收藏追更')),
        if (store.importedBooks.isNotEmpty)
          const PopupMenuItem(value: 'existing', child: Text('本地书籍')),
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
      final checked = selected.contains(f.key);
      void tap() =>
          managing ? _select(f.key) : _openAlbum(f.toAlbum());
      return Dismissible(
        key: ValueKey(f.key),
        direction: !managing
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
        child: BookTile(
          album: f.toAlbum(),
          label: managing
              ? (checked ? '✓ 已选' : '未选')
              : store.pinned(f.key) ? '置顶' : null,
          detail: [caption, if (h != null) h.progressLabel].join(' · '),
          onTap: tap,
          onLongPress: () => _select(f.key),
        ),
      );
    }

    return BookGrid(
      itemCount: items.length,
      itemBuilder: item,
    );
  }
}
