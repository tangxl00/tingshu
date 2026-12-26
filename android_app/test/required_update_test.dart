import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tingyou/core/app_meta.dart';
import 'package:tingyou/ios_style/required_update_screen.dart';
import 'package:tingyou/services/required_update.dart';

const _version = '99.10.0';
const _published = '2026-12-23T12:00:00Z';
const _deadline = '2026-12-26T12:00:00.000Z';
const _date = 'Sat, 26 Dec 2026 12:00:00 GMT';
const _name = 'tingyou-android-release.apk';
const _url = '${AppMeta.repoUrl}/releases/download/v$_version/$_name';

ReleaseResponse _release({
  bool legacy = false,
  String? cache = 'MISS',
  String? age,
  String? date = _date,
  String server = _deadline,
  String enforce = _deadline,
  String minimum = _version,
  Map<String, Object?> replace = const {},
  Map<String, Object?> asset = const {},
}) {
  return ReleaseResponse({
    'tag_name': 'v$_version',
    'published_at': _published,
    'html_url': '${AppMeta.repoUrl}/releases/tag/v$_version',
    'assets': [
      {
        'name': _name,
        'browser_download_url': _url,
        'size': 16384,
        if (!legacy) 'state': 'uploaded',
        ...asset,
      },
    ],
    if (!legacy) ...{
      'draft': false,
      'prerelease': false,
      'server_time': server,
      'update_policy': {
        'android': {'minimum_version': minimum, 'enforce_at': enforce},
      },
    },
    ...replace,
  }, cache: cache, age: age, date: date);
}

