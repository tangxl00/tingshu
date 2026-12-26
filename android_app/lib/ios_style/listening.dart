import 'models.dart';

const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 3.5, 4.0];
String speedLabel(double value) =>
    '${value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}×';

int rewindMs(int elapsedMs) {
  if (elapsedMs < 30000) return 0;
  if (elapsedMs < 300000) return 3000;
  if (elapsedMs < 1800000) return 10000;
  if (elapsedMs < 86400000) return 20000;
  return 30000;
}

int resumePoint(int position, int elapsed, bool enabled) =>
    (position - (enabled ? rewindMs(elapsed) : 0)).clamp(0, position).toInt();

List<int> matchChapters(List<AppChapter> chapters, String query) {
  final q = query.trim().toLowerCase();
  final number = int.tryParse(q);
  if (number != null) {
    return [if (number > 0 && number <= chapters.length) number - 1];
  }
  return [
    for (var n = 0; n < chapters.length; n++)
      if (chapters[n].title.toLowerCase().contains(q)) n,
  ];
}

/// 同名异作者和未知作者的条目不合并。音源补回时仍以作品本身定位。
Object editionKey(AppAlbum book) {
  final name = book.title.trim().toLowerCase();
  final author = book.author?.trim().toLowerCase() ?? '';
  return name.isEmpty || ['', '未知', '佚名', '未知作者', '无'].contains(author)
      ? book.key
      : (name, author);
}

List<List<AppAlbum>> editions(Iterable<AppAlbum> albums) {
  final groups = <Object, List<AppAlbum>>{};
  final seen = <String>{};
  for (final book in albums) {
    if (!seen.add(book.key)) continue;
    final key = editionKey(book);
    (groups[key] ??= []).add(book);
  }
  return groups.values.toList();
}
