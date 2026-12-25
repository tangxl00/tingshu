import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/ios_style/models.dart';
import 'package:tingyou/ios_style/storage.dart';
import 'package:tingyou/ios_style/player_screen.dart';
import 'package:tingyou/ios_style/playback_manager.dart';

class TestPlayback extends ChangeNotifier implements PlaybackManager {
  @override
  final currentAlbum = const AppAlbum(
    albumId: 1,
    title: '雾渡山河',
    source: 'test',
  );
  @override
  final currentChapters = List.generate(
    320,
    (n) => AppChapter(chapterId: n, index: n, title: '第 ${n + 1} 章'),
  );
  @override
  int currentChapterIdx = 127;
  @override
  String currentChapterTitle = '江上故人来';
  @override
  String? coverUrl;
  @override
  int durationMs = 1800000;
  @override
  int positionMs = 754000;
  @override
  bool isPlaying = false;
  @override
  bool isChapterLoading = false;
  @override
  String? playbackError;
  @override
  double speed = 1.25;
  @override
  SleepConfig sleepConfig = const SleepConfig(mode: SleepMode.off);
  @override
  String sleepLabel = '定时';
  int seeks = 0;
  @override
  Future<void> seek(int ms) async {
    seeks++;
    positionMs = ms;
    notifyListeners();
  }

  @override
  Future<void> setSpeed(double value) async {
    speed = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Platform.environment['TINGSHU_RENDER'];
  setUpAll(() async {
    if (dir == null) return;
    Future<void> font(String family, String path) async {
      final data = await File(path).readAsBytes();
      await (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(data)))).load();
    }

    await font('PreviewFont', Platform.environment['TINGSHU_CJK_FONT']!);
    await font(
      'MaterialIcons',
      '${Platform.environment["FLUTTER_ROOT"]}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    );
  });
  for (final dark in [false, true]) {
    testWidgets('播放器 ${dark ? "小屏深色" : "浅色"} 拖动只提交一次，倍速精度正确', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalStore.instance;
      await store.load();
      final player = TestPlayback();
      if (dark) player.currentChapterTitle = '迷雾中的长夜与渡口的故事，久别重逢的故人';
      tester.view.physicalSize = dark
          ? const Size(320, 640)
          : const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: store),
              ChangeNotifierProvider<PlaybackManager>.value(value: player),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                fontFamily: dir == null ? null : 'PreviewFont',
                brightness: dark ? Brightness.dark : Brightness.light,
                colorSchemeSeed: const Color(0xFF3F6ED8),
              ),
              home: const PlayerScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('1.25×'), findsOneWidget);
      expect(find.text('还需 13:56'), findsOneWidget);
      final controls = ['章节', '换源', '定时', '倍速']
          .map((label) => tester.getCenter(find.text(label))).toList();
      for (var i = 1; i < controls.length; i++) {
        expect(controls[i].dx, greaterThan(controls[i - 1].dx));
        expect(controls[i].dy, closeTo(controls[0].dy, 1));
      }
      for (final label in ['书签', '睡前', '队列', '播放器设置']) {
        expect(find.text(label), findsNothing);
      }
      expect(find.text('完成'), findsOneWidget);
      if (dir != null) {
        await tester.runAsync(() async {
          final box =
              boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final img = await box.toImage(pixelRatio: 2);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$dir/${dark ? "dark" : "light"}.png',
          ).writeAsBytes(data!.buffer.asUint8List());
        });
      }
      final slider = find.byType(Slider);
      final gesture = await tester.startGesture(tester.getCenter(slider));
      await gesture.moveBy(const Offset(34, 0));
      await gesture.moveBy(const Offset(36, 0));
      expect(player.seeks, 0);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(player.seeks, 1);
      await tester.ensureVisible(find.text('倍速'));
      await tester.tap(find.text('倍速'));
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNothing);
      await tester.ensureVisible(find.text('1.75×'));
      await tester.tap(find.text('1.75×'));
      await tester.pumpAndSettle();
      expect(player.speed, 1.75);
      expect(tester.takeException(), isNull);
    });
  }
}
