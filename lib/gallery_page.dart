import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:photo_manager/photo_manager.dart';

import 'viewer_page.dart';

class GalleryPage extends StatefulWidget {
  const GalleryPage({super.key});

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  AssetPathEntity? _path;
  final List<AssetEntity> _assets = [];
  bool _loading = true;
  bool _hasMore = true;
  static const _pageSize = 60;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final perm = await PhotoManager.requestPermissionExtend();
    if (!perm.hasAccess) {
      setState(() => _loading = false);
      return;
    }
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.common,
      hasAll: true,
    );
    AssetPathEntity? path;
    for (final p in paths) {
      if (p.isAll) {
        path = p;
        break;
      }
    }
    path ??= paths.isNotEmpty ? paths.first : null;
    if (path == null) {
      setState(() => _loading = false);
      return;
    }
    _path = path;
    await _loadMore();
  }

  Future<void> _loadMore() async {
    final path = _path;
    if (path == null) return;
    final count = await path.assetCountAsync;
    if (_assets.length >= count) {
      _hasMore = false;
    }
    final next = await path.getAssetListRange(
      start: _assets.length,
      end: (_assets.length + _pageSize).clamp(0, count),
    );
    setState(() {
      _assets.addAll(next);
      _loading = false;
      if (_assets.length >= count) _hasMore = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Gallery', style: TextStyle(color: Colors.white)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : _assets.isEmpty
              ? const Center(
                  child: Text('No media found', style: TextStyle(color: Colors.white70)),
                )
              : NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n.metrics.extentAfter < 200 && _hasMore) _loadMore();
                    return false;
                  },
                  child: GridView.builder(
                    padding: const EdgeInsets.all(2),
                    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2,
                    ),
                    itemCount: _assets.length,
                    itemBuilder: (_, i) {
                      final asset = _assets[i];
                      return GestureDetector(
                        onTap: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => ViewerPage(assets: _assets, index: i),
                            ),
                          );
                          if (mounted) setState(() {});
                        },
                        child: asset.type == AssetType.video
                            ? _videoThumb(asset)
                            : _imageThumb(asset),
                      );
                    },
                  ),
                ),
    );
  }

  Widget _imageThumb(AssetEntity asset) {
    return FutureBuilder<Uint8List?>(
      future: asset.thumbnailDataWithSize(
        const ThumbnailSize(300, 300),
        format: ThumbnailFormat.jpeg,
      ),
      builder: (_, snap) {
        final bytes = snap.data;
        if (bytes == null) {
          return Container(color: Colors.white10);
        }
        return Image.memory(bytes, fit: BoxFit.cover);
      },
    );
  }

  Widget _videoThumb(AssetEntity asset) {
    return FutureBuilder<Uint8List?>(
      future: asset.thumbnailDataWithSize(
        const ThumbnailSize(300, 300),
        format: ThumbnailFormat.jpeg,
      ),
      builder: (_, snap) {
        final bytes = snap.data;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (bytes != null) Image.memory(bytes, fit: BoxFit.cover),
            const Center(child: Icon(Icons.play_circle_fill, color: Colors.white70, size: 32)),
          ],
        );
      },
    );
  }
}