void main() {
  test('正式版本按十进制比较，服务时间满 72 小时才进入强制更新', () {
    final rule = RequiredUpdate.evaluate(_release(), current: '99.9.99')!;
    expect(rule.remaining, Duration.zero);
    expect(rule.update.apkUrl, _url);
    expect(rule.update.apkSize, 16384);
    expect(RequiredUpdate.evaluate(_release(), current: _version), isNull);
    expect(RequiredUpdate.evaluate(_release(), current: '99.11.0'), isNull);
    expect(RequiredUpdate.evaluate(_release(), preview: true), isNull);
    expect(RequiredUpdate.evaluate(_release(minimum: '99.9.0'), current: '99.9.0'), isNull);
    expect(RequiredUpdate.evaluate(_release(minimum: '99.10.1')), isNull);
    expect(RequiredUpdate.evaluate(_release(minimum: '99.010.0')), isNull);
    expect(RequiredUpdate.evaluate(_release(enforce: '2026-12-26T11:59:59Z')), isNull);
    expect(RequiredUpdate.evaluate(_release(server: '2026-12-26T11:59:59.999Z'))!.remaining,
        const Duration(milliseconds: 1));
  });

  test('旧接口仅接受新鲜响应和有效 HTTP Date，并按正式发布时间计算宽限', () {
    expect(RequiredUpdate.evaluate(_release(legacy: true))!.remaining, Duration.zero);
    final hit = _release(legacy: true, cache: 'HIT', age: '600',
        date: 'Sat, 26 Dec 2026 11:59:59 GMT');
    expect(RequiredUpdate.evaluate(hit)!.remaining, const Duration(seconds: 1));
    for (final date in [null, '', 'invalid', 'Sat, 31 Feb 2026 12:00:00 GMT']) {
      expect(RequiredUpdate.evaluate(_release(legacy: true, date: date)), isNull);
    }
    for (final key in ['update_policy', 'draft', 'prerelease', 'server_time']) {
      expect(RequiredUpdate.evaluate(_release(legacy: true, replace: {key: null})), isNull);
    }
  });

  test('缺包、错误来源、过期缓存和非法元数据不能拦截用户', () {
    for (final legacy in [true, false]) {
      for (final response in [
        _release(legacy: legacy, cache: null),
        _release(legacy: legacy, cache: 'STALE'),
        for (final age in [null, '-1', '601', 'NaN'])
          _release(legacy: legacy, cache: 'HIT', age: age),
        _release(legacy: legacy, replace: {'html_url': 'https://example.org'}),
        _release(legacy: legacy, replace: {'published_at': '2026-02-30T00:00:00Z'}),
        _release(legacy: legacy, replace: {'assets': []}),
        _release(legacy: legacy, asset: {'name': 'preview.apk'}),
        _release(legacy: legacy, asset: {'size': 0}),
        _release(legacy: legacy, asset: {'state': 'starter'}),
        _release(legacy: legacy, asset: {'browser_download_url': '$_url?other'}),
      ]) {
        expect(RequiredUpdate.evaluate(response), isNull);
      }
    }
  });

  test('新版接口尊重关闭策略和平台范围，绝不退回旧策略', () {
    for (final replace in <Map<String, Object?>>[
      {'prerelease': true},
      {'draft': true},
      {'server_time': '2026-12-26 12:00:00'},
      {'server_time': '2026-12-20T00:00:00Z'},
      {'update_policy': {}},
      {'update_policy': {'ios': {}}},
      {'update_policy': null},
    ]) {
      expect(RequiredUpdate.evaluate(_release(replace: replace)), isNull);
    }
  });

  testWidgets('宽限结束只重新请求，服务不可用时继续使用', (tester) async {
    final requests = <bool>[];
    final controller = UpdatePolicyController(
      fetch: (sendStatistics) async {
        requests.add(sendStatistics);
        if (requests.length > 1) throw TimeoutException('offline');
        return _release(server: '2026-12-26T11:59:59Z');
      },
      supportsRelease: () async => true,
    );
    await controller.refresh(sendStatistics: true);
    expect(controller.requiredUpdate.value, isNull);
    await tester.pump(const Duration(milliseconds: 999));
    expect(requests, [true]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(requests, [true, false]);
    expect(controller.requiredUpdate.value, isNull);
  });

  test('离线清除策略，迟到的旧响应不能重新拦截，联网仅重查一次', () async {
    final old = Completer<ReleaseResponse>();
    final requests = <bool>[];
    final controller = UpdatePolicyController(
      fetch: (sendStatistics) async {
        requests.add(sendStatistics);
        if (requests.length == 2) return old.future;
        return _release();
      },
      supportsRelease: () async => true,
    );
    controller.networkChanged(true);
    await controller.refresh(sendStatistics: true);
    expect(controller.requiredUpdate.value?.version, _version);
    final pending = controller.refresh();
    await Future<void>.delayed(Duration.zero);
    controller.networkChanged(false);
    expect(controller.requiredUpdate.value, isNull);
    old.complete(_release());
    expect(await pending, isNull);
    expect(await controller.refresh(), isNull);
    expect(controller.requiredUpdate.value, isNull);
    controller.networkChanged(true);
    controller.networkChanged(true);
    await controller.refresh();
    expect(requests, [true, false, false]);
    expect(controller.requiredUpdate.value?.version, _version);
  });

  test('不兼容设备不拦截，服务故障和过期缓存移除已有拦截', () async {
    var compatible = false;
    var response = _release();
    var failed = false;
    final controller = UpdatePolicyController(
      fetch: (_) {
        if (failed) throw TimeoutException('offline');
        return Future.value(response);
      },
      supportsRelease: () async => compatible,
    );
    await controller.refresh();
    expect(controller.requiredUpdate.value, isNull);
    compatible = true;
    await controller.refresh();
    expect(controller.requiredUpdate.value, isNotNull);
    failed = true;
    await controller.refresh();
    expect(controller.requiredUpdate.value, isNull);
    failed = false;
    await controller.refresh();
    expect(controller.requiredUpdate.value, isNotNull);
    response = _release(cache: 'STALE');
    await controller.refresh();
    expect(controller.requiredUpdate.value, isNull);
  });

  testWidgets('强制页提供更新、备用下载与重新检查，不允许返回或跳过', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final update = RequiredUpdate.evaluate(_release())!.update;
    var checks = 0;
    final policy = UpdatePolicyController(
      fetch: (_) async {
        checks++;
        return _release();
      },
      supportsRelease: () async => true,
    );
    await tester.pumpWidget(MaterialApp(
      home: RequiredUpdateScreen(update: update, policy: policy),
    ));
    expect(find.text('立即更新'), findsOneWidget);
    expect(find.text('备用下载'), findsOneWidget);
    expect(find.text('重新检查'), findsOneWidget);
    expect(find.text('暂不更新'), findsNothing);
    final context = tester.element(find.byType(RequiredUpdateScreen));
    expect(ModalRoute.of(context)!.popDisposition, RoutePopDisposition.doNotPop);
    await tester.pump(const Duration(minutes: 10));
    expect(checks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(minutes: 10));
    expect(checks, 1);
  });
}
