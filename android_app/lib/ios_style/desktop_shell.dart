import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_meta.dart';
import '../services/feedback_service.dart';
import 'cache_cleaner.dart';
import 'desktop_tray.dart';
import 'disclaimer_screen.dart';
import 'mine_screen.dart';
import 'models.dart';
import 'playback_manager.dart';
import 'player_screen.dart';
import 'recommendation_service.dart';
import 'source_manage_screen.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';
import 'widgets.dart';

/// Windows 桌面专用外壳：深色左导航 + 顶栏 + 桌面定制内容页 + 底部全局播放条。
/// 4 屏完全按 PC端UI效果图.html 重做，不套移动端页面；仅 Windows 使用，
/// 移动端仍走 app.dart 里的 HomeShell，行为完全不变。
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _TogglePlayIntent extends Intent {
  const _TogglePlayIntent();
}

class _SeekBackIntent extends Intent {
  const _SeekBackIntent();
}

class _SeekForwardIntent extends Intent {
  const _SeekForwardIntent();
}

class _PrevChapterIntent extends Intent {
  const _PrevChapterIntent();
}

class _NextChapterIntent extends Intent {
  const _NextChapterIntent();
}

class _FocusSearchIntent extends Intent {
  const _FocusSearchIntent();
}

class _FocusChaptersIntent extends Intent {
  const _FocusChaptersIntent();
}

class _DesktopShellState extends State<DesktopShell> {
  int _tab = 1;
  AppAlbum? _detailAlbum;
  final FocusNode _searchFocus = FocusNode();

  /// 打开内嵌专辑详情双栏（主区），底部播放条常驻。
  void _openAlbum(AppAlbum album) {
    setState(() => _detailAlbum = album);
  }

  /// 「章节」/ Ctrl+L：聚焦当前播放专辑的章节主区；无播放则回发现页。
  void _openPlayer() {
    final album = _detailAlbum ?? context.read<PlaybackManager>().currentAlbum;
    if (album != null) {
      setState(() => _detailAlbum = album);
    } else {
      setState(() {
        _detailAlbum = null;
        _tab = 1;
      });
    }
  }

  void _closeDetail() => setState(() => _detailAlbum = null);

