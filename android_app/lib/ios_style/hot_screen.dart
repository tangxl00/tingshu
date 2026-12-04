import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'album_screen.dart';
import 'models.dart';
import 'recommendation_service.dart';
import 'source_registry.dart';
import 'source_router.dart';
import 'widgets.dart';

/// v2.0.11：热播 Tab——独立榜单页（与 iOS HotScreen 对等）。
/// 数据复用听友FM recommend 榜单，本地按播放量排序，不新增音源接口。
class HotScreen extends StatefulWidget {
  const HotScreen({super.key});

  @override
  State<HotScreen> createState() => _HotScreenState();
}

class _HotScreenState extends State<HotScreen> {
  List<RecommendationService> _ranked = [];
  bool _loading = false;
  String? _error;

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
        'recommend',
        page: 1,
      );
      final ranked = RecommendationService.hotRank(
        result.items
            .map((a) => RecommendationService(
                  src: a.source,
                  albumId: a.albumId,
                  title: a.title,
                  author: a.author,
                  teller: a.teller,
                  category: a.category,
                  coverUrl: a.coverUrl,
                  playCount: a.playCount,
                ))
            .toList(),
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _ranked = ranked;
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('热播'),
        backgroundColor: Theme.of(context).colorScheme.surface,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading && _ranked.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _ranked.isEmpty) {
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
    if (_ranked.isEmpty) {
      return const Center(child: Text('暂无榜单'));
    }
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _ranked.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 14,
        crossAxisSpacing: 12,
        childAspectRatio: 0.72,
      ),
      itemBuilder: (context, i) {
        final c = _ranked[i];
        return GestureDetector(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => AlbumScreen(album: c.toAlbum()),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                alignment: Alignment.topLeft,
                children: [
                  Center(
                    child: CoverImage(url: c.coverUrl, size: 150, radius: 10),
                  ),
                  Container(
                    margin: const EdgeInsets.all(4),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('${i + 1}',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.white)),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(c.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13)),
              if (c.author != null && c.author!.isNotEmpty)
                Text(c.author!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.grey)),
            ],
          ),
        );
      },
    );
  }
}
