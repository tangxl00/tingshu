import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 目录只切换展示的区间，任何播放和标记操作都用完整队列的下标。
abstract final class ChapterRanges {
  static const size = 50;
  static bool enabled(int total) => total > 100;
  static int count(int total) => (total + size - 1) ~/ size;

  static int groupOf(int total, int index) =>
      enabled(total) && index >= 0 && index < total ? index ~/ size : 0;

  static String label(int total, int group) =>
      '${group * size + 1}-${math.min((group + 1) * size, total)}';

  static List<int> indices(int total, int group, {bool reversed = false}) {
    final grouped = enabled(total);
    final start = grouped ? group.clamp(0, count(total) - 1).toInt() * size : 0;
    final end = grouped ? math.min(start + size, total) : total;
    return List<int>.generate(
      end - start,
      (i) => reversed ? end - 1 - i : start + i,
      growable: false,
    );
  }
}

class ChapterRangeBar extends StatefulWidget {
  const ChapterRangeBar({
    super.key,
    required this.total,
    required this.selected,
    required this.onSelected,
    this.reversed = false,
  });

  final int total, selected;
  final bool reversed;
  final ValueChanged<int> onSelected;

  @override
  State<ChapterRangeBar> createState() => _ChapterRangeBarState();
}

class _ChapterRangeBarState extends State<ChapterRangeBar> {
  final _scroll = ScrollController();
  int get _count => ChapterRanges.count(widget.total);
  int _visualIndex(int n) => widget.reversed ? _count - 1 - n : n;

  @override
  void initState() {
    super.initState();
    _centerSelected();
  }

  @override
  void didUpdateWidget(ChapterRangeBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected ||
        oldWidget.total != widget.total ||
        oldWidget.reversed != widget.reversed) {
      _centerSelected();
    }
  }

  void _centerSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final p = _scroll.position;
      final target = (_visualIndex(widget.selected) + .5) * _width -
          p.viewportDimension / 2;
      _scroll.jumpTo(target.clamp(0.0, p.maxScrollExtent).toDouble());
    });
  }

  double get _width => 24 + MediaQuery.textScalerOf(context)
      .scale(13) * (widget.total.toString().length * 2 + 1) * .70;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ChapterRanges.enabled(widget.total)) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: 35 + MediaQuery.textScalerOf(context).scale(13),
      child: ListView.builder(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        itemExtent: _width,
        itemCount: _count,
        itemBuilder: (_, i) {
          final group = _visualIndex(i);
          final active = group == widget.selected;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Semantics(
              selected: active,
              child: TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: active ? colors.onPrimary : colors.onSurface,
                  backgroundColor: active
                      ? colors.primary
                      : colors.surfaceContainerHigh,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                ),
                onPressed: () => widget.onSelected(group),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    ChapterRanges.label(widget.total, group),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
