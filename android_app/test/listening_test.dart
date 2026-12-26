import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/listening.dart';
import 'package:tingyou/ios_style/history_screen.dart';
import 'package:tingyou/ios_style/library_sync.dart';
import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/storage.dart';
import 'package:tingyou/ios_style/chapter_picker.dart';
import 'package:tingyou/ios_style/shelf_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final chapters = List.generate(
    2500,
    (i) => AppChapter(chapterId: i + 20, index: i, title: '章节 ${i + 1}'),
  );
  final record = HistoryRecord(
    source: 'a',
    albumId: 10,
    albumTitle: '书',
    chapterId: 21,
    chapterIdx: 1,
    chapterTitle: '章节 2',
    ordinal: 2,
    total: 2500,
    completedCount: 0,
    positionMs: 45000,
    durationMs: 60000,
    updatedAt: 1,
  );
  final store = LocalStore.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await store.load();
  });
  test('保留完整倍速与回退边界', () {
    expect(
      [
        for (final v in [0.75, 1.0, 1.25, 1.5, 1.75, 4.0]) speedLabel(v),
      ],
      ['0.75×', '1×', '1.25×', '1.5×', '1.75×', '4×'],
    );
    expect(
      [
        for (final sec in [29, 30, 300, 1800, 86400]) rewindMs(sec * 1000),
      ],
      [0, 3000, 10000, 20000, 30000],
    );
    expect(resumePoint(1000, 35000, true), 0);
    expect(resumePoint(1000, 35000, false), 1000);
  });
  test('目录变化后按唯一标识恢复，缺失和歧义不得串章', () {
    expect(record.locate(chapters.reversed.toList()), 2498);
    expect(record.locate(chapters.skip(2).toList()), -1);
    expect(record.locate([chapters[1], chapters[1]]), -1);
    expect(
      record.locate([const AppChapter(chapterId: 21, index: 1, title: '已替换')]),
      -1,
    );
    final old = HistoryRecord.fromJson(
      record.toJson()
        ..remove('chapterId')
        ..remove('ordinal'),
    );
    expect(old.locate(chapters), 1);
    expect(old.locate([chapters[0]]), -1);
    expect(record.percent, 75);
    expect(record.progressLabel, '已听完 0/2500 章');
  });
  test('书签与已听独立持久化，清空历史保留书签', () async {
    await store.upsertHistory(record);
    await store.mark(record.key, [21], true);
    await store.toggleMark(record);
    await store.setOption('rate_a:10', 1.25);
    await store.load();
    expect(store.speedFor('a:10'), 1.25);
    expect(store.speedFor('b:10'), 1);
    expect(store.finished('a:10'), {'21'});
    expect(store.finished('b:10'), isEmpty);
    await store.clearHistories();
    expect(store.finished('a:10'), isEmpty);
    expect(store.bookmarks('a:10').single.positionMs, 45000);
    await store.toggleMark(record);
    expect(store.bookmarks(record.key), isEmpty);
  });
  test('清空历史后仅保留书架续听，同 ID 不同音源独立，重新播放才再次显示', () async {
    final other = HistoryRecord.fromJson({...record.toJson(), 'source': 'b'});
    final revision = store.historyRevision;
    await store.addFavorite(record.toAlbum());
    for (final book in [record, other]) {
      await store.upsertHistory(book);
      await store.mark(book.key, [20], true);
      await store.toggleMark(book);
    }
    await store.setOption('rate_${record.key}', 1.5);
    await store.setSkipIntro(record.key, 10);
    await store.clearHistories();
    await store.load();
    expect(store.histories, isEmpty);
    final saved = store.historyFor(record.key)!;
    expect(saved.locate(chapters), 1);
    expect(saved.positionMs, record.positionMs);
    expect(saved.durationMs, record.durationMs);
    expect(saved.updatedAt, record.updatedAt);
    expect(saved.progressLabel, '已听完 1/2500 章');
    expect(store.finished(record.key), {'20'});
    expect(store.historyFor(other.key), isNull);
    expect(store.finished(other.key), isEmpty);
    expect(store.bookmarks(record.key).single.positionMs, 45000);
    expect(store.bookmarks(other.key).single.positionMs, 45000);
    expect(store.speedFor(record.key), 1.5);
    expect(store.skipIntro(record.key), 10);

    // 后台或暂停写回的是清空之前的会话。
    final tick = HistoryRecord.fromJson({
      ...record.toJson(),
      'positionMs': 51000,
    });
    await store.upsertHistory(tick, playbackRevision: revision);
    await store.upsertHistory(other, playbackRevision: revision);
    await store.mark(record.key, [21], true);
    await store.load();
    expect(store.histories, isEmpty);
    expect(store.historyFor(other.key), isNull);
    expect(store.historyFor(record.key)!.positionMs, 51000);
    expect(store.historyFor(record.key)!.completedCount, 2);

    await store.upsertHistory(tick, playbackRevision: store.historyRevision);
    await store.load();
    expect(store.histories.single.key, record.key);
    expect(store.playbackRecords, hasLength(1));
  });
  test('清空后导出再合并备份，进度保留且不恢复已清空的历史', () async {
    await store.addFavorite(record.toAlbum());
    await store.upsertHistory(record);
    final oldBackup = LibraryBackup.export(store);
    await store.clearHistories();
    final cleared = LibraryBackup.export(store);
    SharedPreferences.setMockInitialValues({});
    await store.load();
    await LibraryBackup.merge(store, oldBackup);
    expect(store.histories.single.key, record.key);
    await LibraryBackup.merge(store, cleared);
    await LibraryBackup.merge(store, oldBackup);
    await store.load();
    expect(store.histories, isEmpty);
    expect(store.historyFor(record.key)?.positionMs, record.positionMs);
    expect(store.favorites.single.key, record.key);
  });
  test('版本按明确书名作者聚合，未知作者分开，音源内去重', () {
    AppAlbum book(int id, String? author) =>
        AppAlbum(albumId: id, title: '海', source: 's', author: author);
    expect(
      editions([
        book(1, '甲'),
        book(2, '甲'),
        book(3, '乙'),
        book(4, null),
        book(5, null),
        book(1, '甲'),
      ]).map((list) => list.length),
      [2, 1, 1, 1],
    );
  });
  test('按章号搜索和标题搜索的结果使用原始队列下标', () {
    expect(matchChapters(chapters, '2500'), [2499]);
    expect(matchChapters(chapters, '2501'), isEmpty);
    expect(matchChapters(chapters, '章节 2456'), [2455]);
  });
  Widget app(Widget child) => ChangeNotifierProvider.value(
    value: store,
    child: MaterialApp(home: Scaffold(body: child)),
  );
  testWidgets('确认清空后历史页为空，重载书架仍显示原来章节和时间', (tester) async {
    await store.addFavorite(record.toAlbum());
    await store.upsertHistory(record);
    await tester.pumpWidget(app(HistoryScreen(onOpenPlayer: () {})));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.textContaining('书架内书籍的播放进度'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '清空').last);
    await tester.pumpAndSettle();
    expect(find.text('暂无播放历史'), findsOneWidget);
    expect(find.text('书'), findsNothing);
    await store.load();
    await tester.pumpWidget(app(const ShelfScreen()));
    await tester.pumpAndSettle();
    expect(find.textContaining('第2章 00:45'), findsOneWidget);
    expect(find.text('未开始'), findsNothing);
  });
  testWidgets('长目录查找与标记不影响前面的章节', (tester) async {
    await tester.pumpWidget(
      app(ChapterPicker(book: record.key, list: chapters, index: 127)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('章节 128'), findsOneWidget);
    await tester.tap(find.text('151-200'));
    await tester.pumpAndSettle();
    expect(find.text('章节 151'), findsOneWidget);
    await tester.tap(find.byTooltip('标为已听').first);
    await tester.pumpAndSettle();
    expect(store.finished(record.key), {'170'});
    await tester.tap(find.text('定位'));
    await tester.pumpAndSettle();
    expect(find.text('章节 128'), findsOneWidget);
    await tester.tap(find.text('正序'));
    await tester.pumpAndSettle();
    expect(find.text('章节 2500'), findsOneWidget);
    expect(find.text('2451-2500').hitTestable(), findsOneWidget);
  });
  testWidgets('窄屏书架网格不溢出且可以选择书籍', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await store.addFavorite(record.toAlbum());
    await store.upsertHistory(record);
    await store.setOption('shelf_grid', true);
    await tester.pumpWidget(app(const ShelfScreen()));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('书'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 本'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
