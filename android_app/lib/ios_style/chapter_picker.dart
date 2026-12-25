import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'listening.dart';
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
  final field = TextEditingController();
  late List<int> result = matchChapters(widget.list, '');
  int? block, rangeStart;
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
    field.dispose();
    super.dispose();
  }

  void locate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      final pos = result.indexOf(widget.index);
      final offset =
          pos * extent - (scroll.position.viewportDimension - extent) / 2;
      scroll.jumpTo(
        offset.clamp(0.0, scroll.position.maxScrollExtent).toDouble(),
      );
    });
  }

  void filter({int? group, bool reset = false}) {
    if (group != null || reset) field.clear();
    setState(() {
      block = group;
      result = matchChapters(widget.list, field.text);
      if (group != null) result = result.skip(group * 100).take(100).toList();
      if (reverse) result = result.reversed.toList();
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final done = store.finished(widget.book);
    final media = MediaQuery.of(context);
    extent = 40 + media.textScaler.scale(30);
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
                      filter(reset: true);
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
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: field,
                  onChanged: (_) => filter(),
                  onSubmitted: (_) {
                    if (result.length == 1) {
                      Navigator.pop(context, result.first);
                    }
                  },
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: '输入章号或章节名',
                    suffixIcon: field.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () => filter(reset: true),
                          )
                        : TextButton(
                            onPressed: () {
                              reverse = !reverse;
                              filter(group: block);
                            },
                            child: Text(reverse ? '倒序' : '正序'),
                          ),
                  ),
                ),
              ),
              if (widget.list.length > 100 && media.viewInsets.bottom == 0)
                SizedBox(
                  height: 56,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemCount: (widget.list.length / 100).ceil(),
                    itemBuilder: (_, n) => Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: ChoiceChip(
                        label: Text(
                          '${n * 100 + 1}–${((n + 1) * 100).clamp(0, widget.list.length)}',
                        ),
                        selected: block == n,
                        onSelected: (v) =>
                            filter(group: v ? n : null, reset: !v),
                      ),
                    ),
                  ),
                ),
              if (media.viewInsets.bottom == 0)
                TextButton(
                  onPressed: rangeStart == null
                      ? null
                      : () => setState(() => rangeStart = null),
                  child: Text(
                    rangeStart == null
                        ? '长按起始章，再点结束章可批量标记'
                        : '从第 ${rangeStart! + 1} 章开始 · 取消',
                  ),
                ),
              Expanded(
                child: result.isEmpty
                    ? const Center(child: Text('没有符合的章节'))
                    : ListView.builder(
                        controller: scroll,
                        itemExtent: extent,
                        itemCount: result.length,
                        itemBuilder: (_, i) {
                          final n = result[i], c = widget.list[n];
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
