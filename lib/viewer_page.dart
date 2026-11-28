import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:video_player/video_player.dart';

import 'editor_page.dart';

class ViewerPage extends StatefulWidget {
  final List<AssetEntity> assets;
  final int index;

  const ViewerPage({super.key, required this.assets, required this.index});

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late PageController _pageController;
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.index;
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text('${_index + 1} / ${widget.assets.length}',
            style: const TextStyle(color: Colors.white)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: PageView.builder(
        controller: _pageController,
        itemCount: widget.assets.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (_, i) {
          final asset = widget.assets[i];
          return asset.type == AssetType.video
              ? _VideoView(key: ValueKey(asset.id), asset: asset)
              : _ImageView(key: ValueKey(asset.id), asset: asset);
        },
      ),
    );
  }
}

class _ImageView extends StatefulWidget {
  final AssetEntity asset;
  const _ImageView({super.key, required this.asset});

  @override
  State<_ImageView> createState() => _ImageViewState();
}

class _ImageViewState extends State<_ImageView> {
  File? _file;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final f = await widget.asset.file;
    if (mounted) setState(() => _file = f);
  }

  Future<void> _edit() async {
    final file = _file;
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    final result = await Navigator.push<Uint8List>(
      context,
      MaterialPageRoute(builder: (_) => EditorPage(imageBytes: bytes)),
    );
    if (result == null || !mounted) return;
    setState(() => _editing = true);
    final dir = Directory.systemTemp;
    final out = File('${dir.path}/edited_${DateTime.now().millisecondsSinceEpoch}.png');
    await out.writeAsBytes(result, flush: true);
    // add edited copy to gallery
    try {
      await const MethodChannel('pro_camera')
          .invokeMethod('insertToGallery', {'path': out.path, 'isVideo': false});
    } catch (_) {}
    if (mounted) {
      setState(() {
        _file = out;
        _editing = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Edited copy saved to gallery')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = _file;
    if (file == null) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }
    return Stack(
      children: [
        InteractiveViewer(
          child: Center(child: Image.file(file)),
        ),
        Positioned(
          bottom: 24,
          right: 16,
          child: FloatingActionButton.small(
            heroTag: 'edit_${widget.asset.id}',
            backgroundColor: Colors.white,
            onPressed: _editing ? null : _edit,
            child: _editing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.crop, color: Colors.black),
          ),
        ),
      ],
    );
  }
}

class _VideoView extends StatefulWidget {
  final AssetEntity asset;
  const _VideoView({super.key, required this.asset});

  @override
  State<_VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<_VideoView> {
  VideoPlayerController? _controller;
  bool _ready = false;
  double _speed = 1.0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final file = await widget.asset.file;
    if (file == null) return;
    final c = VideoPlayerController.file(file);
    await c.initialize();
    c.addListener(() {
      if (mounted) setState(() {});
    });
    if (mounted) {
      setState(() {
        _controller = c;
        _ready = true;
      });
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (!_ready || c == null) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
              child: VideoPlayer(c),
            ),
          ),
        ),
        // playback speed (slow motion)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [0.25, 0.5, 1.0, 2.0].map((s) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(
                  label: Text('${s}x', style: const TextStyle(fontSize: 12)),
                  selected: _speed == s,
                  onSelected: (_) {
                    setState(() => _speed = s);
                    c.setPlaybackSpeed(s);
                  },
                  selectedColor: Colors.white,
                  labelStyle: TextStyle(color: _speed == s ? Colors.black : Colors.white),
                  backgroundColor: Colors.white24,
                  side: BorderSide.none,
                ),
              );
            }).toList(),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: IconButton(
            iconSize: 56,
            icon: Icon(c.value.isPlaying ? Icons.pause_circle : Icons.play_circle_fill,
                color: Colors.white),
            onPressed: () {
              setState(() {
                c.value.isPlaying ? c.pause() : c.play();
              });
            },
          ),
        ),
      ],
    );
  }
}
