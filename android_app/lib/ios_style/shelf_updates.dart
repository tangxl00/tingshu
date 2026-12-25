import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'audio_cache.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';

class ShelfUpdates extends StatefulWidget {
  const ShelfUpdates({super.key});
  @override
  State<ShelfUpdates> createState() => _ShelfUpdatesState();
}

class _ShelfUpdatesState extends State<ShelfUpdates> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final store = context.read<LocalStore>();
      for (final f in store.favorites) {
        final n = store.number('new_${f.key}');
        if (n > 0) changes[f.key] = n;
      }
      if (store.favorites.isNotEmpty &&
          store.flag('auto_updates') &&
          DateTime.now().millisecondsSinceEpoch - store.number('checked_at') >
              6 * 3600000) {
        check();
      }
    });
  }

  Future<bool> wifi() async {
    try {
      return await const MethodChannel(
            'tingshu/connection',
          ).invokeMethod<bool>('wifi') ??
          false;
    } catch (_) {
      return false;
    }
  }

  void options() {
    showModalBottomSheet<void>(
      context: context,
      builder: (c) {
        final store = c.watch<LocalStore>();
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text('收藏追更'),
                subtitle: Text('启动时至多每 6 小时检查一次，每本最多缓存 5 个新章节'),
              ),
              for (final item in [
                ('auto_updates', '自动检查'),
                ('wifi_only', '仅在 Wi-Fi 下检查和缓存'),
                ('cache_updates', '自动缓存新章节'),
              ])
                SwitchListTile(
                  title: Text(item.$2),
                  value: store.flag(item.$1, fallback: item.$1 == 'wifi_only'),
                  onChanged: (v) => store.setOption(item.$1, v),
                ),
            ],
          ),
        );
      },
    );
  }

  bool checking = false;
  final changes = <String, int>{};
  String? status;
  Future<void> check() async {
    if (checking) return;
    final store = context.read<LocalStore>();
    final router = context.read<SourceRouter>();
    setState(() {
      checking = true;
      status = null;
    });
    final restricted = store.flag('wifi_only', fallback: true);
    if (restricted && !await wifi()) {
      if (mounted) {
        setState(() {
          checking = false;
          status = '等待 Wi-Fi 连接，可在追更设置中调整';
        });
      }
      return;
    }
    await store.setOption('checked_at', DateTime.now().millisecondsSinceEpoch);
    var failed = 0, checked = 0;
    for (final f in store.favorites) {
      if (!mounted) return;
      if (f.source == 'import' ||
          !store.isSourceEnabled(f.source) ||
          SourceRegistry.visible([f.source]).isEmpty) {
        continue;
      }
      if (restricted && !await wifi()) break;
      try {
        final chapters = await router
            .chapters(f.toAlbum(), forceRefresh: true)
            .timeout(const Duration(seconds: 15));
        if (!mounted) return;
        if (chapters.isEmpty) {
          failed++;
          continue;
        }
        final old = store.baseline(f);
        if (old != null && old > 0 && chapters.length > old) {
          final delta = chapters.length - old + store.number('new_${f.key}');
          changes[f.key] = delta;
          await store.setOption('new_${f.key}', delta);
          if (store.flag('cache_updates')) {
            for (final chapter
                in chapters.skip(old).where((c) => !c.paid).take(5)) {
              if (!mounted || restricted && !await wifi()) break;
              try {
                final audio = await router.playUrl(f.toAlbum(), chapter);
                if (restricted && !await wifi()) break;
                await AudioCache.instance.prefetch(
                  key: AudioCache.keyFor(f.key, chapter.index),
                  audio: audio,
                );
              } catch (_) {}
            }
          }
        }
        if (old == null || chapters.length > old) {
          await store.setOption('total_${f.key}', chapters.length);
        }
        checked++;
      } catch (_) {
        failed++;
      }
    }
    if (mounted) {
      setState(() {
        checking = false;
        status =
            '已检查 $checked 本，${changes.length} 本更新${failed == 0 ? "" : "，$failed 本暂不可用"}';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(child: Text(status ?? '收藏追更', maxLines: 2, overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall)),
      TextButton(onPressed: checking ? null : check, child: Text(checking ? '检查中…' : '检查更新')),
      IconButton(tooltip: '追更设置', onPressed: options, icon: const Icon(Icons.settings_outlined)),
    ],
  );
}