  @override
  void dispose() {
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.space): _TogglePlayIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _SeekBackIntent(),
        SingleActivator(LogicalKeyboardKey.arrowRight): _SeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): _PrevChapterIntent(),
        SingleActivator(LogicalKeyboardKey.arrowDown): _NextChapterIntent(),
        SingleActivator(LogicalKeyboardKey.keyF, control: true): _FocusSearchIntent(),
        SingleActivator(LogicalKeyboardKey.keyL, control: true): _FocusChaptersIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _TogglePlayIntent: CallbackAction<_TogglePlayIntent>(
            onInvoke: (_) => context.read<PlaybackManager>().togglePlayPause(),
          ),
          _SeekBackIntent: CallbackAction<_SeekBackIntent>(
            onInvoke: (_) => context.read<PlaybackManager>().seekRelative(-15000),
          ),
          _SeekForwardIntent: CallbackAction<_SeekForwardIntent>(
            onInvoke: (_) => context.read<PlaybackManager>().seekRelative(15000),
          ),
          _PrevChapterIntent: CallbackAction<_PrevChapterIntent>(
            onInvoke: (_) => context.read<PlaybackManager>().previousChapter(),
          ),
          _NextChapterIntent: CallbackAction<_NextChapterIntent>(
            onInvoke: (_) => context.read<PlaybackManager>().nextChapter(),
          ),
          _FocusSearchIntent: CallbackAction<_FocusSearchIntent>(
            onInvoke: (_) {
              setState(() {
                _detailAlbum = null;
                _tab = 1;
              });
              _searchFocus.requestFocus();
            },
          ),
          _FocusChaptersIntent: CallbackAction<_FocusChaptersIntent>(
            onInvoke: (_) => _openPlayer(),
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _DesktopNav(
                        selected: _tab,
                        onSelect: (i) => setState(() => _tab = i),
                      ),
                      Expanded(
                        child: Column(
                          children: [
                            _DesktopTopBar(
                              focusNode: _searchFocus,
                              onSearch: (kw) => _doSearch(kw),
                            ),
                            Expanded(
                              child: _detailAlbum != null
                                  ? DesktopAlbumPage(
                                      album: _detailAlbum!,
                                      onBack: _closeDetail,
                                    )
                                  : IndexedStack(
                                      index: _tab,
                                      children: [
                                        DesktopShelfPage(
                                          onOpenAlbum: _openAlbum,
                                          onOpenPlayer: _openPlayer,
                                        ),
                                        DesktopDiscoverPage(
                                          searchFocus: _searchFocus,
                                          onOpenAlbum: _openAlbum,
                                        ),
                                        DesktopHotPage(onOpenAlbum: _openAlbum),
                                        DesktopMinePage(
                                            onOpenShelf: () => setState(() => _tab = 0)),
                                      ],
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                DesktopPlayerBar(onOpenPlayer: _openPlayer),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Ctrl+F / 顶栏搜索 → 切到发现页并带入关键词。
  void _doSearch(String keyword) {
    setState(() {
      _detailAlbum = null;
      _tab = 1;
    });
    // 通过 ValueNotifier 广播给发现页（IndexedStack 内页面常驻）。
    DesktopSearchBus.keyword.value = keyword;
  }
}

/// 顶栏搜索 → 发现页的轻量广播（避免重建 IndexedStack 子树）。
class DesktopSearchBus {
  static final ValueNotifier<String> keyword = ValueNotifier<String>('');
}

/// 顶栏音源下拉 → 发现页的轻量广播。
class DesktopSourceBus {
  static final ValueNotifier<String> source =
      ValueNotifier<String>(SourceRegistry.bili);
}

/// 桌面封面：铺满容器；无 URL / 加载失败时按书名生成渐变色块 + 首字。
class DesktopCover extends StatelessWidget {
  const DesktopCover({
    super.key,
    required this.url,
    required this.title,
    this.radius = 8,
    this.fit = BoxFit.cover,
  });

  final String? url;
  final String title;
  final double radius;
  final BoxFit fit;

  static const _palette = <List<Color>>[
    [Color(0xFF5B7FE0), Color(0xFF8EA9F5)],
    [Color(0xFF2F9E8F), Color(0xFF6FD0C3)],
    [Color(0xFFD98A3D), Color(0xFFF3C188)],
    [Color(0xFF8B5FC4), Color(0xFFC3A0EC)],
    [Color(0xFFD65780), Color(0xFFF0A0BC)],
    [Color(0xFF3E7CB1), Color(0xFF7FB6E0)],
  ];

  Widget _fallback(BuildContext context) {
    final t = title.trim();
    final hash = t.isEmpty ? 0 : t.hashCode & 0x7fffffff;
    final pair = _palette[hash % _palette.length];
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: pair,
        ),
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: t.isEmpty
          ? const Icon(Icons.auto_stories, color: Colors.white, size: 28)
          : Text(
              t.substring(0, 1).toUpperCase(),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 30,
                fontWeight: FontWeight.bold,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final value = url;
    if (value == null ||
        value.isEmpty ||
        (!value.startsWith('http://') && !value.startsWith('https://'))) {
      return _fallback(context);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: CachedNetworkImage(
        imageUrl: value,
        width: double.infinity,
        height: double.infinity,
        fit: fit,
        placeholder: (_, __) => _fallback(context),
        errorWidget: (_, __, ___) => _fallback(context),
      ),
    );
  }
}

/// 深色左导航：品牌 + 4 tab + 快捷区 + 底部版本。
class _DesktopNav extends StatelessWidget {
  const _DesktopNav({required this.selected, required this.onSelect});

  final int selected;
  final ValueChanged<int> onSelect;

  static const _items = <(IconData, IconData, String)>[
    (Icons.menu_book_outlined, Icons.menu_book, '书架'),
    (Icons.explore_outlined, Icons.explore, '发现'),
    (Icons.local_fire_department_outlined, Icons.local_fire_department, '热播'),
    (Icons.person_outline, Icons.person, '我的'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 196,
      color: const Color(0xFF1F2430),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 20),
          Row(
            children: [
              const SizedBox(width: 18),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset('assets/logo.png', width: 32, height: 32),
              ),
              const SizedBox(width: 10),
              const Text('听书',
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600)),
            ],
          ),
          const SizedBox(height: 26),
          for (var i = 0; i < _items.length; i++)
            _navItem(i, _items[i].$1, _items[i].$2, _items[i].$3),
          const SizedBox(height: 22),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20),
            child: Text('快捷',
                style: TextStyle(color: Color(0xFF7C869C), fontSize: 11, letterSpacing: 1)),
          ),
          const SizedBox(height: 8),
          _navItem(4, Icons.queue_music_outlined, Icons.queue_music, '播放队列'),
          _navItem(5, Icons.file_download_outlined, Icons.file_download, '本地导入'),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
            child: Text('v${AppMeta.version} · Windows x64',
                style: const TextStyle(color: Color(0xFF7C869C), fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _navItem(int index, IconData icon, IconData activeIcon, String label) {
    final on = selected == index;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          if (index < 4) {
            onSelect(index);
          } else if (index == 4) {
            // 播放队列：打开播放器章节页
            onSelect(1);
          } else {
            // 本地导入：跳书架（书架页保留导入入口）
            onSelect(0);
          }
        },
        child: Container(
          height: 42,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: on ? const Color(0xFF2E3866) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(on ? activeIcon : icon,
                  size: 19, color: on ? Colors.white : const Color(0xFFAEB6C8)),
              const SizedBox(width: 12),
              Text(label,
                  style: TextStyle(
                      color: on ? Colors.white : const Color(0xFFAEB6C8),
                      fontSize: 13,
                      fontWeight: on ? FontWeight.w600 : FontWeight.normal)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 顶栏：搜索框 + 音源下拉 + 刷新。搜索按回车广播到发现页。
class _DesktopTopBar extends StatefulWidget {
  const _DesktopTopBar({required this.focusNode, required this.onSearch});

  final FocusNode focusNode;
  final ValueChanged<String> onSearch;

  @override
  State<_DesktopTopBar> createState() => _DesktopTopBarState();
}

class _DesktopTopBarState extends State<_DesktopTopBar> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Container(
      height: 52,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          SizedBox(
            width: 320,
            child: TextField(
              key: const ValueKey('desktop_search_field'),
              focusNode: widget.focusNode,
              controller: controller,
              textInputAction: TextInputAction.search,
              onSubmitted: (v) {
                if (v.trim().isNotEmpty) widget.onSearch(v.trim());
              },
              decoration: InputDecoration(
                hintText: '搜索书名 / 作者 / 主播',
                prefixIcon: const Icon(Icons.search, size: 18),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Theme.of(context).dividerColor),
                ),
              ),
            ),
          ),
          const Spacer(),
          PopupMenuButton<String>(
            key: const ValueKey('desktop_top_source'),
            onSelected: (s) => DesktopSourceBus.source.value = s,
            itemBuilder: (_) => SourceRegistry.discoverSources
                .map((s) => PopupMenuItem<String>(
                      value: s,
                      child: Text(SourceRegistry.displayName(s)),
                    ))
                .toList(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).dividerColor),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ValueListenableBuilder<String>(
                    valueListenable: DesktopSourceBus.source,
                    builder: (_, src, __) => Text(
                      SourceRegistry.displayName(src),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down, size: 16),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('desktop_top_refresh'),
            tooltip: '刷新',
            onPressed: () => DesktopRefreshBus.refresh.value++,
            icon: const Icon(Icons.refresh, size: 18),
          ),
        ],
      ),
    );
  }
}

/// 顶栏刷新广播。
class DesktopRefreshBus {
  static final ValueNotifier<int> refresh = ValueNotifier<int>(0);
}

/// 通用：桌面 4 列卡片网格。
class DesktopAlbumGrid extends StatelessWidget {
  const DesktopAlbumGrid({
    super.key,
    required this.albums,
    required this.onOpenAlbum,
    this.ranks = false,
  });

  final List<AppAlbum> albums;
  final ValueChanged<AppAlbum> onOpenAlbum;
  final bool ranks;

  @override
  Widget build(BuildContext context) {
    if (albums.isEmpty) {
      return const Center(child: Text('暂无内容'));
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 4,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
        childAspectRatio: 0.78,
      ),
      itemCount: albums.length,
      itemBuilder: (context, i) {
        final a = albums[i];
        return _gridCard(context, a, i);
      },
    );
  }

  Widget _gridCard(BuildContext context, AppAlbum album, int index) {
    return InkWell(
      onTap: () => onOpenAlbum(album),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).dividerColor),
          borderRadius: BorderRadius.circular(10),
          color: Theme.of(context).colorScheme.surface,
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                alignment: Alignment.topLeft,
                children: [
                  Positioned.fill(
                    child: DesktopCover(url: album.coverUrl, title: album.title, radius: 0),
                  ),
                  if (ranks)
                    Container(
                      margin: const EdgeInsets.all(6),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text('${index + 1}',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
              child: Text(album.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
              child: Text(
                [album.author, if (album.chapterCount != null) '${album.chapterCount} 集']
                    .whereType<String>()
                    .join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 桌面发现页：音源下拉 + 三段胶囊 + 4列网格；顶栏搜索广播驱动搜索结果。
class DesktopDiscoverPage extends StatefulWidget {
  const DesktopDiscoverPage({
    super.key,
    required this.searchFocus,
    required this.onOpenAlbum,
  });

  final FocusNode searchFocus;
  final ValueChanged<AppAlbum> onOpenAlbum;

  @override
  State<DesktopDiscoverPage> createState() => _DesktopDiscoverPageState();
}

class _DesktopDiscoverPageState extends State<DesktopDiscoverPage> {
  String _source = DesktopSourceBus.source.value;
  String _categoryId = 'hot';
  List<AppAlbum> _albums = [];
  bool _loading = false;
  String? _error;
  bool _searchMode = false;
  String _keyword = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    DesktopSearchBus.keyword.addListener(_onKeyword);
    DesktopRefreshBus.refresh.addListener(_onRefresh);
    DesktopSourceBus.source.addListener(_onSource);
  }

  @override
  void dispose() {
    DesktopSearchBus.keyword.removeListener(_onKeyword);
    DesktopRefreshBus.refresh.removeListener(_onRefresh);
    DesktopSourceBus.source.removeListener(_onSource);
    super.dispose();
  }

  void _onSource() {
    final src = DesktopSourceBus.source.value;
    if (src == _source) return;
    final cats = DiscoverCatalog.categories(src);
    setState(() {
      _source = src;
      _searchMode = false;
      DesktopSearchBus.keyword.value = '';
      _categoryId = cats.isNotEmpty ? cats.first.id : 'recommend';
    });
    _load();
  }

  void _onKeyword() {
    final kw = DesktopSearchBus.keyword.value;
    if (kw.isEmpty) return;
    setState(() {
      _keyword = kw;
      _searchMode = true;
    });
    _load();
  }

  void _onRefresh() {
    if (!mounted) return;
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final router = context.read<SourceRouter>();
      final List<AppAlbum> items;
      if (_searchMode) {
        items = await router.search(_source, _keyword);
      } else {
        final r = await router.discoverCategory(_source, _categoryId, page: 1);
        items = r.items;
      }
      if (!mounted) return;
      setState(() {
        _albums = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _albums = [];
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = DiscoverCatalog.groups(_source);
    return Column(
      children: [
        // 分组胶囊（音源下拉已上移到顶栏）
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
          child: Row(
            children: [
              for (final g in groups) ...[
                PopupMenuButton<String>(
                  onSelected: (id) {
                    setState(() => _categoryId = id);
                    _load();
                  },
                  itemBuilder: (_) => g.categories
                      .map((c) => PopupMenuItem<String>(
                            value: c.id,
                            child: Text(c.name),
                          ))
                      .toList(),
                  child: _capsule(g.name, Colors.teal, false),
                ),
                const SizedBox(width: 10),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
          child: Row(
            children: [
              Text(
                _searchMode ? '搜索结果 · $_keyword' : '热门推荐',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              Text(
                '${SourceRegistry.displayName(_source)} · ${_searchMode ? _keyword : '推荐'}',
                style: TextStyle(
                    fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
          ),
        Expanded(
          child: _loading && _albums.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : DesktopAlbumGrid(albums: _albums, onOpenAlbum: widget.onOpenAlbum),
        ),
      ],
    );
  }

  Widget _capsule(String label, Color color, bool selected) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: selected ? color.withValues(alpha: 0.12) : color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(label,
          style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w500)),
    );
  }
}

/// 桌面热播页：4 榜单 tab + 4列网格 + 排名角标。
class DesktopHotPage extends StatefulWidget {
  const DesktopHotPage({super.key, required this.onOpenAlbum});

  final ValueChanged<AppAlbum> onOpenAlbum;

  @override
  State<DesktopHotPage> createState() => _DesktopHotPageState();
}

class _DesktopHotPageState extends State<DesktopHotPage> {
  int _selected = 0;
  List<AppAlbum> _albums = [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    DesktopRefreshBus.refresh.addListener(_onRefresh);
  }

  @override
  void dispose() {
    DesktopRefreshBus.refresh.removeListener(_onRefresh);
    super.dispose();
  }

  void _onRefresh() {
    if (!mounted) return;
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tab = RecommendationService.rankTabs[_selected];
      final router = context.read<SourceRouter>();
      final r = await router.discoverCategory(
        SourceRegistry.tingyou,
        tab.section,
        page: 1,
      );
      final items = tab.filtersFinished
          ? RecommendationService.finishedOnly(r.items)
          : r.items;
      if (!mounted) return;
      setState(() {
        _albums = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _albums = [];
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              for (var i = 0; i < RecommendationService.rankTabs.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(RecommendationService.rankTabs[i].title),
                    selected: i == _selected,
                    onSelected: (_) {
                      if (i == _selected) return;
                      setState(() => _selected = i);
                      _load();
                    },
                  ),
                ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
          ),
        Expanded(
          child: _loading && _albums.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : DesktopAlbumGrid(
                  albums: _albums,
                  onOpenAlbum: widget.onOpenAlbum,
                  ranks: true,
                ),
        ),
      ],
    );
  }
}

/// 桌面专辑详情 / 播放器：主区内嵌双栏，左封面 + 控制 + 进度 + 工具，右章节常驻。
class DesktopAlbumPage extends StatefulWidget {
  const DesktopAlbumPage({
    super.key,
    required this.album,
    required this.onBack,
  });

  final AppAlbum album;
  final VoidCallback onBack;

  @override
  State<DesktopAlbumPage> createState() => _DesktopAlbumPageState();
}

class _DesktopAlbumPageState extends State<DesktopAlbumPage> {
  List<AppChapter> _chapters = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final router = context.read<SourceRouter>();
      final chapters = await router.chapters(widget.album);
      if (!mounted) return;
      setState(() {
        _chapters = chapters;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _play(int index) async {
    if (_chapters.isEmpty) return;
    await context.read<PlaybackManager>().playQueue(
          album: widget.album,
          chapters: _chapters,
          start: index.clamp(0, _chapters.length - 1),
        );
  }

  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 360,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: '返回',
                        onPressed: widget.onBack,
                        icon: const Icon(Icons.arrow_back),
                      ),
                      const Text('专辑详情',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  AspectRatio(
                    aspectRatio: 1,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: DesktopCover(
                        url: widget.album.coverUrl,
                        title: widget.album.title,
                        radius: 12,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(widget.album.title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(
                    [widget.album.author,
                      if (widget.album.chapterCount != null) '${widget.album.chapterCount} 集',
                      SourceRegistry.displayName(widget.album.source)]
                        .whereType<String>()
                        .join(' · '),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: '上一章',
                        onPressed: pm.previousChapter,
                        icon: const Icon(Icons.skip_previous, size: 26),
                      ),
                      IconButton(
                        tooltip: pm.isPlaying ? '暂停' : '播放',
                        onPressed: pm.togglePlayPause,
                        icon: Icon(
                            pm.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill,
                            size: 44),
                      ),
                      IconButton(
                        tooltip: '下一章',
                        onPressed: pm.nextChapter,
                        icon: const Icon(Icons.skip_next, size: 26),
                      ),
                    ],
                  ),
                  if (pm.hasMedia) ...[
                    const SizedBox(height: 6),
                    Slider(
                      value: pm.durationMs > 0
                          ? (pm.positionMs.clamp(0, pm.durationMs)).toDouble()
                          : 0,
                      max: pm.durationMs > 0 ? pm.durationMs.toDouble() : 1,
                      onChanged: pm.durationMs > 0
                          ? (v) => pm.seek(v.toInt())
                          : null,
                    ),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _detailSpeedChip(context, pm),
                      _detailSleepChip(context, pm),
                      _detailToolChip('片头片尾', () => _showClipSheet(context, pm)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Row(
                  children: [
                    const Text('章节',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 8),
                    Text('${_chapters.length} 集',
                        style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  ],
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_error!,
                      style: const TextStyle(color: Colors.red, fontSize: 12)),
                ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView.builder(
                        itemCount: _chapters.length,
                        itemBuilder: (context, i) {
                          final c = _chapters[i];
                          final isCurrent = pm.hasMedia &&
                              pm.currentAlbum?.key == widget.album.key &&
                              pm.currentChapterIdx == i;
                          return ListTile(
                            leading: CircleAvatar(
                              radius: 14,
                              backgroundColor: isCurrent
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(context).colorScheme.surfaceContainerHighest,
                              child: Text('${i + 1}',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: isCurrent
                                          ? Theme.of(context).colorScheme.onPrimary
                                          : null)),
                            ),
                            title: Text(c.title,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: c.durationSec == null
                                ? null
                                : Text(_fmtDuration(c.durationSec!)),
                            selected: isCurrent,
                            onTap: () => _play(i),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _detailToolChip(String label, VoidCallback onTap) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(label, style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  Widget _detailSpeedChip(BuildContext context, PlaybackManager pm) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              children: [0.75, 1.0, 1.25, 1.5, 2.0, 3.0].map((sp) {
                return ChoiceChip(
                  label: Text('${sp.toString()}x'),
                  selected: (pm.speed - sp).abs() < 0.01,
                  onSelected: (_) {
                    pm.setSpeed(sp);
                    Navigator.of(sheetContext).pop();
                  },
                );
              }).toList(),
            ),
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text('倍速 ${pm.speed.toStringAsFixed(1)}x',
            style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  Widget _detailSleepChip(BuildContext context, PlaybackManager pm) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('睡眠定时')),
              for (final entry in <SleepMode, String>{
                SleepMode.off: '关闭',
                SleepMode.chapterEnd: '本章结束',
                SleepMode.minutes15: '15 分钟',
                SleepMode.minutes30: '30 分钟',
                SleepMode.minutes45: '45 分钟',
                SleepMode.minutes60: '60 分钟',
              }.entries)
                ListTile(
                  title: Text(entry.value),
                  trailing: pm.sleepConfig.mode == entry.key
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    pm.applySleepTimer(SleepConfig(mode: entry.key));
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        ),
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text('定时', style: TextStyle(fontSize: 12)),
      ),
    );
  }

  void _showClipSheet(BuildContext context, PlaybackManager pm) {
    var intro = pm.skipIntro.toDouble();
    var outro = pm.skipOutro.toDouble();
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (builderContext, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('片头跳过：${intro.toInt()} 秒'),
                Slider(
                  value: intro,
                  max: 300,
                  divisions: 30,
                  onChanged: (v) => setSheetState(() => intro = v),
                ),
                Text('片尾跳过：${outro.toInt()} 秒'),
                Slider(
                  value: outro,
                  max: 300,
                  divisions: 30,
                  onChanged: (v) => setSheetState(() => outro = v),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    pm.setIntroSkip(intro.toInt());
                    pm.setOutroSkip(outro.toInt());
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

  String _fmtDuration(int sec) {
    final m = sec ~/ 60;
    final s = sec % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

/// 桌面书架页：收藏 / 历史 tab + 列表 / 九宫格切换。
class DesktopShelfPage extends StatefulWidget {
  const DesktopShelfPage({
    super.key,
    required this.onOpenAlbum,
    required this.onOpenPlayer,
  });

  final ValueChanged<AppAlbum> onOpenAlbum;
  final VoidCallback onOpenPlayer;

  @override
  State<DesktopShelfPage> createState() => _DesktopShelfPageState();
}

class _DesktopShelfPageState extends State<DesktopShelfPage> {
  int _tab = 0;
  int _layout = 0; // 0 列表 / 1 九宫格

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              SegmentedButton<int>(
                segments: [
                  ButtonSegment(value: 0, label: Text('收藏 (${store.favorites.length})')),
                  ButtonSegment(value: 1, label: Text('历史 (${store.histories.length})')),
                ],
                selected: {_tab},
                onSelectionChanged: (s) => setState(() => _tab = s.first),
              ),
              const Spacer(),
              IconButton(
                tooltip: '列表',
                onPressed: () => setState(() => _layout = 0),
                icon: Icon(Icons.list,
                    color: _layout == 0 ? Theme.of(context).colorScheme.primary : null),
              ),
              IconButton(
                tooltip: '九宫格',
                onPressed: () => setState(() => _layout = 1),
                icon: Icon(Icons.grid_view,
                    color: _layout == 1 ? Theme.of(context).colorScheme.primary : null),
              ),
            ],
          ),
        ),
        Expanded(
          child: _tab == 0
              ? _favorites(context, store)
              : _histories(context, store),
        ),
      ],
    );
  }

  Widget _favorites(BuildContext context, LocalStore store) {
    if (store.favorites.isEmpty) {
      return const EmptyView(
          icon: Icons.menu_book, title: '还没有收藏', message: '在发现页浏览并收藏书籍');
    }
    if (_layout == 1) {
      return DesktopAlbumGrid(
        albums: [for (final f in store.favorites) f.toAlbum()],
        onOpenAlbum: widget.onOpenAlbum,
      );
    }
    return ListView.builder(
      itemCount: store.favorites.length,
      itemBuilder: (context, i) {
        final f = store.favorites[i];
        final history = store.historyFor(f.key);
        return ListTile(
          leading: SizedBox(
            width: 64,
            height: 64,
            child: DesktopCover(url: f.coverUrl, title: f.title, radius: 7),
          ),
          title: Text(f.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            history == null ? '未开始' : history.chapterProgressText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => widget.onOpenAlbum(f.toAlbum()),
        );
      },
    );
  }

  Widget _histories(BuildContext context, LocalStore store) {
    if (store.histories.isEmpty) {
      return const EmptyView(icon: Icons.history, title: '还没有收听记录');
    }
    if (_layout == 1) {
      return DesktopAlbumGrid(
        albums: [for (final h in store.histories) h.toAlbum()],
        onOpenAlbum: widget.onOpenAlbum,
      );
    }
    return ListView.builder(
      itemCount: store.histories.length,
      itemBuilder: (context, i) {
        final h = store.histories[i];
        final album = h.toAlbum();
        return ListTile(
          leading: SizedBox(
            width: 64,
            height: 64,
            child: DesktopCover(url: h.coverUrl, title: h.albumTitle, radius: 7),
          ),
          title: Text(h.albumTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(h.chapterProgressText,
              maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: TextButton(
            onPressed: () async {
              await _resume(h, album);
              widget.onOpenPlayer();
            },
            child: const Text('继续听'),
          ),
          onTap: () => widget.onOpenAlbum(album),
        );
      },
    );
  }

  Future<void> _resume(HistoryRecord h, AppAlbum album) async {
    try {
      final router = context.read<SourceRouter>();
      final chapters = await router.chapters(album);
      if (chapters.isEmpty || !mounted) return;
      var pos = 0;
      for (var i = 0; i < chapters.length; i++) {
        if (chapters[i].index == h.chapterIdx) {
          pos = i;
          break;
        }
      }
      await context.read<PlaybackManager>().playQueue(
            album: album,
            chapters: chapters,
            start: pos,
            startPosMs: h.positionMs,
          );
    } catch (_) {
      // 桌面静默失败，不弹 snack；章节列表常驻可重试。
    }
  }
}

/// 桌面我的页：外观 / 音源管理 / 缓存 / 反馈 / 关于；隐藏应用图标与检查更新。
class DesktopMinePage extends StatefulWidget {
  const DesktopMinePage({super.key, required this.onOpenShelf});

  final VoidCallback onOpenShelf;

  @override
  State<DesktopMinePage> createState() => _DesktopMinePageState();
}

class _DesktopMinePageState extends State<DesktopMinePage> {
  int _cacheBytes = 0;

  @override
  void initState() {
    super.initState();
    _refreshCache();
  }

  Future<void> _refreshCache() async {
    final size = await CacheCleaner.instance.cacheSizeBytes();
    if (mounted) setState(() => _cacheBytes = size);
  }

  Future<void> _clearCache() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理缓存'),
        content: const Text('将清理临时缓存（音频预取、封面图片），不影响离线下载与收听记录。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清理')),
        ],
      ),
    );
    if (confirmed != true) return;
    final freed = await CacheCleaner.instance.clear();
    await CacheCleaner.instance.saveLastClear(freed);
    await _refreshCache();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      children: [
        Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset('assets/logo.png', width: 48, height: 48),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('听书 · PC 版',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                Text('Windows x64 · 免安装单文件 · v${AppMeta.version}',
                    style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),
        _mineRow(context, Icons.brightness_6, '外观模式', '跟随系统', () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const ThemePickerScreen(),
            ),
          );
        }),
        _mineRow(context, Icons.source, '音源管理', 'B站 / 听友 / 悦听 / 儿童', () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const SourceManageScreen(),
            ),
          );
        }),
        _mineRow(context, Icons.cleaning_services, '清理缓存',
            CacheCleaner.formatBytes(_cacheBytes), _clearCache),
        _mineRow(context, Icons.feedback_outlined, '建议反馈', '', () async {
          await showDialog<void>(
            context: context,
            builder: (_) => const DesktopFeedbackDialog(),
          );
        }),
        _mineRow(context, Icons.description_outlined, '免责声明', '', () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const DisclaimerScreen(),
            ),
          );
        }),
        _mineRow(context, Icons.info_outline, '关于', 'v${AppMeta.version}', () {
          showAboutDialog(
            context: context,
            applicationName: '听书',
            applicationVersion: AppMeta.version,
          );
        }),
        _mineRow(context, Icons.power_settings_new, '退出程序', '', () {
          DesktopTrayService.instance.exitApp();
        }),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Text(
            'PC 端功能说明\n'
            '关闭窗口会缩到系统托盘并继续播放；双击托盘图标恢复，右键菜单可显示窗口或退出。\n'
            '系统媒体控制 / 锁屏控制 / 应用图标切换 / 应用内安装更新在 Windows 端不可用；'
            '播放、队列、倍速、睡眠定时、收藏 / 历史、章节、音源切换、书架搜索全部可用。',
            style: TextStyle(fontSize: 12, height: 1.6),
          ),
        ),
      ],
    );
  }

  Widget _mineRow(BuildContext context, IconData icon, String title, String trailing,
      VoidCallback onTap) {
    return ListTile(
      leading: Icon(icon, size: 20),
      title: Text(title),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trailing.isNotEmpty)
            Text(trailing,
                style: TextStyle(
                    fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const Icon(Icons.chevron_right),
        ],
      ),
      onTap: onTap,
    );
  }
}

/// 桌面反馈弹窗：调用现有反馈服务（与移动端同链路）。
class DesktopFeedbackDialog extends StatefulWidget {
  const DesktopFeedbackDialog({super.key});

  @override
  State<DesktopFeedbackDialog> createState() => _DesktopFeedbackDialogState();
}

class _DesktopFeedbackDialogState extends State<DesktopFeedbackDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('建议反馈'),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _controller,
          maxLines: 6,
          maxLength: 500,
          decoration: const InputDecoration(
            hintText: '请输入建议或问题',
            border: OutlineInputBorder(),
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消')),
        FilledButton(
            onPressed: () async {
              final text = _controller.text.trim();
              if (text.isEmpty) return;
              try {
                await FeedbackService.send(text);
                if (!mounted) return;
                Navigator.of(context).pop();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('反馈已提交')),
                );
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('提交失败：$e')),
                );
              }
            },
            child: const Text('提交')),
      ],
    );
  }
}

