import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'playback_manager.dart';
import 'storage.dart';

void showPlayerSettings(BuildContext context) {
  final pm = context.read<PlaybackManager>();
  final store = context.read<LocalStore>();
  var rewind = store.rewind;
  var step = store.step;
  var seconds = store.number('rewind_seconds');
  var normalize = store.flag('normalize'),
      silence = store.flag('skip_silence');
  final album = pm.currentAlbum;
  var intro = pm.skipIntro.toDouble();
  var outro = pm.skipOutro.toDouble();
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (builderContext, setState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ListView(
            shrinkWrap: true,
            children: [
              Text('播放器设置', style: Theme.of(context).textTheme.titleLarge),
              SwitchListTile(
                title: const Text('续听自动回退'),
                subtitle: const Text('暂停超过 30 秒后，按间隔回退 3–30 秒'),
                value: rewind,
                onChanged: (v) => setState(() => rewind = v),
              ),
              ListTile(
                title: const Text('快进 / 后退'),
                trailing: DropdownButton<int>(
                  value: step,
                  items: [
                    for (final n in [5, 10, 15, 30, 60])
                      DropdownMenuItem(value: n, child: Text('$n 秒')),
                  ],
                  onChanged: (n) => setState(() => step = n!),
                ),
              ),
              if (rewind)
                ListTile(
                  title: const Text('回退时长'),
                  trailing: DropdownButton<int>(
                    value: seconds,
                    items: [
                      for (final s in [0, 3, 5, 10, 15, 20, 30])
                        DropdownMenuItem(
                          value: s,
                          child: Text(s == 0 ? '自动' : '$s 秒'),
                        ),
                    ],
                    onChanged: (s) => setState(() => seconds = s!),
                  ),
                ),
              SwitchListTile(
                title: const Text('音量均衡'),
                value: normalize,
                onChanged: (v) => setState(() => normalize = v),
              ),
              SwitchListTile(
                title: const Text('缩短长静音'),
                subtitle: const Text('实验功能，可能影响进度显示。长按播放键可临时加速。'),
                value: silence,
                onChanged: (v) => setState(() => silence = v),
              ),
              if (album == null)
                const Text('开始播放后，可单独设置本书片头和片尾。')
              else ...[
              Text(album.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text('片头跳过：${intro.toInt()} 秒'),
              Slider(
                value: intro,
                max: 300,
                divisions: 30,
                onChanged: (v) => setState(() => intro = v),
              ),
              Text('片尾跳过：${outro.toInt()} 秒'),
              Slider(
                value: outro,
                max: 300,
                divisions: 30,
                onChanged: (v) => setState(() => outro = v),
              ),
              ],
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () {
                  store.setOption('auto_rewind', rewind);
                  store.setOption('rewind_seconds', seconds);
                  store.setOption('normalize', normalize);
                  store.setOption('skip_silence', silence);
                  pm.applyFilters().then((ok) {
                    if (!ok && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('设备暂不支持此音频滤镜')),
                      );
                    }
                  });
                  store.setOption('seek_step', step);
                  if (album != null && pm.currentAlbum?.key == album.key) {
                    pm.setIntroSkip(intro.toInt());
                    pm.setOutroSkip(outro.toInt());
                  }
                  Navigator.of(sheetContext).pop();
                },
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
