import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'chapter_ranges.dart';
import 'models.dart';
import 'storage.dart';
import 'widgets.dart';

Future<int?> pickChapter(
  BuildContext context,
  String book,
  List<AppChapter> list,
  int index,
) => showModalBottomSheet<int>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => ChapterPicker(book: book, list: list, index: index),
);

class ChapterPicker extends StatefulWidget {
  const ChapterPicker({
    super.key,
    required this.book,
    required this.list,
    required this.index,
  });
  final String book;
  final List<AppChapter> list;
  final int index;
  @override
  State<ChapterPicker> createState() => _ChapterPickerState();
}

class _ChapterPickerState extends State<ChapterPicker> {
  final scroll = ScrollController();
  late int block = ChapterRanges.groupOf(widget.list.length, widget.index);
  List<int> get result =>
      ChapterRanges.indices(widget.list.length, block, reversed: reverse);
  int? rangeStart;
  bool reverse = false;
  double extent = 70;
  @override
  void initState() {
    super.initState();
    locate();
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void locate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final pos = result.indexOf(widget.index);
      if (pos < 0) return;
      final offset =
          pos * extent - (scroll.position.viewportDimension - extent) / 2;
      scroll.jumpTo(
        offset.clamp(0.0, scroll.position.maxScrollExtent).toDouble(),
      );
    });
  }

  void selectGroup(int group) {
    setState(() => block = group);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final done = store.finished(widget.book);
    final media = MediaQuery.of(context);
    extent = 40 + media.textScaler.scale(30);
    final rows = result;
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: FractionallySizedBox(
        heightFactor: .88,
        child: SafeArea(
          child: Column(
            children: [
              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      selectGroup(ChapterRanges.groupOf(widget.list.length, widget.index));
                      locate();
                    },
                    child: const Text('定位'),
                  ),
                  Expanded(
                    child: Text(
                      rangeStart == null ? '章节列表' : '请选择结束章',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('完成'),
                  ),
                ],
              ),
              if (ChapterRanges.enabled(widget.list.length))
                ChapterRangeBar(
                  total: widget.list.length,
                  selected: block,
                  reversed: reverse,
                  onSelected: selectGroup,
                ),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: rangeStart == null
                          ? null
                          : () => setState(() => rangeStart = null),
                      child: Text(
                        rangeStart == null
                            ? '长按起始章，再点结束章可批量标记'
                            : '从第 ${rangeStart! + 1} 章开始 · 取消',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      reverse = !reverse;
                      selectGroup(reverse
                          ? ChapterRanges.groupOf(widget.list.length, widget.list.length - 1)
                          : 0);
                    },
                    child: Text(reverse ? '倒序' : '正序'),
                  ),
                ],
              ),
              Expanded(
                child: rows.isEmpty
                    ? const Center(child: Text('暂无章节'))
                    : ListView.builder(
                        controller: scroll,
                        itemExtent: extent,
                        itemCount: rows.length,
                        itemBuilder: (_, i) {
                          final n = rows[i], c = widget.list[n];
                          final heard = done.contains('${c.chapterId}');
                          return ListTile(
                            selected: n == widget.index,
                            selectedTileColor: Theme.of(context).colorScheme.primary.withValues(alpha: .09),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            leading: Text('${n + 1}'),
                            title: Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: c.durationSec == null
                                ? null
                                : Text(formatDuration(c.durationSec!)),
                            trailing: IconButton(
                              tooltip: heard ? '标为未听' : '标为已听',
                              onPressed: () => store.mark(widget.book, [
                                c.chapterId,
                              ], !heard),
                              icon: Icon(
                                heard
                                    ? Icons.check_circle
                                    : n == widget.index
                                    ? Icons.volume_up
                                    : Icons.circle_outlined,
                                size: 20,
                              ),
                            ),
                            onLongPress: () => setState(() => rangeStart = n),
                            onTap: () async {
                              final start = rangeStart;
                              if (start == null) {
                                Navigator.pop(context, n);
                                return;
                              }
                              final lo = start < n ? start : n,
                                  hi = start < n ? n : start;
                              final choice = await showDialog<bool>(
                                context: context,
                                builder: (c) => AlertDialog(
                                  title: Text('第 ${lo + 1} 至 ${hi + 1} 章'),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(c, false),
                                      child: const Text('标为未听'),
                                    ),
                                    FilledButton(
                                      onPressed: () => Navigator.pop(c, true),
                                      child: const Text('标为已听'),
                                    ),
                                  ],
                                ),
                              );
                              if (!mounted) return;
                              setState(() => rangeStart = null);
                              if (choice != null) {
                                await store.mark(
                                  widget.book,
                                  widget.list
                                      .getRange(lo, hi + 1)
                                      .map((c) => c.chapterId),
                                  choice,
                                );
                              }
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
