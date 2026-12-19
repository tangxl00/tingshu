import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/app_meta.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';

enum ProbeState { idle, checking, ok, unavailable }

class SourceManageScreen extends StatefulWidget {
  const SourceManageScreen({super.key});

  @override
  State<SourceManageScreen> createState() => _SourceManageScreenState();
}

class _SourceManageScreenState extends State<SourceManageScreen> {
  final Map<String, ProbeState> _probes = {};
  final Map<String, int> _latency = {};
  bool _rejected = false;

  static const _rows = <({String id, String name, String? note})>[
    (id: SourceRegistry.tingyou, name: '听友FM', note: null),
    (id: SourceRegistry.bili, name: 'B站', note: null),
    (id: SourceRegistry.ytysxs, name: '悦听', note: null),
    // v2.3.9：唔语解析源已移除（路由/适配器保留供存量书架与日后恢复）；
    // 听友FM teller 分离源接替喜马拉雅 / 蜻蜓FM 位置。
    (id: SourceRegistry.children, name: '儿童', note: null),
    (id: SourceRegistry.qingting, name: '蜻蜓FM', note: '无VIP破解'),
    (
      id: SourceRegistry.importSource,
      name: '导入',
      note: '不参与搜索与检测'
    ),
  ];

  /// 优化·跨源音量均衡：可调节的音源
  static const _volumeSources = <({String id, String name})>[
    (id: SourceRegistry.tingyou, name: '听友FM'),
    (id: SourceRegistry.bili, name: 'B站'),
    (id: SourceRegistry.ytysxs, name: '悦听'),
    (id: SourceRegistry.children, name: '儿童'),
    (id: SourceRegistry.qingting, name: '蜻蜓FM'),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _probeAll());
  }

  Future<void> _probeAll() async {
    final router = context.read<SourceRouter>();
    final targets = SourceRegistry.searchSources;
    if (!mounted) return;
    setState(() {
      for (final id in targets) {
        _probes[id] = ProbeState.checking;
      }
    });
    await Future.wait(targets.map((id) async {
      final started = DateTime.now().millisecondsSinceEpoch;
      // v2.3.2：瞬时抖动不再直接标红——失败后重试一次（含喜马拉雅），
      // 两次都失败才判「不可用」，避免用户看到误报后反复手动点检测。
      var ok = false;
      for (var attempt = 0; attempt < 2 && !ok; attempt++) {
        try {
          await router
              .discoverCategory(id, _probeCategory(id), page: 1)
              .timeout(const Duration(seconds: 10));
          ok = true;
        } catch (_) {
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
        }
      }
      if (!mounted) return;
      setState(() {
        if (ok) {
          _probes[id] = ProbeState.ok;
          _latency[id] = DateTime.now().millisecondsSinceEpoch - started;
        } else {
          _probes[id] = ProbeState.unavailable;
        }
      });
    }));
  }

  String _probeCategory(String id) {
    switch (id) {
      case SourceRegistry.bili:
        return 'hot';
      case SourceRegistry.ytysxs:
        return 'yanqing'; // v2.0.2：本地索引分类，零网络——恒可用
      case SourceRegistry.qingting:
      case SourceRegistry.wuyuQingting:
        return '521'; // v2.0.13：站点分类 JSON 探测（小说）
      case SourceRegistry.ximalaya:
        return 'novel'; // v2.2.4：分类名搜索探测
      case SourceRegistry.tingyouXimalaya:
      case SourceRegistry.tingyouQingting:
        return 'recommend'; // v2.3.9：teller 分离源显式列出，避免后续分类扩展时错配
      default:
        return 'recommend';
    }
  }

  Widget _badge(String id) {
    final state = _probes[id] ?? ProbeState.idle;
    switch (state) {
      case ProbeState.checking:
        return const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case ProbeState.ok:
        return Text(
          '${_latency[id] ?? 0} ms',
          style: const TextStyle(fontSize: 12, color: Colors.green),
        );
      case ProbeState.unavailable:
        return const Text('不可用',
            style: TextStyle(fontSize: 12, color: Colors.red));
      case ProbeState.idle:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('音源管理'),
        actions: [
          TextButton(onPressed: _probeAll, child: const Text('检测')),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('选择搜索时使用的音源',
                style: Theme.of(context).textTheme.labelLarge),
          ),
          // v2.3.1：音源管理页须按启动授权快照过滤，而非写死剔除 gatedSources。
          // 否则授权码解锁后这里仍永久隐藏喜马拉雅/蜻蜓FM（与 iOS visible() 对齐）。
          for (final row in _rows.where(
              (r) => SourceRegistry.visible([r.id]).contains(r.id)))
            ListTile(
              title: Row(
                children: [
                  Text(row.name),
                  if (row.note != null) ...[
                    const SizedBox(width: 4),
                    Text('（${row.note}）',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                  const Spacer(),
                  _badge(row.id),
                ],
              ),
              trailing: Switch(
                value: row.id == SourceRegistry.importSource
                    ? true
                    : store.isSourceEnabled(row.id),
                onChanged: row.id == SourceRegistry.importSource
                    ? null
                    : (value) {
                        final ok =
                            store.setSourceEnabledGuarded(row.id, value);
                        setState(() => _rejected = !ok);
                        if (!ok) {
                          unawaited(Future<void>.delayed(
                              const Duration(seconds: 2), () {
                            if (mounted) setState(() => _rejected = false);
                          }));
                        }
                      },
              ),
            ),
          if (_rejected)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Text('至少保留一个音源',
                  style: TextStyle(fontSize: 12, color: Colors.red)),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Text('检测为瞬时状态，重新点右上角「检测」可重测',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ),
          // 优化·跨源音量均衡
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('音量均衡',
                style: Theme.of(context).textTheme.labelLarge),
          ),
          for (final src in _volumeSources)
            ListTile(
              title: Text(src.name),
              subtitle: Slider(
                value: store.volumeFactor(src.id),
                min: 0.5,
                max: 2.0,
                divisions: 15,
                label: '${store.volumeFactor(src.id).toStringAsFixed(1)}x',
                onChanged: (v) => store.setVolumeFactor(src.id, v),
              ),
            ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('不同音源响度不同，可单独调整；1.0 为原始音量',
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ),
        ],
      ),
    );
  }
}
