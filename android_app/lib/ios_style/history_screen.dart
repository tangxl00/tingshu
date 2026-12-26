import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'models.dart';
import 'playback_manager.dart';
import 'storage.dart';
import 'widgets.dart';

/// 从「我的」打开。直接读取已有历史，仍由 PlaybackManager 校验续听章节。
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  bool opening = false;

  Future<void> _resumeHistory(HistoryRecord history) async {
    if (opening) return;
    opening = true;
    try {
      final ok = await context.read<PlaybackManager>().openHistory(history);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (ok) {
        widget.onOpenPlayer();
      } else {
        Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => AlbumScreen(album: history.toAlbum()),
        ));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('恢复播放失败：$e')),
      );
    } finally {
      opening = false;
    }
  }

  Future<void> _confirmClear(LocalStore store) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('清空播放历史'),
        content: Text(
          '确定清空全部 ${store.histories.length} 条播放记录吗？'
          '清空后，书架内书籍的播放进度和已听标记会保留，未加入书架的书籍将失去这些信息。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('清空')),
        ],
      ),
    );
    if (confirmed == true && mounted) await store.clearHistories();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final histories = store.histories;
    return Scaffold(
      appBar: AppBar(
        title: const Text('听书历史'),
        actions: [
          TextButton(
            onPressed: histories.isEmpty ? null : () => _confirmClear(store),
            child: const Text('清空'),
          ),
        ],
      ),
      body: histories.isEmpty
          ? const EmptyView(icon: Icons.history, title: '暂无播放历史', message: '开始收听吧')
          : BookGrid(
              extraDetailLine: true,
              itemCount: histories.length,
              itemBuilder: (context, i) {
                final h = histories[i];
                return Dismissible(
                  key: ValueKey('${h.key}-${h.updatedAt}'),
                  background: Container(color: Theme.of(context).colorScheme.errorContainer),
                  onDismissed: (_) => store.deleteHistory(h.key),
                  child: BookTile(
                    album: h.toAlbum(),
                    detail: '${h.chapterTitle}\n${h.chapterProgressText} · ${h.progressLabel}',
                    onTap: () => _resumeHistory(h),
                  ),
                );
              },
            ),
    );
  }
}
