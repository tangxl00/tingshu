import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tingyou/services/app_update.dart';
import 'package:tingyou/services/device_id.dart';
import 'package:tingyou/services/usage_tracker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('tingyou/statistics');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const oldKey = 'tingshu.anonymous.device.id';
  const legacy = '0f0c1137-581c-4b2c-a038-722c329b48cc';
  const derived = 'b34f554c-dd96-8357-9817-7559e5696412';
  const latest = 'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com/latest';
  String? saved;
  late int derivations;
  late bool canDerive;
  late bool canWrite;

  setUp(() {
    saved = null;
    derivations = 0;
    canDerive = true;
    canWrite = true;
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'read':
          return saved;
        case 'derive':
          derivations++;
          return canDerive ? derived : null;
        case 'write':
          if (!canWrite) return false;
          saved = call.arguments as String;
          return true;
        default:
          throw MissingPluginException();
      }
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('首次安装默认开启，并发启动仅迁移一次，重装后可复用派生标识', () async {
    final tracker = UsageTracker();
    await Future.wait([tracker.initialize(), tracker.initialize()]);
    expect(tracker.enabled, isTrue);
    expect(tracker.identity!.id, derived);
    expect(tracker.identity!.alias, isNull);
    expect(derivations, 1);
    await tracker.initialize();
    expect(derivations, 1);

    saved = null;
    SharedPreferences.setMockInitialValues({});
    expect((await DeviceId.load()).id, derived);
    expect(derivations, 2);
  });

  test('旧版升级沿用随机 ID，别名只随自有 HTTPS 更新请求发送', () async {
    SharedPreferences.setMockInitialValues({oldKey: legacy});
    final device = await DeviceId.load();
    expect(device.enabled, isTrue);
    expect(device.id, legacy);
    expect(device.alias, derived);
    expect((await SharedPreferences.getInstance()).getString(oldKey), isNull);
    final restored = await DeviceId.load();
    expect(derivations, 1);
    expect(AppUpdate.statisticsHeaders(latest, restored), {
      'X-Private-Device-Id': legacy,
      'X-Private-Device-Alias': derived,
    });
    for (final url in [
      ...AppUpdate.apiUrls.skip(1),
      latest.replaceFirst('https:', 'http:'),
      latest.replaceFirst('.com/', '.com.example.org/'),
      '$latest/extra',
      'https://example.org/?target=$latest',
    ]) {
      expect(AppUpdate.statisticsHeaders(url, restored), isEmpty);
    }
    final disabled = await device.setEnabled(false);
    expect(AppUpdate.statisticsHeaders(latest, disabled), isEmpty);
    expect(AppUpdate.statisticsHeaders(latest, null), isEmpty);
  });

  test('重置可在关闭时执行，重启及重新开启后仍与旧 ID 解除关联', () async {
    SharedPreferences.setMockInitialValues({oldKey: legacy});
    final tracker = UsageTracker();
    await tracker.initialize();
    await tracker.setEnabled(false);
    await tracker.reset();
    final state = await DeviceId.load();
    expect(state.enabled, isFalse);
    expect(state.id, isNot(anyOf(legacy, derived)));
    expect(state.alias, isNull);
    expect(saved, isNot(contains(legacy)));
    expect(saved, isNot(contains(derived)));
    final restarted = UsageTracker();
    await restarted.initialize();
    expect(restarted.identity, isNull);
    await restarted.setEnabled(true);
    expect(restarted.identity!.id, state.id);
    expect(restarted.identity!.alias, isNull);
    expect(derivations, 1);
  });

  test('不支持系统派生时使用持久化 UUID v4，设置损坏时停用统计', () async {
    canDerive = false;
    final id = (await DeviceId.load()).id;
    expect(id[14], '4');
    expect((await DeviceId.load()).id, id);
    saved = '{';
    final tracker = UsageTracker();
    await tracker.initialize();
    expect(tracker.available, isFalse);
    expect(tracker.enabled, isFalse);
    expect(saved, '{');
    expect(derivations, 1);
  });

  test('保存失败暂停统计且保留旧版 ID 以便重试迁移', () async {
    SharedPreferences.setMockInitialValues({oldKey: legacy});
    canWrite = false;
    final tracker = UsageTracker();
    await tracker.initialize();
    expect(tracker.enabled, isFalse);
    expect((await SharedPreferences.getInstance()).getString(oldKey), legacy);
    canWrite = true;
    await tracker.initialize();
    expect(tracker.identity!.id, legacy);
    canWrite = false;
    await expectLater(tracker.setEnabled(false), throwsStateError);
    expect(tracker.enabled, isFalse);
  });

  test('关闭清空旧队列并停止采集，重新开启后仅发送新的分类计数', () async {
    SharedPreferences.setMockInitialValues({oldKey: legacy});
    final client = Dio();
    final sent = <RequestOptions>[];
    client.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      sent.add(options);
      handler.resolve(Response(requestOptions: options, statusCode: 200));
    }));
    final tracker = UsageTracker(client: client);
    await tracker.initialize();
    tracker.recordNetworkFailure();
    tracker.recordSourcePlay('bili');
    tracker.recordPlayFailure('PLAYBACK');
    await tracker.setEnabled(false);
    tracker.recordSourcePlay('tingyou');
    tracker.recordPlayFailure('PLAYBACK');
    tracker.recordNetworkFailure();
    await tracker.flush();
    await tracker.setEnabled(true);
    await tracker.flush();
    expect(sent, isEmpty);

    tracker.recordSourcePlay('bili');
    tracker.recordSourcePlay('privateTitle');
    tracker.recordPlayFailure('privateError');
    tracker.recordNetworkFailure(source: 'cloud', reason: 'privateUrl');
    await tracker.flush();
    final request = sent.single;
    expect(request.uri.toString(), latest.replaceFirst('/latest', '/v2/usage'));
    expect(request.followRedirects, isFalse);
    expect(request.headers['X-Private-Device-Id'], legacy);
    expect(request.headers['X-Private-Device-Alias'], derived);
    expect(request.headers.containsKey('X-Device-Id'), isFalse);
    expect(request.headers.containsKey('X-Device-Alias'), isFalse);
    expect(request.data['sourcePlays'], {'bili': 1, 'other': 1});
    expect(request.data['networkFailures'], 1);
    expect(jsonEncode(request.data), isNot(contains('private')));
    await tracker.reset();
    tracker.recordSourcePlay('bili');
    await tracker.flush();
    expect(sent.last.headers['X-Private-Device-Alias'], isNull);
    expect(sent.last.headers['X-Private-Device-Id'], isNot(legacy));
  });

  test('关闭时取消仍在进行的统计及标识更新请求', () async {
    final started = Completer<RequestOptions>();
    final client = Dio();
    client.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      started.complete(options);
      final cancellation = await options.cancelToken!.whenCancel;
      handler.reject(cancellation);
    }));
    final tracker = UsageTracker(client: client);
    await tracker.initialize();
    final update = tracker.trackRequest();
    tracker.recordSourcePlay('bili');
    final sending = tracker.flush();
    final request = await started.future;
    await tracker.setEnabled(false);
    expect(request.cancelToken!.isCancelled, isTrue);
    expect(update.isCancelled, isTrue);
    tracker.finishRequest(update);
    await sending;
  });
}
