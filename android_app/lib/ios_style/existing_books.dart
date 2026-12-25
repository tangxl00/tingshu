import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'storage.dart';
import 'widgets.dart';

/// 仅供已存在的本地书籍使用，不提供导入操作。
void showExistingBooks(BuildContext context) {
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
                            Navigator.of(context).push(MaterialPageRoute<void>(
                              builder: (_) => AlbumScreen(album: book.toAlbum()),
                            ));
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
