import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/discover_screen.dart';
import 'package:tingyou/ios_style/hot_screen.dart';
import 'package:tingyou/ios_style/mine_screen.dart';
import 'package:tingyou/ios_style/history_screen.dart';
import 'package:tingyou/ios_style/widgets.dart';
import 'package:tingyou/ios_style/chapter_picker.dart';
import 'package:tingyou/ios_style/chapter_ranges.dart';
import 'package:tingyou/ios_style/album_screen.dart';
import 'package:tingyou/ios_style/audio_cache.dart';
import 'package:tingyou/ios_style/shelf_updates.dart';
import 'package:tingyou/ios_style/library_sync.dart';
import 'package:tingyou/ios_style/listening_tools.dart';
import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/playback_manager.dart';
import 'package:tingyou/ios_style/shelf_screen.dart';
import 'package:tingyou/ios_style/source_registry.dart';
import 'package:tingyou/ios_style/source_router.dart';
import 'package:tingyou/ios_style/storage.dart';

class StubRouter implements SourceRouter {
  final pending = <String, Completer<AggregateOutcome>>{};
  List<String> searchTargets = [];
  final categories = <String>[];
  final requests = <int>[];
  List<AppChapter> directory = [];
  bool failSecond = false;
  bool refreshed = true;

  @override
  Future<List<AppChapter>> chapters(AppAlbum album, {bool forceRefresh = false}) async {
    refreshed = refreshed && forceRefresh;
    requests.add(album.albumId);
    if (failSecond && album.albumId == 2) throw TimeoutException('offline');
    return directory;
  }

