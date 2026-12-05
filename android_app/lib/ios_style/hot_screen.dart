import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'models.dart';
import 'recommendation_service.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'widgets.dart';

/// v2.0.12：热播 Tab——独立榜单页，四个榜单分段切换（与 iOS HotScreen 对等）。
/// 数据全部复用听友FM现有 section，不新增音源接口。
/// 排版对齐发现页 _albumRow（封面 64 + 标题 + 作者·集数），仅保留排名角标。
class HotScreen extends StatefulWidget {
  const HotScreen({super.key});

  @override
  State<HotScreen> createState() => _HotScreenState();
}

class _HotScreenState extends State<HotScreen> {
  int _selected = 0;
  List<AppAlbum> _albums = [];
  bool _loading = false;
  String? _error;

  RankTabDef get _tab => RecommendationService.rankTabs[_selected];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final router = context.read<SourceRouter>();
      final result = await router.discoverCategory(
        SourceRegistry.tingyou,
        _tab.section,
        page: 1,
      );
      final items = _tab.filtersFinished
          ? RecommendationService.finishedOnly(result.items)
          : result.items;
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

  void _switchTab(int index) {
    if (index == _selected) return;
    setState(() {
      _selected = index;
      _albums = [];
      _error = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('热播'),
        backgroundColor: Theme.of(context).colorScheme.surface,
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                for (var i = 0; i < RecommendationService.rankTabs.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(RecommendationService.rankTabs[i].title),
                      selected: i == _selected,
                      onSelected: (_) => _switchTab(i),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_loading && _albums.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _albums.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            TextButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_albums.isEmpty) {
      return const Center(child: Text('暂无榜单'));
    }
    return ListView.builder(
      itemCount: _albums.length,
      itemBuilder: (context, i) {
        final a = _albums[i];
        return ListTile(
          leading: Stack(
            alignment: Alignment.topLeft,
            children: [
              CoverImage(url: a.coverUrl, size: 64),
              Container(
                margin: const EdgeInsets.all(2),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text('${i + 1}',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
              ),
            ],
          ),
          title: Text(a.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [
              if (a.author != null) a.author!,
              if (a.chapterCount != null) '${a.chapterCount}集',
            ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => AlbumScreen(album: a),
            ),
          ),
        );
      },
    );
  }
}