/// 桌面全局播放条：收藏 / 上下章 / 播放居中在上，细进度条在下，倍速 / 定时 / 章节 / 音量。
class DesktopPlayerBar extends StatelessWidget {
  const DesktopPlayerBar({super.key, required this.onOpenPlayer});

  final VoidCallback onOpenPlayer;

  @override
  Widget build(BuildContext context) {
    final pm = context.watch<PlaybackManager>();
    final store = context.watch<LocalStore>();
    if (!pm.hasMedia) return const SizedBox.shrink();
    final maxMs = pm.durationMs > 0 ? pm.durationMs.toDouble() : 1.0;
    final pos = pm.positionMs.clamp(0, pm.durationMs).toDouble();
    final isFavorite = store.isFavorite(pm.currentAlbum?.key ?? '');

    return Container(
      height: 92,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
            ),
            child: Slider(
              key: const ValueKey('desktop_progress'),
              value: pos,
              max: maxMs,
              onChanged: pm.durationMs > 0 ? (v) => pm.seek(v.toInt()) : null,
            ),
          ),
          Row(
            children: [
              SizedBox(
                width: 56,
                height: 56,
                child: DesktopCover(
                  url: pm.coverUrl,
                  title: pm.currentAlbumTitle,
                  radius: 7,
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 190,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(pm.currentAlbumTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13)),
                    const SizedBox(height: 2),
                    Text(pm.currentChapterTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  ],
                ),
              ),
              const Spacer(),
              IconButton(
                key: const ValueKey('desktop_favorite'),
                tooltip: isFavorite ? '取消收藏' : '收藏',
                onPressed: pm.toggleFavorite,
                icon: Icon(
                    isFavorite ? Icons.favorite : Icons.favorite_border,
                    size: 20,
                    color: isFavorite ? Theme.of(context).colorScheme.primary : null),
              ),
              IconButton(
                key: const ValueKey('desktop_prev_chapter'),
                tooltip: '上一章',
                onPressed: pm.previousChapter,
                icon: const Icon(Icons.skip_previous, size: 22),
              ),
              IconButton(
                key: const ValueKey('desktop_play_pause'),
                tooltip: pm.isPlaying ? '暂停' : '播放',
                onPressed: pm.togglePlayPause,
                icon: Icon(
                    pm.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill,
                    size: 38),
              ),
              IconButton(
                key: const ValueKey('desktop_next_chapter'),
                tooltip: '下一章',
                onPressed: pm.nextChapter,
                icon: const Icon(Icons.skip_next, size: 22),
              ),
              const Spacer(),
              _speedButton(context, pm),
              const SizedBox(width: 4),
              _sleepButton(context, pm),
              const SizedBox(width: 4),
              TextButton(
                key: const ValueKey('desktop_chapters'),
                onPressed: onOpenPlayer,
                child: const Text('章节'),
              ),
              const SizedBox(width: 4),
              const _VolumeButton(),
            ],
          ),
        ],
      ),
    );
  }

  Widget _speedButton(BuildContext context, PlaybackManager pm) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              children: [0.75, 1.0, 1.25, 1.5, 2.0, 3.0].map((s) {
                return ChoiceChip(
                  label: Text('${s.toString()}x'),
                  selected: (pm.speed - s).abs() < 0.01,
                  onSelected: (_) {
                    pm.setSpeed(s);
                    Navigator.of(sheetContext).pop();
                  },
                );
              }).toList(),
            ),
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text('${pm.speed.toStringAsFixed(1)}x',
            style: const TextStyle(fontSize: 12)),
      ),
    );
  }

  Widget _sleepButton(BuildContext context, PlaybackManager pm) {
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (sheetContext) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('睡眠定时')),
              for (final entry in <SleepMode, String>{
                SleepMode.off: '关闭',
                SleepMode.chapterEnd: '本章结束',
                SleepMode.minutes15: '15 分钟',
                SleepMode.minutes30: '30 分钟',
                SleepMode.minutes45: '45 分钟',
                SleepMode.minutes60: '60 分钟',
              }.entries)
                ListTile(
                  title: Text(entry.value),
                  trailing: pm.sleepConfig.mode == entry.key
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () {
                    pm.applySleepTimer(SleepConfig(mode: entry.key));
                    Navigator.of(sheetContext).pop();
                  },
                ),
            ],
          ),
        ),
      ),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Text('定时', style: TextStyle(fontSize: 12)),
      ),
    );
  }
}

/// 音量：图标按钮 + hover 竖向气泡滑块（上下滑动调节）。
class _VolumeButton extends StatefulWidget {
  const _VolumeButton();

  @override
  State<_VolumeButton> createState() => _VolumeButtonState();
}

class _VolumeButtonState extends State<_VolumeButton> {
  bool _open = false;
  double _volume = 1.0;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _open = true),
      onExit: (_) => setState(() => _open = false),
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          IconButton(
            key: const ValueKey('desktop_volume'),
            tooltip: '音量',
            onPressed: () => setState(() => _open = !_open),
            icon: const Icon(Icons.volume_up, size: 20),
          ),
          if (_open)
            Positioned(
              bottom: 42,
              child: Container(
                width: 46,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Theme.of(context).dividerColor),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x22000000),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${(_volume * 100).round()}%',
                        style: const TextStyle(fontSize: 10)),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 100,
                      child: RotatedBox(
                        quarterTurns: 3,
                        child: Slider(
                          value: _volume,
                          max: 1.0,
                          onChanged: (v) {
                            setState(() => _volume = v);
                            context.read<PlaybackManager>().setVolume(v);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