  List<AppAlbum> books = [];
  @override
  Future<AggregateOutcome> aggregateSearch(
    String keyword,
    List<String> sources, {
    void Function(AggregateOutcome partial)? onPartial,
  }) {
    searchTargets = sources;
    return (pending[keyword] = Completer<AggregateOutcome>()).future;
  }
  @override
  Future<({List<AppAlbum> items, bool hasMore})> discoverCategory(
    String source,
    String categoryId, {
    int page = 1,
  }) async {
    categories.add(categoryId);
    return (items: books, hasMore: false);
  }
  @override
  Future<List<AppAlbum>> search(String source, String keyword) async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class IdlePlayer extends ChangeNotifier implements PlaybackManager {
  @override
  AppAlbum? get currentAlbum => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LocalStore.instance;
  final a = const AppAlbum(source: 'bili', albumId: 1, title: '甲卷');
  final b = const AppAlbum(source: 'bili', albumId: 2, title: '乙卷');
  final h = HistoryRecord(
    source: 'bili',
    albumId: 1,
    albumTitle: '甲卷',
    chapterIdx: 0,
    chapterId: 7,
    chapterTitle: '开篇',
    positionMs: 5100,
    durationMs: 70000,
    updatedAt: 100,
  );
  late StubRouter router;
  Future<void> reset() async {
    SharedPreferences.setMockInitialValues({});
    await store.load();
    router = StubRouter();
  }

  setUp(reset);
  test('iOS 备份章号起点不同时仅匹配唯一标题，已有 ID 不回退', () async {
    const chapters = [
      AppChapter(chapterId: 71, index: 1, title: '开篇'),
      AppChapter(chapterId: 72, index: 2, title: '夜雨'),
    ];
    final cross = h.toJson()..remove('chapterId');
    await LibraryBackup.merge(
      store,
      jsonEncode({
        'version': 1,
        'favorites': [],
        'histories': [cross],
        'books': [],
      }),
    );
    final restored = store.historyFor(a.key)!;
    expect(restored.locate(chapters), 0);
    await expectLater(
      LibraryBackup.merge(
        store,
        jsonEncode({
          'version': 1,
          'favorites': [],
          'histories': [cross..remove('albumId')],
          'books': [],
        }),
      ),
      throwsFormatException,
    );
    expect(store.histories.length, 1);
    expect(restored.locate([chapters.first, chapters.first]), -1);
    expect(h.locate(chapters), -1);
  });
  test('睡眠定时支持跨午夜与长时间倒计时', () {
    final now = DateTime(2026, 12, 31, 23, 55);
    expect(SleepConfig.nextClockTime(now, 0, 10), DateTime(2027, 1, 1, 0, 10));
    expect(
      SleepConfig.nextClockTime(now, 23, 57),
      DateTime(2026, 12, 31, 23, 57),
    );
    expect(const SleepConfig(mode: SleepMode.minutes90).minutes, 90);
    expect(const SleepConfig(mode: SleepMode.minutes5).minutes, 5);
  });
  Widget view(Widget screen) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: store),
      Provider<SourceRouter>.value(value: router),
    ],
    child: MaterialApp(home: screen),
  );
  test('备份跨设备合并保留较新的历史，不重复书签和分组', () async {
    await store.addFavorite(a);
    await store.upsertHistory(h);
    await store.toggleMark(h);
    await store.mark(a.key, [7], true);
    await store.setOption('group_bili:1', '历史');
    await store.setOption('rate_bili:1', 1.25);
    await store.setOption('test_secret', 'hidden');
    await store.addFavorite(a.copyWith(source: 'import'));
    final json = LibraryBackup.export(store);
    expect(json, isNot(contains('hidden')));
    expect(json, isNot(contains('import')));
    await reset();
    await store.upsertHistory(
      HistoryRecord.fromJson({
        ...h.toJson(),
        'updatedAt': 200,
        'positionMs': 5500,
      }),
    );
    await LibraryBackup.merge(store, json);
    await LibraryBackup.merge(store, json);
    await store.load();
    expect(store.bookmarks(a.key).length, 1);
    expect(store.historyFor(a.key)?.positionMs, 5500);
    expect(store.group(a.key), '历史');
    expect(store.speedFor(a.key), 1.25);
    expect(store.finished(a.key), {'7'});
    expect(store.favorites.single.key, a.key);
    final invalid = jsonDecode(json);
    invalid['books'][0]['rate'] = -1;
    await expectLater(
      LibraryBackup.merge(store, jsonEncode(invalid)),
      throwsFormatException,
    );
    expect(store.speedFor(a.key), 1.25);
  });
  test('无效的跨端时间点不会覆盖本地历史', () async {
    await store.upsertHistory(h);
    for (final pos in [-1, 9223372036854775807]) {
      final backup = jsonEncode({
        'version': 1,
        'favorites': [],
        'histories': [
          {...h.toJson(), 'positionMs': pos, 'updatedAt': 201},
        ],
        'books': [],
      });
      await expectLater(LibraryBackup.merge(store, backup), throwsFormatException);
      expect(store.historyFor(a.key)?.positionMs, h.positionMs);
    }
  });
  test('WebDAV 限制 HTTPS 和固定文件名', () {
    expect(
      davFile('https://example.org/dav/books/').path,
      '/dav/books/tingshu-v1.json',
    );
    expect(() => davFile('http://example.org/dav/'), throwsFormatException);
    expect(
      () => davFile('https://user:pass@example.org/dav/'),
      throwsFormatException,
    );
  });
  test('换源匹配优先章名，队列去重和删除', () async {
    final list = [
      const AppChapter(chapterId: 1, index: 0, title: '第1章 开篇'),
      const AppChapter(chapterId: 2, index: 1, title: '第2章 夜雨'),
    ];
    expect(closestChapter(list, '第5章 夜雨', 0), 1);
    expect(closestChapter(list, '无对应章节', 100), 1);
    expect(closestChapter([], '', 3), -1);
    await store.enqueue(a);
    await store.enqueue(b);
    await store.enqueue(a);
    expect(store.queue.map((x) => x.key), [b.key, a.key]);
    await store.enqueue(b, remove: true);
    expect(store.queue.single.key, a.key);
  });
  test('原首页和书架回到书架，热榜可以设为新启动页', () async {
    for (final entry in [0, 1, 0, 3].indexed) {
      await store.setOption('start_tab', entry.$1);
      expect(store.startup, entry.$2);
    }
    await store.setOption('start_tab_v2', 2);
    expect(store.startup, 2);
  });
  test('分段临界、尾组、倒序与超长目录使用原始下标', () {
    for (final n in [0, 50, 99, 100]) {
      expect(ChapterRanges.enabled(n), isFalse);
      expect(ChapterRanges.indices(n, 0), List.generate(n, (i) => i));
    }
    for (final n in [101, 150, 151, 167, 2500, 2501]) {
      expect(ChapterRanges.enabled(n), isTrue);
      final groups = List.generate(ChapterRanges.count(n), (i) => i);
      final all = groups.expand((i) => ChapterRanges.indices(n, i));
      expect(all, List.generate(n, (i) => i));
      for (final group in groups) {
        final rows = ChapterRanges.indices(n, group, reversed: true);
        expect(rows.length, inInclusiveRange(1, 50));
        expect(ChapterRanges.groupOf(n, rows.first), group);
        expect(ChapterRanges.groupOf(n, rows.last), group);
        expect(rows.first, greaterThanOrEqualTo(rows.last));
      }
    }
    expect(ChapterRanges.label(101, 2), '101-101');
    expect(ChapterRanges.label(167, 3), '151-167');
  });

  test('启动追更忽略旧开关，按书限五章、跳过付费和导入，不阻塞其余音源', () async {
    await store.addFavorite(a);
    await store.addFavorite(b);
    await store.addFavorite(const AppAlbum(source: 'import', albumId: 3, title: '本地'));
    await store.addFavorite(const AppAlbum(source: 'bili', albumId: 4, title: '无基线'));
    await store.addFavorite(const AppAlbum(source: 'bili', albumId: 5, title: '续集', chapterCount: 2));
    await store.upsertHistory(h);
    await store.setOption('auto_updates', false);
    await store.setOption('wifi_only', true);
    await store.setOption('cache_updates', false);
    await store.setOption('checked_at', DateTime.now().millisecondsSinceEpoch);
    await store.setOption('total_${a.key}', 2);
    await store.setOption('new_${a.key}', 1);
    router.failSecond = true;
    router.directory = List.generate(10, (i) => AppChapter(
      index: i, chapterId: i + 5, title: '章节$i', paid: i == 3,
    ));
    final downloads = <int, List<int>>{};
    final updates = ShelfUpdates(store, router, download: (album, chapter) async {
      downloads.putIfAbsent(album.albumId, () => []).add(chapter.index);
    });
    await updates.run();
    expect(router.refreshed, isTrue);
    expect(router.requests, unorderedEquals([1, 2, 4, 5]));
    expect(router.requests.first, a.albumId);
    expect(downloads.keys.first, a.albumId);
    expect(downloads, {1: [2, 4, 5, 6, 7], 5: [2, 4, 5, 6, 7]});
    expect(store.number('new_${a.key}'), 9);
    expect(store.number('total_bili:4'), 10);
    expect(store.number('new_bili:4'), 0);
    downloads.clear();
    await updates.run();
    expect(downloads, isEmpty);
    expect(store.number('new_${a.key}'), 9);
  });

  testWidgets('书籍详情无右上角操作和章节搜索，可选分段和倒序', (t) async {
    router.directory = List.generate(167, (i) => AppChapter(
      index: i, chapterId: i + 50, title: '章节 ${i + 1}',
    ));
    await t.pumpWidget(view(ChangeNotifierProvider<PlaybackManager>.value(
      value: IdlePlayer(), child: AlbumScreen(album: a),
    )));
    await t.pumpAndSettle();
    expect(t.widget<AppBar>(find.byType(AppBar)).actions, isNull);
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('查找章节'), findsNothing);
    expect(find.text('章节 1'), findsOneWidget);
    await t.tap(find.text('101-150'));
    await t.pumpAndSettle();
    expect(find.text('章节 101'), findsOneWidget);
    expect(find.text('章节 1'), findsNothing);
    await t.tap(find.text('正序'));
    await t.pumpAndSettle();
    expect(find.text('章节 167'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('100 章不分段，101 章可点尾组并返回原始下标', (t) async {
    final list = List.generate(101, (n) => AppChapter(chapterId: n, index: n, title: '章节$n'));
    int? selected;
    await t.pumpWidget(view(Scaffold(body: Builder(builder: (context) => Column(children: [
      for (final total in [100, 101])
        TextButton(
          onPressed: () async { selected = await pickChapter(context, a.key, list.take(total).toList(), 0); },
          child: Text('目录$total'),
        ),
    ])))));
    await t.tap(find.text('目录100'));
    await t.pumpAndSettle();
    expect(find.byType(ChapterRangeBar), findsNothing);
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
    await t.tap(find.text('目录101'));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await t.tap(find.text('101-101'));
    await t.pumpAndSettle();
    await t.tap(find.text('章节100'));
    await t.pumpAndSettle();
    expect(selected, 100);
  });

  testWidgets('长目录定位当前章，选中仍返回原章节', (t) async {
    final list = List.generate(600, (n) => AppChapter(chapterId: n, index: n, title: '章节$n'));
    int? selected;
    await t.pumpWidget(view(Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () async { selected = await pickChapter(context, a.key, list, 401); },
      child: const Text('目录'),
    )))));
    await t.tap(find.text('目录'));
    await t.pumpAndSettle();
    expect(find.byType(GridView), findsNothing);
    await t.tap(find.text('章节401'));
    await t.pumpAndSettle();
    expect(selected, 401);
  });
  testWidgets('我的常用按顺序打开历史，取消清空保留进度', (t) async {
    await store.upsertHistory(h);
    await t.pumpWidget(view(MineScreen(onOpenPlayer: () {})));
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsNothing);
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('备份与同步'), findsNothing);
    expect(find.text('播放器设置'), findsNothing);
    final labels = ['常用', '听书历史', '启动页面'];
    for (var i = 1; i < labels.length; i++) {
      expect(t.getCenter(find.text(labels[i])).dy,
          greaterThan(t.getCenter(find.text(labels[i - 1])).dy));
    }
    await t.tap(find.text('听书历史'));
    await t.pumpAndSettle();
    expect(find.byType(HistoryScreen), findsOneWidget);
    expect(find.byType(BookGrid), findsOneWidget);
    expect(find.text('甲卷'), findsOneWidget);
    expect(find.textContaining('开篇'), findsOneWidget);
    await t.tap(find.text('清空'));
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(store.historyFor(a.key)?.positionMs, h.positionMs);
    expect(find.text('甲卷'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('启动页面'), findsOneWidget);
  });
  testWidgets('不同音源同排显示，窄屏三列可点击', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final books = [a, const AppAlbum(source: 'tingyou', albumId: 2, title: '乙卷'),
      const AppAlbum(source: 'ytysxs', albumId: 3, title: '丙卷')];
    var opened = -1;
    await t.pumpWidget(view(Scaffold(body: BookGrid(itemCount: books.length,
      itemBuilder: (_, i) => BookTile(album: books[i], showSource: true, onTap: () => opened = i),
    ))));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('甲卷')).dy, t.getTopLeft(find.text('丙卷')).dy);
    await t.tap(find.text('乙卷'));
    expect(opened, 1);
    expect(t.takeException(), isNull);
  });
  testWidgets('搜索结果按提交次序隔离，即使旧响应最后到达', (t) async {
    await t.pumpWidget(view(const DiscoverScreen()));
    await t.pumpAndSettle();
    for (final word in ['旧', '新']) {
      await t.enterText(
        find.byKey(const ValueKey('discover_search_field')),
        word,
      );
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump();
    }
    router.pending['新']!.complete(
      AggregateOutcome(albums: [b], failedSources: []),
    );
    await t.pump();
    router.pending['旧']!.complete(
      AggregateOutcome(albums: [a], failedSources: []),
    );
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsNothing);
    expect(find.byKey(const ValueKey('discover_search_row_0')), findsOneWidget);
    expect(find.text('热播榜'), findsNothing);
    expect(find.text('乙卷'), findsOneWidget);
    expect(find.text('甲卷'), findsNothing);
  });
  test('缓存满时优先保留正在听的书，换书后立即使用新优先级', () {
    CachedAudio entry(String id, int index, int age, [int mb = 1]) => (
      name: '${AudioCache.sanitizeKey(AudioCache.keyFor(id, index))}.m4a',
      size: mb * 1024 * 1024,
      modified: DateTime.fromMillisecondsSinceEpoch(age),
    );
    final keep = AudioPriority('tingyou:1', [77, 81]);
    final current = entry('tingyou:1', 77, 0, 150);
    final next = entry('tingyou:1', 81, 1, 150);
    final other = entry('tingyou:10', 77, 2, 100);
    final diffSource = entry('bili:1', 77, 3, 100);
    expect(keep.evictions([current, next, other, diffSource]),
        unorderedEquals([other.name, diffSource.name]));
    expect(AudioPriority('tingyou:10', [77]).evictions([current, next, other]),
        [current.name]);
    expect(keep.evictions([current, entry('tingyou:1', 81, 3, 151)]),
        [next.name]);
    final recent = entry('tingyou:1', 999, 0);
    final rest = List.generate(10, (n) => entry('tingyou:10', n, n+1));
    expect(keep.evictions([recent, ...rest]), [rest.first.name]);
    expect(AudioPriority(null).evictions([recent, ...rest]), [recent.name]);
  });

  test('音源显示简称，保留旧书的标识', () {
    expect(SourceRegistry.displayName('tingyou'), '听友');
    expect(SourceRegistry.displayName('tingyou_web'), '听友网站');
    for (final id in ['qingting', 'wuyu_qingting', 'tingyou_qingting']) {
      expect(SourceRegistry.displayName(id), '蜻蜓');
    }
  });

  testWidgets('发现分类保留宫格，搜索和版本选择用列表，可打开对应版本后返回', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    const first = AppAlbum(source: 'tingyou', albumId: 8, title: '长安',
        author: '林', teller: '甲', chapterCount: 96);
    const second = AppAlbum(source: 'qingting', albumId: 8, title: '长安',
        author: '林', teller: '乙', chapterCount: 100);
    const partial = AppAlbum(source: 'bili', albumId: 9, title: '长安旧事',
        author: '江', chapterCount: 31);
    await store.addFavorite(second);
    router.books = [first, second, partial];
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        Provider<SourceRouter>.value(value: router),
        ChangeNotifierProvider<PlaybackManager>.value(value: IdlePlayer()),
      ],
      child: const MaterialApp(home: DiscoverScreen()),
    ));
    await t.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(BookGrid), findsOneWidget);
    final input = find.byKey(const ValueKey('discover_search_field'));
    await t.enterText(input, '长安');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    router.pending['长安']!.complete(AggregateOutcome(
      albums: [partial, first, second, first], failedSources: [],
    ));
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsNothing);
    for (final text in ['全部音源', '全部主播', '仅完结', '相关度', '试听 30 秒']) {
      expect(find.textContaining(text), findsNothing);
    }
    expect(find.byTooltip('试听 30 秒'), findsNothing);
    expect(find.text('2 个版本'), findsOneWidget);
    final row0 = find.byKey(const ValueKey('discover_search_row_0'));
    final row1 = find.byKey(const ValueKey('discover_search_row_1'));
    expect(t.getTopLeft(row0).dx, t.getTopLeft(row1).dx);
    expect(t.getBottomLeft(row0).dy, lessThanOrEqualTo(t.getTopLeft(row1).dy));
    expect(t.getSize(row0).width, greaterThan(320));
    await t.tap(row0);
    await t.pumpAndSettle();
    expect(find.text('选择版本'), findsOneWidget);
    expect(find.byType(BookGrid), findsNothing);
    expect(find.text('听友 · 96 集'), findsOneWidget);
    expect(find.text('蜻蜓 · 100 集'), findsOneWidget);
    expect(find.text('已收藏'), findsOneWidget);
    expect(find.byTooltip('试听 30 秒'), findsNothing);
    await t.tap(find.byKey(ValueKey(second.key)));
    await t.pumpAndSettle();
    expect(t.widget<AlbumScreen>(find.byType(AlbumScreen)).album.key, second.key);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(t.widget<Material>(row0).color, isNot(Colors.transparent));
    expect(t.widget<TextField>(input).controller!.text, '长安');
    await t.tap(row1);
    await t.pumpAndSettle();
    expect(t.widget<AlbumScreen>(find.byType(AlbumScreen)).album.key, partial.key);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.cancel));
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('返回后保留滚动位置，部分失败在末尾重试且原书不跳位', (t) async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: store),
        Provider<SourceRouter>.value(value: router),
        ChangeNotifierProvider<PlaybackManager>.value(value: IdlePlayer()),
      ],
      child: const MaterialApp(home: DiscoverScreen()),
    ));
    await t.pumpAndSettle();
    final input = find.byKey(const ValueKey('discover_search_field'));
    await t.enterText(input, '长安');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    final books = List.generate(24, (i) => AppAlbum(
      source: 'bili', albumId: 20 + i, title: '长安纪事 $i', teller: '甲',
    ));
    router.pending['长安']!.complete(AggregateOutcome(albums: books, failedSources: ['蜻蜓']));
    await t.pumpAndSettle();
    expect(find.text('重试失败音源'), findsNothing);
    final scroll = t.widget<ListView>(find.byType(ListView)).controller!;
    scroll.jumpTo(700);
    await t.pumpAndSettle();
    final row = find.byKey(const ValueKey('discover_search_row_10'));
    await t.ensureVisible(row);
    await t.pumpAndSettle();
    final before = t.getTopLeft(row).dy;
    final title = t.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text))).first.data!;
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.byType(AlbumScreen), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(t.getTopLeft(row).dy, closeTo(before, .5));
    expect(t.widget<Material>(row).color, isNot(Colors.transparent));
    expect(t.widget<TextField>(input).controller!.text, '长安');
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pumpAndSettle();
    final retry = find.text('重试失败音源');
    expect(t.getCenter(retry).dy, greaterThan(t.getCenter(
        find.byKey(const ValueKey('discover_search_row_23'))).dy));
    await t.tap(retry);
    await t.pump();
    expect(router.searchTargets, ['qingting']);
    router.pending['长安']!.complete(const AggregateOutcome(
      albums: [AppAlbum(source: 'qingting', albumId: 10, title: '长安')], failedSources: [],
    ));
    await t.pumpAndSettle();
    expect(retry, findsNothing);
    scroll.jumpTo(700);
    await t.pumpAndSettle();
    expect(find.descendant(of: row, matching: find.text(title)), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('无结果和全部失败要区分，全部失败后可重新搜索', (t) async {
    await t.pumpWidget(view(const DiscoverScreen()));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('discover_search_field')), '长安');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    router.pending['长安']!.complete(AggregateOutcome(
      albums: [], failedSources: router.searchTargets.map(SourceRegistry.displayName).toList(),
    ));
    await t.pumpAndSettle();
    expect(find.text('暂时无法搜索'), findsOneWidget);
    expect(find.text('暂无匹配结果'), findsNothing);
    await t.tap(find.text('重新搜索'));
    await t.pump();
    router.pending['长安']!.complete(const AggregateOutcome(albums: [], failedSources: ['蜻蜓']));
    await t.pumpAndSettle();
    expect(find.text('暂无匹配结果'), findsOneWidget);
    expect(find.text('重试失败音源'), findsOneWidget);
    expect(find.text('重新搜索'), findsNothing);
    await t.tap(find.text('重试失败音源'));
    await t.pump();
    router.pending['长安']!.complete(AggregateOutcome(albums: [a], failedSources: []));
    await t.pumpAndSettle();
    expect(find.text('甲卷'), findsOneWidget);
    expect(find.text('重试失败音源'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('四个热榜同屏可选，保持排名和完本筛选', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    router.books = [
      const AppAlbum(source: 'tingyou', albumId: 1, title: '甲卷', status: 1),
      const AppAlbum(source: 'tingyou', albumId: 2, title: '乙卷', status: 0),
      const AppAlbum(source: 'tingyou', albumId: 3, title: '丙卷', status: 0),
    ];
    await t.pumpWidget(view(const HotScreen()));
    await t.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    for (final title in ['热播榜', '上升榜', '完本榜', '追更榜']) {
      expect(find.text(title).hitTestable(), findsOneWidget);
      await t.tap(find.text(title));
      await t.pumpAndSettle();
      expect(find.byType(BookGrid), findsOneWidget);
      expect(find.text('甲卷'), title == '完本榜' ? findsNothing : findsOneWidget);
      final tiles = t.widgetList<BookTile>(find.byType(BookTile)).toList();
      expect(tiles.map((e) => e.rank), title == '完本榜' ? [1, 2] : [1, 2, 3]);
      expect(tiles.first.album.title, title == '完本榜' ? '乙卷' : '甲卷');
      final covers = find.byType(CoverImage);
      for (var n = 0; n < tiles.length; n++) {
        final size = t.getSize(covers.at(n));
        expect(size.width, closeTo(size.height, .1));
        expect(t.getTopLeft(covers.at(n)).dy, t.getTopLeft(covers.first).dy);
      }
      expect(t.takeException(), isNull);
    }
    expect(router.categories, ['hot', 'new', 'hot', 'serial']);
  });
  testWidgets('书架直达收藏，隐藏顶部筛选、排序、历史和外部导入', (t) async {
    await store.addFavorite(a);
    await store.addFavorite(b);
    await store.upsertHistory(h);
    await t.pumpWidget(view(const ShelfScreen()));
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsOneWidget);
    expect(find.byType(BookSegments), findsNothing);
    for (final label in ['全部', '最近收听', '添加时间', '历史', '收藏 (2)', '历史 (1)']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.byIcon(Icons.add), findsNothing);
    expect(find.text('管理'), findsOneWidget);
    expect(find.text('书架'), findsNothing);
    expect(find.byTooltip('更多'), findsNothing);
    expect(find.byIcon(Icons.more_horiz), findsNothing);
    for (final label in ['本地导入', '在线导入', '外部导入', '导入书籍', '分组与筛选', '排序']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.text('收藏追更'), findsNothing);
    expect(find.text('甲卷'), findsOneWidget);
  });
  testWidgets('管理只有排列和排序，选择保存在本机并立即生效', (t) async {
    await store.addFavorite(const AppAlbum(source: 'bili', albumId: 4, title: 'Alpha'));
    await store.addFavorite(const AppAlbum(source: 'bili', albumId: 5, title: 'Zulu'));
    await t.pumpWidget(view(const ShelfScreen()));
    await t.pumpAndSettle();
    expect(t.getCenter(find.text('Zulu')).dx, lessThan(t.getCenter(find.text('Alpha')).dx));
    await t.tap(find.text('管理'));
    await t.pumpAndSettle();
    expect(find.byType(BookSegments), findsNWidgets(2));
    for (final label in ['书架排列', '列表', '宫格', '书籍排序', '时间', '名字']) {
      expect(find.text(label), findsOneWidget);
    }
    for (final label in ['新建分组', '移出分组', '置顶', '删除', '最近收听']) {
      expect(find.text(label), findsNothing);
    }
    await t.tap(find.text('列表'));
    await t.pumpAndSettle();
    await t.tap(find.text('名字'));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(20, 15));
    await t.pumpAndSettle();
    await store.load();
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsNothing);
    expect(t.getCenter(find.text('Alpha')).dy, lessThan(t.getCenter(find.text('Zulu')).dy));
    await t.tap(find.text('管理'));
    await t.pumpAndSettle();
    await t.tap(find.text('宫格'));
    await t.pumpAndSettle();
    await t.tap(find.text('时间'));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(20, 15));
    await t.pumpAndSettle();
    expect(find.byType(BookGrid), findsOneWidget);
    expect(store.flag('shelf_by_name'), isFalse);
  });
  testWidgets('切换底部页面时取消书架选择，回到书架不会误删', (t) async {
    await store.addFavorite(a);
    await t.pumpWidget(view(const ShelfScreen()));
    await t.pumpAndSettle();
    await t.longPress(find.text('甲卷'));
    await t.pumpAndSettle();
    expect(find.text('删除'), findsOneWidget);
    await t.pumpWidget(view(const ShelfScreen(active: false)));
    await t.pumpWidget(view(const ShelfScreen()));
    await t.pumpAndSettle();
    expect(find.text('删除'), findsNothing);
    expect(find.text('管理'), findsOneWidget);
    expect(store.isFavorite(a.key), isTrue);
  });
  testWidgets('大字号两列书籍卡片保留方形封面且不溢出', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(view(Scaffold(
      body: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: BookGrid(
          itemCount: 3,
          itemBuilder: (_, index) => BookTile(
            album: AppAlbum(source: 'bili', albumId: index, title: '长书名展示测试第$index卷'),
            detail: '主播名称 · 120集',
            onTap: () {},
          ),
        ),
      ),
    )));
    await t.pumpAndSettle();
    final covers = find.byType(CoverImage);
    expect(t.getTopLeft(covers.at(0)).dy, t.getTopLeft(covers.at(1)).dy);
    expect(t.getTopLeft(covers.at(2)).dy, greaterThan(t.getTopLeft(covers.at(0)).dy));
    expect(t.takeException(), isNull);
  });
  for (final grid in [true, false]) {
    testWidgets('${grid ? "宫格" : "列表"}长按选择、点空白取消、删除确认与撤销', (t) async {
      t.view.physicalSize = const Size(360, 720);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await store.setOption('shelf_grid', grid);
      await store.addFavorite(a);
      await store.addFavorite(b);
      await store.upsertHistory(h);
      final times = {for (final f in store.favorites) f.key: f.createdAt};
      await t.pumpWidget(view(const ShelfScreen()));
      await t.pumpAndSettle();
      await t.longPress(find.text('甲卷'));
      await t.pumpAndSettle();
      expect(find.text('已选 1 本'), findsOneWidget);
      await t.tap(find.text('乙卷'));
      await t.pumpAndSettle();
      expect(find.text('已选 2 本'), findsOneWidget);
      await t.tapAt(grid ? const Offset(300, 130) : const Offset(300, 500));
      await t.pumpAndSettle();
      expect(find.text('管理'), findsOneWidget);
      expect(find.text('删除'), findsNothing);
      expect(store.favorites.length, 2);
      await t.longPress(find.text('甲卷'));
      await t.pumpAndSettle();
      await t.tap(find.text('删除'));
      await t.pumpAndSettle();
      expect(find.text('从书架删除 1 本书？'), findsOneWidget);
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')));
      await t.pumpAndSettle();
      expect(store.favorites.length, 2);
      expect(find.text('已选 1 本'), findsOneWidget);
      if (grid) {
        await t.tap(find.text('乙卷'));
        await t.pumpAndSettle();
      }
      await t.tap(find.text('删除'));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('删除')));
      await t.pumpAndSettle();
      expect(store.isFavorite(a.key), isFalse);
      expect(store.isFavorite(b.key), !grid);
      expect(store.historyFor(a.key)?.positionMs, h.positionMs);
      await t.tap(find.text('撤销'));
      await t.pumpAndSettle();
      await store.load();
      await t.pumpAndSettle();
      expect({for (final f in store.favorites) f.key: f.createdAt}, times);
      expect(store.historyFor(a.key)?.positionMs, h.positionMs);
      expect(t.takeException(), isNull);
    });
  }
}
