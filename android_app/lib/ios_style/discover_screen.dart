import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'listening.dart';
import 'discover_cache.dart';
import 'models.dart';
import 'recommendation_service.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'storage.dart';
import 'widgets.dart';

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({super.key});

  @override
  State<DiscoverScreen> createState() => DiscoverScreenState();
}

class DiscoverScreenState extends State<DiscoverScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();

  /// v2.5.6：默认音源改 B站，分类落其「热门推荐」（hot）。
  String _source = SourceRegistry.bili;
  String _categoryId = 'hot';

  /// v2.4.7 · 三段式：一级分段 id（榜单/评书/小说…）。
  String _groupId = 'recommend';

  /// v2.5.6 · 胶囊文案跟随所选二级分类：key = 段 id（悦听分类用 'ytysxs-category'），
  /// value = 用户手动选中的二级分类名。未选中显示段名，选中后显示分类名；切源清空。
  final Map<String, String> _manualLabels = <String, String>{};

  /// v2.5.0 · 四色胶囊：音源蓝，分段依次青/紫/橙（超出循环）。
  static const List<Color> _capsuleColors = <Color>[
    Colors.teal,
    Colors.deepPurple,
    Colors.amber,
    Colors.blue,
  ];

  Widget _capsuleChild(String label, Color color, {bool selected = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: color.withValues(alpha: selected ? 0.5 : 0.35),
          width: 0.5,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 16,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: color,
            ),
          ),
          Icon(Icons.expand_more, size: 14, color: color),
        ],
      ),
    );
  }

  List<AppAlbum> _albums = [];
  bool _loading = false;
  bool _hasMore = false;

  /// 发现页增强：独立页码计数器。喜马每页 10 条、听友每页 20 条，
  /// 旧的 _albums.length ~/ 20 公式对喜马会重复请求同一页。
  int _currentPage = 1;
  String? _error;

  int request = 0;
  String keyword = '';

  void focusSearch() {
    _exitSearch();
    _focus.requestFocus();
  }

  bool _searchMode = false;
  List<AppAlbum> _results = [];
  List<String> _failedSources = [];
  bool _searching = false;
  String? _searchError;
  int _searchSession = 0;
  Map<Object, int> _openedOrder = const {};

  /// v2.1.2：首屏失败自动重试标记——每轮用户触发的加载只自动重发一次。
  bool _autoRetried = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      _prewarmSources();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<String> get _browseSources {
    final store = context.read<LocalStore>();
    // v2.1.3：从 SourceRegistry.discoverSources 统一派生——新增音源只需
    // 在注册表登记一次，发现页下拉自动可选，杜绝逐源手写遗漏（蜻蜓FM 教训）。
    // 主源听友FM 始终在列；其余受音源管理开关控制。
    // v2.2.6：派生后经 visibleDiscoverSources 按启动授权快照过滤（旧守卫保留字面串）。
    // SourceRegistry.discoverSources → SourceRegistry.visibleDiscoverSources
    return SourceRegistry.visibleDiscoverSources
        .where((s) => s == SourceRegistry.tingyou || store.isSourceEnabled(s))
        .toList();
  }

  /// v2.1.2：仅连接级瞬时故障可自动重试；业务错误（未知音源/解析失败）直达 UI。
  static bool _retryable(Object e) {
    final text = e.toString().toLowerCase();
    // v2.1.3：冷启动首屏请求被页面重建/切 Tab 取消时抛 canceled/cancelled，
    // 与 iOS URLError.cancelled(-999) 同源，重发即可恢复，纳入自动重试口径。
    return text.contains('timeout') ||
        text.contains('socket') ||
        text.contains('connection') ||
        text.contains('tls') ||
        text.contains('handshake') ||
        text.contains('network') ||
        text.contains('cancel') ||
        text.contains('dioexception') ||
        // v2.1.10：网络层偶发的 URL 解析失败（bad URL / badurl）纳入一次自动重试。
        text.contains('bad url') ||
        text.contains('badurl');
  }

  String get _cacheKey => _source == SourceRegistry.bili && _categoryId == 'hot'
      ? '$_source|$_categoryId|${BiliHotIps.cacheToken}'
      : '$_source|$_categoryId';

  /// v2.5.7：切源竞态令牌。每次加载递增；旧请求返回时令牌已变则丢弃结果，
  /// 避免 A 源响应覆盖 B 源页面。
  int _loadGeneration = 0;

  Future<void> _load({bool refresh = true, bool autoRetry = false}) async {
    if (!refresh && _loading) return;
    final gen = ++_loadGeneration;
    final cacheKey = _cacheKey;
    // v2.5.7：不再用 _loading 吞掉切源触发的刷新——首屏可并发，靠 gen 丢弃旧结果。
    // 翻页仍禁止与首屏并发（被吞掉可再次上滑，不影响正确性）。
    if (refresh) {
      // v2.4.2：仅 24h 内新鲜缓存做「打开秒显」，过期留给失败兜底。
      // v2.5.4：内存命中同步返回，避免切源时等磁盘读取。
      final fresh =
          DiscoverCache.instance.peekFresh(cacheKey) ??
          await DiscoverCache.instance.loadFresh(cacheKey);
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _loading = true;
        _error = null;
        _albums = fresh;
      });
    } else {
      setState(() => _loading = true);
    }
    try {
      final router = context.read<SourceRouter>();
      // 发现页增强：用独立页码而非 _albums.length ~/ 20——各音源每页条数不同。
      final page = refresh ? 1 : _currentPage + 1;
      final result = await router.discoverCategory(
        _source,
        _categoryId,
        page: page,
      );
      // v2.5.7：旧请求返回时令牌已变（用户已切源）——整段丢弃，
      // 不写 albums、不落缓存、不清 loading，由新请求接管。
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        if (refresh) {
          _albums = result.items;
        } else {
          // 翻页追加按 albumId 去重，避免接口偶发重复条目。
          final seen = _albums.map((a) => a.albumId).toSet();
          _albums = [
            ..._albums,
            ...result.items.where((a) => !seen.contains(a.albumId)),
          ];
        }
        _currentPage = page;
        _hasMore = result.hasMore;
        _loading = false;
        _autoRetried = false; // 成功后清除，下一轮加载仍可自动重试
      });
      // v2.4.2：首屏/翻页结果落盘（前 3 页），离线可秒显与翻页。
      // setState 回调是同步的，await 必须放在回调外。
      if (page <= DiscoverCache.maxPages && _albums.isNotEmpty) {
        await DiscoverCache.instance.save(cacheKey, _albums);
      }
    } catch (e) {
      if (!mounted || gen != _loadGeneration) return;
      // 首屏加载且未重试过、且是连接级故障：自动重发一次（对齐 iOS 应用层重试）。
      if (refresh && !_autoRetried && !autoRetry && _retryable(e)) {
        _autoRetried = true;
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!mounted || gen != _loadGeneration) return;
        await _load(autoRetry: true);
        return;
      }
      // v2.4.2：失败时用过期缓存兜底（比空白页好），仍显示错误。
      final stale = await DiscoverCache.instance.load(cacheKey);
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        // v2.1.10：bad URL 英文原文映射成中文，避免用户看到「bad URL」束手无策。
        final text = '$e'.toLowerCase();
        _error = (text.contains('bad url') || text.contains('badurl'))
            ? '网络异常，请重试或切换网络'
            : '$e';
        if (_albums.isEmpty && stale.isNotEmpty) _albums = stale;
        _loading = false;
      });
    }
  }

  void _switchSource(String source) {
    if (source == _source) return;
    request++;
    // v2.5.8：每次切到 B站音源换一组热门大IP混排
    if (source == SourceRegistry.bili) BiliHotIps.rotate();
    final groups = DiscoverCatalog.groups(source);
    final firstGroup = groups.isEmpty ? null : groups.first;
    final firstCat = firstGroup == null || firstGroup.categories.isEmpty
        ? null
        : firstGroup.categories.first;
    final newCategoryId = firstCat?.id ?? '';
    // v2.5.5：悦听默认落「推荐」热度榜（hot 伪分类）。
    final isYtysxs = source == SourceRegistry.ytysxs;
    final selectedCategoryId = isYtysxs ? 'hot' : newCategoryId;
    final cached = DiscoverCache.instance.peekFresh(
      '$source|$selectedCategoryId',
    );
    setState(() {
      _source = source;
      // v2.5.6：切源清空手动选中的分类文案，胶囊回到段名默认态
      _manualLabels.clear();
      _groupId = isYtysxs ? 'hot' : (firstGroup?.id ?? '');
      _categoryId = selectedCategoryId;
      _searchMode = false;
      _searchError = null;
      _searching = false;
      _openedOrder = const {};
      _results = [];
      // v2.5.4：先显示目标音源缓存，不留旧源内容；随后后台静默刷新。
      _albums = cached ?? const [];
      _currentPage = 1;
      _hasMore = false;
      _error = null;
    });
    _load();
  }

  /// v2.5.4：首屏加载后预热其余启用音源首分类首页，切源时内存命中秒显。
  Future<void> _prewarmSources() async {
    final sources = _browseSources.where((s) => s != _source).toList();
    if (sources.isEmpty) return;
    final router = context.read<SourceRouter>();
    for (final src in sources) {
      if (!mounted) return;
      String? catId;
      if (src == SourceRegistry.ytysxs) {
        catId = 'hot';
      } else {
        final gs = DiscoverCatalog.groups(src);
        if (gs.isNotEmpty && gs.first.categories.isNotEmpty) {
          catId = gs.first.categories.first.id;
        }
      }
      if (catId == null) continue;
      final fixedCatId = catId;
      await DiscoverCache.instance.prewarm('$src|$fixedCatId', () async {
        final page = await router.discoverCategory(src, fixedCatId, page: 1);
        return page.items;
      });
    }
  }

  /// v2.5.5 · 悦听「推荐」：切到 hot 伪分类（站点浏览量榜）并重载。
  void _selectHot() {
    setState(() {
      _groupId = 'hot';
      _categoryId = 'hot';
      // v2.5.6：回推荐时清空分类胶囊文案，使其回到「分类」默认态
      _manualLabels.remove('ytysxs-category');
    });
    _load();
  }

  /// v2.4.7 · 切换一级分段：切到该段首项并重载；与 iOS 切段行为一致。
  void _switchGroup(String groupId) {
    final groups = DiscoverCatalog.groups(_source);
    DiscoverGroup? group;
    for (final g in groups) {
      if (g.id == groupId) {
        group = g;
        break;
      }
    }
    if (group == null || group.categories.isEmpty) return;
    final firstCategoryId = group.categories.first.id;
    setState(() {
      _groupId = groupId;
      _categoryId = firstCategoryId;
    });
    _load();
  }

  Future<void> _search({bool retry = false}) async {
    final word = retry ? keyword : _controller.text.trim();
    if (word.isEmpty) return;
    final op = ++request;
    final store = context.read<LocalStore>();
    final router = context.read<SourceRouter>();
    final targets = SourceRegistry.visible(store.enabledSearchSources())
        .where(
          (s) =>
              !retry || _failedSources.contains(SourceRegistry.displayName(s)),
        )
        .toList();
    final previous = retry ? [..._results] : <AppAlbum>[];
    _focus.unfocus();
    setState(() {
      keyword = word;
      _searchMode = true;
      _searching = true;
      _results = previous;
      _searchError = null;
      if (!retry) {
        _searchSession++;
        _openedOrder = const {};
        _failedSources = [];
      }
    });
    if (!retry) await store.addSearchHistory(word);
    if (!mounted || op != request) return;
    if (targets.isEmpty) {
      setState(() {
        _searching = false;
        _failedSources = [];
        if (!retry) _searchError = '请先在「我的 → 音源管理」启用音源';
      });
      return;
    }
    void update(AggregateOutcome partial) {
      if (!mounted || op != request) return;
      setState(() {
        _results = [...previous, ...partial.albums];
        _failedSources = partial.failedSources;
      });
    }

    final outcome = await router.aggregateSearch(
      word,
      targets,
      onPartial: update,
    );
    update(outcome);
    if (!mounted || op != request) return;
    setState(() {
      _searching = false;
      if (!retry && outcome.albums.isEmpty &&
          outcome.failedSources.length == targets.length) {
        _searchError = '所有已启用的音源均不可用';
      }
    });
  }

  void _exitSearch() {
    request++;
    _controller.clear();
    _focus.unfocus();
    setState(() {
      _searchMode = false;
      _searchError = null;
      _searching = false;
      _openedOrder = const {};
      _results = [];
      _failedSources = [];
    });
  }

  void _openAlbum(AppAlbum album) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => AlbumScreen(album: album)));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final browseSources = _browseSources;
    if (!browseSources.contains(_source)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _switchSource(browseSources.first),
      );
    }
    // v2.4.8 · 三段式：groups 供一级分段下拉；二级分类取各段自身的 categories。
    final groups = DiscoverCatalog.groups(_source);
    final showHistory =
        _focus.hasFocus && _controller.text.trim().isEmpty && !_searchMode;

    return TabScaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.only(left: 10),
                    child: Icon(Icons.search, size: 20),
                  ),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('discover_search_field'),
                      controller: _controller,
                      focusNode: _focus,
                      textInputAction: TextInputAction.search,
                      decoration: const InputDecoration(
                        hintText: '搜索书名 / 作者 / 主播',
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(horizontal: 10),
                      ),
                      onChanged: (v) {
                        setState(() {
                          if (v.trim() != keyword) {
                            request++;
                            _searchMode = false;
                            _searching = false;
                          }
                        });
                      },
                      onSubmitted: (_) => _search(),
                    ),
                  ),
                  if (_controller.text.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.cancel),
                      onPressed: _exitSearch,
                    ),
                ],
              ),
            ),
          ),
          if (showHistory) ...[
            _historySection(store),
            _discoveryKeywordsSection(),
          ],
          if (_searchMode)
            Expanded(child: _searchResults())
          else
            Expanded(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // v2.5.0 · 四色胶囊标签：音源蓝 / 分段青紫橙，四个菜单整组居中。
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            PopupMenuButton<String>(
                              onSelected: _switchSource,
                              itemBuilder: (_) => browseSources
                                  .map(
                                    (s) => PopupMenuItem<String>(
                                      value: s,
                                      child: Text(
                                        SourceRegistry.displayName(s),
                                      ),
                                    ),
                                  )
                                  .toList(),
                              child: _capsuleChild(
                                SourceRegistry.displayName(_source),
                                Colors.blue,
                              ),
                            ),
                            // v2.5.5：悦听一级只留「推荐 / 分类」两胶囊，连同音源共 3 项，
                            // 沿用居中 + fixedSize 形态（Row.center），不再超屏。
                            if (_source == SourceRegistry.ytysxs) ...[
                              const SizedBox(width: 10),
                              PopupMenuButton<String>(
                                onSelected: (_) => _selectHot(),
                                itemBuilder: (_) => [
                                  PopupMenuItem<String>(
                                    value: 'hot',
                                    child: Row(
                                      children: [
                                        const Text('热门推荐'),
                                        if (_categoryId == 'hot')
                                          const Icon(Icons.check, size: 16),
                                      ],
                                    ),
                                  ),
                                ],
                                child: _capsuleChild(
                                  '推荐',
                                  Colors.teal,
                                  selected: _categoryId == 'hot',
                                ),
                              ),
                              const SizedBox(width: 10),
                              // 分类：三段各含详细类，单级下拉内用段名做禁用标题 + 缩进分类项，
                              // 一次展开即可看到「言情仙侠 ▾ / 历史都市 ▾ / 武侠科幻 ▾」全貌。
                              PopupMenuButton<String>(
                                onSelected: (categoryId) {
                                  final group = groups.firstWhere(
                                    (g) => g.categories.any(
                                      (c) => c.id == categoryId,
                                    ),
                                    orElse: () => groups.first,
                                  );
                                  // v2.5.6：记录所选分类名，分类胶囊文案随之显示
                                  final selectedName = group.categories
                                      .firstWhere((c) => c.id == categoryId)
                                      .name;
                                  setState(() {
                                    _groupId = group.id;
                                    _categoryId = categoryId;
                                    // v2.5.7：互斥——只保留当前选中标签，其他胶囊恢复默认
                                    _manualLabels.clear();
                                    _manualLabels['ytysxs-category'] =
                                        selectedName;
                                  });
                                  _load();
                                },
                                itemBuilder: (_) {
                                  final items = <PopupMenuEntry<String>>[];
                                  for (final g in groups) {
                                    items.add(
                                      PopupMenuItem<String>(
                                        enabled: false,
                                        child: Text(
                                          '${g.name} ▾',
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    );
                                    for (final c in g.categories) {
                                      items.add(
                                        PopupMenuItem<String>(
                                          value: c.id,
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              left: 12,
                                            ),
                                            child: Row(
                                              children: [
                                                Text(c.name),
                                                if (c.id == _categoryId)
                                                  const Icon(
                                                    Icons.check,
                                                    size: 16,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    }
                                  }
                                  return items;
                                },
                                child: _capsuleChild(
                                  _manualLabels['ytysxs-category'] ?? '分类',
                                  Colors.teal,
                                  selected: _categoryId != 'hot',
                                ),
                              ),
                            ] else
                              ...groups.asMap().entries.expand((entry) {
                                final i = entry.key;
                                final g = entry.value;
                                final groupId = g.id;
                                final groupCategories = g.categories;
                                final color =
                                    _capsuleColors[i % _capsuleColors.length];
                                return <Widget>[
                                  const SizedBox(width: 10),
                                  PopupMenuButton<String>(
                                    onSelected: (categoryId) {
                                      // v2.5.6：记录该段所选分类名，胶囊文案随之显示
                                      final selectedName = groupCategories
                                          .firstWhere((c) => c.id == categoryId)
                                          .name;
                                      _manualLabels.clear();
                                      _manualLabels[groupId] = selectedName;
                                      if (categoryId ==
                                          groupCategories.first.id) {
                                        _switchGroup(groupId);
                                        return;
                                      }
                                      setState(() {
                                        _groupId = groupId;
                                        _categoryId = categoryId;
                                      });
                                      _load();
                                    },
                                    itemBuilder: (_) => groupCategories.map((
                                      c,
                                    ) {
                                      return PopupMenuItem<String>(
                                        value: c.id,
                                        child: Row(
                                          children: [
                                            Text(c.name),
                                            if (c.id == _categoryId)
                                              const Icon(Icons.check, size: 16),
                                          ],
                                        ),
                                      );
                                    }).toList(),
                                    child: _capsuleChild(
                                      _manualLabels[groupId] ?? g.name,
                                      color,
                                      selected: g.id == _groupId,
                                    ),
                                  ),
                                ];
                              }),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: _libraryList()),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _historySection(LocalStore store) {
    final history = store.searchHistory;
    if (history.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('最近搜索', style: Theme.of(context).textTheme.labelLarge),
              const Spacer(),
              TextButton(
                onPressed: store.clearSearchHistory,
                child: const Text('清空'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: history.map((kw) {
              return InputChip(
                label: Text(kw),
                onPressed: () {
                  _controller.text = kw;
                  _search();
                },
                onDeleted: () => store.removeSearchHistory(kw),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  /// v2.0.10：搜索发现——空态热搜词（与 iOS 同清单）
  Widget _discoveryKeywordsSection() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('大家都在听', style: Theme.of(context).textTheme.labelLarge),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: RecommendationService.defaultDiscoveryKeywords.map((kw) {
              return InputChip(
                label: Text(kw),
                onPressed: () {
                  _controller.text = kw;
                  _search();
                },
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _searchResults() {
    final groups = editions(_results);
    int score(AppAlbum book) {
      if (book.title == keyword) return 4;
      if (book.title.contains(keyword)) return 3;
      if (book.author == keyword) return 2;
      if (book.teller == keyword) return 1;
      return 0;
    }

    int compare(AppAlbum a, AppAlbum b) => score(b).compareTo(score(a));
    for (final group in groups) {
      group.sort(compare);
    }
    // 从详情返回时保留已经看到的顺序，晚到的音源只在原条目后面补书。
    groups.sort((x, y) {
      final left = _openedOrder[editionKey(x.first)] ?? _openedOrder.length;
      final right = _openedOrder[editionKey(y.first)] ?? _openedOrder.length;
      return left != right ? left.compareTo(right) : compare(x.first, y.first);
    });
    final failure = _searchError;
    if (groups.isEmpty && failure != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('暂时无法搜索', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              Text(failure, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: () => _search(), child: const Text('重新搜索')),
            ],
          ),
        ),
      );
    }
    if (groups.isEmpty && _searching) {
      return const Center(child: CircularProgressIndicator());
    }
    final footer = _searching
        ? const LinearProgressIndicator()
        : _failedSources.isEmpty
        ? null
        : Row(
            children: [
              Expanded(child: Text('${_failedSources.join("、")}暂不可用',
                style: Theme.of(context).textTheme.bodySmall)),
              TextButton(
                onPressed: () => _search(retry: true),
                child: const Text('重试失败音源'),
              ),
            ],
          );
    if (groups.isEmpty) {
      return Column(
        children: [
          const Expanded(child: Center(child: Text('暂无匹配结果'))),
          if (footer != null)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: footer),
        ],
      );
    }
    return _ResultList(
      key: ValueKey(_searchSession),
      groups: groups,
      footer: footer,
      onOpen: () {
        _openedOrder = {
          for (var n = 0; n < groups.length; n++) editionKey(groups[n].first): n,
        };
      },
    );
  }

  Widget _libraryList() {
    if (_loading && _albums.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _albums.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            TextButton(onPressed: () => _load(), child: const Text('重试')),
          ],
        ),
      );
    }
    if (_albums.isEmpty) {
      return const EmptyView(icon: Icons.auto_stories, title: '暂无内容');
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollEndNotification &&
            notification.metrics.extentAfter < 200 &&
            _hasMore &&
            !_loading) {
          _load(refresh: false);
        }
        return false;
      },
      // v2.4.2：下拉刷新——用户可主动更新榜单。
      child: RefreshIndicator(
        onRefresh: () => _load(refresh: true),
        child: BookGrid(
          itemCount: _albums.length,
          itemBuilder: (_, n) {
            final album = _albums[n];
            return BookTile(
              key: ValueKey('discover_album_row_$n'),
              album: album,
              onTap: () => _openAlbum(album),
            );
          },
        ),
      ),
    );
  }
}

/// 搜索和版本选择各自持有滚动位置，只有提交新搜索才重建列表。
class _ResultList extends StatefulWidget {
  const _ResultList({super.key, required this.groups, this.footer, this.onOpen});

  final List<List<AppAlbum>> groups;
  final Widget? footer;
  final VoidCallback? onOpen;

  @override
  State<_ResultList> createState() => _ResultListState();
}

class _ResultListState extends State<_ResultList> {
  final _scroll = ScrollController(keepScrollOffset: false);
  Object? _lastOpened;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _open(List<AppAlbum> group, Object id) {
    widget.onOpen?.call();
    setState(() => _lastOpened = id);
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => group.length == 1
          ? AlbumScreen(album: group.first)
          : Scaffold(
              appBar: AppBar(title: const Text('选择版本')),
              body: _ResultList(groups: [for (final book in group) [book]]),
            ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.groups.length;
    return ListView.separated(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      itemCount: count + (widget.footer == null ? 0 : 1),
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 82),
      itemBuilder: (_, index) {
        if (index == count) return widget.footer!;
        final group = widget.groups[index];
        final book = group.first;
        final isSearch = widget.onOpen != null;
        final id = isSearch ? editionKey(book) : book.key;
        return Material(
          key: ValueKey(isSearch ? 'discover_search_row_$index' : book.key),
          color: id == _lastOpened
              ? Theme.of(context).colorScheme.primary.withValues(alpha: .09)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: _SearchResultRow(
            book: book,
            versions: group.length,
            onTap: () => _open(group, id),
          ),
        );
      },
    );
  }
}

class _SearchResultRow extends StatelessWidget {
  const _SearchResultRow({
    required this.book,
    required this.onTap,
    this.versions = 1,
  });

  final AppAlbum book;
  final VoidCallback onTap;
  final int versions;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<LocalStore>();
    final colors = Theme.of(context).colorScheme;
    final grouped = versions > 1;
    final narrator = (book.teller?.trim().isNotEmpty ?? false)
        ? book.teller!.trim()
        : book.author?.trim() ?? '';
    final details = [
      SourceRegistry.displayName(book.source),
      if (book.chapterCount != null) '${book.chapterCount} 集',
      if (book.status == 0) '已完结',
      if (book.source == SourceRegistry.ytysxs && (book.playCount ?? 0) > 0)
        '${book.playCount} 次浏览',
    ];
    final badges = [
      if (grouped) '$versions 个版本' else ...[
        if (store.isFavorite(book.key)) '已收藏',
        if (store.historyFor(book.key) != null) '听过',
      ],
    ];

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            CoverImage(url: book.coverUrl, size: 70),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  if (narrator.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(narrator, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant)),
                  ],
                  const SizedBox(height: 4),
                  Text(details.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant)),
                ],
              ),
            ),
            if (badges.isNotEmpty) ...[
              const SizedBox(width: 6),
              Column(
                spacing: 4,
                children: [
                  for (final label in badges)
                    Container(
                      constraints: const BoxConstraints(maxWidth: 88),
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(7),
                        color: grouped ? colors.primaryContainer : colors.surfaceContainerHighest,
                      ),
                      child: Text(label, textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
                          color: grouped ? colors.onPrimaryContainer : colors.onSurfaceVariant)),
                    ),
                ],
              ),
            ],
            const SizedBox(width: 6),
            Icon(Icons.chevron_right, color: colors.outline, size: 18),
          ],
        ),
      ),
    );
  }
}
