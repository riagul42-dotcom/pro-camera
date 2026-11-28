import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'filters.dart';
import 'gallery_page.dart';
import 'image_processor.dart';

class CameraPage extends StatefulWidget {
  const CameraPage({super.key});

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> {
  static const _channel = MethodChannel('pro_camera');

  int? _textureId;
  double _previewAspect = 16 / 9;
  bool _ready = false;
  String _lens = 'back';

  // capture mode: photo | video | slowmo
  String _mode = 'photo';
  String _flash = 'off'; // off | auto | on | torch
  int _timerSeconds = 0;
  double _zoom = 1.0;
  double _maxZoom = 10.0;

  int _filterIndex = 0;
  double _beauty = 0; // sigma 0..6

  bool _recording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  Timer? _countdownTimer;
  int? _countdown;

  // Pro manual controls
  bool _proOpen = false;
  double _iso = 200;
  int _wbKelvin = 5500;
  int? _shutterNanos; // null = auto
  double _focusDistance = -1; // -1 = auto

  // tap focus indicator
  Offset? _focusPoint;
  Timer? _focusTimer;

  CameraFilter get _filter => CameraFilter.all[_filterIndex];

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _recordTimer?.cancel();
    _countdownTimer?.cancel();
    _focusTimer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final granted = await _channel.invokeMethod<bool>('requestPermissions') ?? false;
      if (!granted) {
        _toast('Camera permission needed');
        return;
      }
      final info = await _channel.invokeMethod<Map<dynamic, dynamic>>('init', {'lens': _lens});
      if (info == null) return;
      setState(() {
        _textureId = info['textureId'] as int;
        _maxZoom = (info['maxZoom'] as num?)?.toDouble() ?? 10.0;
        final w = (info['previewWidth'] as num?)?.toDouble() ?? 1280;
        final h = (info['previewHeight'] as num?)?.toDouble() ?? 720;
        _previewAspect = w / h;
        _zoom = 1.0;
        _ready = true;
      });
    } catch (e) {
      _toast('Camera init failed: $e');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  // ---------- actions ----------

  Future<void> _flipCamera() async {
    _lens = _lens == 'front' ? 'back' : 'front';
    try {
      final info = await _channel.invokeMethod<Map<dynamic, dynamic>>('switchCamera', {'lens': _lens});
      if (info != null && mounted) {
        setState(() {
          _textureId = info['textureId'] as int;
          _zoom = 1.0;
        });
      }
    } catch (e) {
      _toast('Switch failed: $e');
    }
  }

  void _cycleFlash() {
    const order = ['off', 'auto', 'on', 'torch'];
    setState(() {
      _flash = order[(order.indexOf(_flash) + 1) % order.length];
    });
    _channel.invokeMethod('setFlashMode', {'mode': _flash});
  }

  void _onZoomChanged(double v) {
    setState(() => _zoom = v);
    _channel.invokeMethod('setZoom', {'value': v});
  }

  Future<void> _sendManual() async {
    final enabled = _proOpen;
    await _channel.invokeMethod('setManualMode', {'enabled': enabled});
    if (enabled) {
      await _channel.invokeMethod('setManualControl', {
        'iso': _iso.round(),
        'shutterNanos': _shutterNanos ?? -1,
        'wbKelvin': _wbKelvin,
        'focusDistance': _focusDistance,
      });
    }
  }

  void _onShutterTap() {
    if (_recording) {
      _stopVideo();
      return;
    }
    if (_mode == 'photo') {
      _captureWithTimer();
    } else {
      _startVideo();
    }
  }

  void _captureWithTimer() {
    if (_timerSeconds <= 0) {
      _capturePhoto();
      return;
    }
    var remaining = _timerSeconds;
    setState(() => _countdown = remaining);
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      remaining--;
      if (remaining <= 0) {
        t.cancel();
        setState(() => _countdown = null);
        _capturePhoto();
      } else {
        setState(() => _countdown = remaining);
      }
    });
  }

  Future<void> _capturePhoto() async {
    try {
      final path = await _channel.invokeMethod<String>('capturePhoto');
      if (path == null) return;
      // apply filter + beauty on GPU
      Uint8List? processed;
      try {
        final bytes = await File(path).readAsBytes();
        processed = await processImageBytes(
          bytes,
          colorMatrix: _filter.matrix,
          beautySigma: _beauty,
        );
      } catch (_) {}

      String finalPath = path;
      if (processed != null) {
        final dir = await _channel.invokeMethod<String>('getTempDir');
        final out = File('${dir ?? Directory.systemTemp.path}/img_${DateTime.now().millisecondsSinceEpoch}.png');
        await out.writeAsBytes(processed, flush: true);
        finalPath = out.path;
      }
      await _channel.invokeMethod('insertToGallery', {'path': finalPath, 'isVideo': false});
      _toast('Photo saved');
    } catch (e) {
      _toast('Capture failed: $e');
    }
  }

  Future<void> _startVideo() async {
    try {
      await _channel.invokeMethod('setFpsMode', {'mode': _mode == 'slowmo' ? 'slowmo' : 'normal'});
      final path = await _channel.invokeMethod<String>('startVideo');
      if (path == null) return;
      setState(() {
        _recording = true;
        _recordSeconds = 0;
      });
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _recordSeconds++);
      });
    } catch (e) {
      _toast('Record failed: $e');
    }
  }

  Future<void> _stopVideo() async {
    _recordTimer?.cancel();
    try {
      final path = await _channel.invokeMethod<String>('stopVideo');
      if (path != null) {
        await _channel.invokeMethod('insertToGallery', {'path': path, 'isVideo': true});
        _toast('Video saved');
      }
    } catch (e) {
      _toast('Stop failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _recording = false;
          _recordSeconds = 0;
        });
      }
    }
  }

  void _onPreviewTap(TapUpDetails d, Size size) {
    final x = (d.localPosition.dx / size.width).clamp(0.0, 1.0);
    final y = (d.localPosition.dy / size.height).clamp(0.0, 1.0);
    setState(() => _focusPoint = d.localPosition);
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _focusPoint = null);
    });
    _channel.invokeMethod('setFocusPoint', {'x': x, 'y': y});
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _topBar(),
            Expanded(child: _preview()),
            if (_mode != 'photo') _modeHint(),
            _controlPanel(),
            _bottomControls(),
            if (_proOpen) _proPanel(),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.photo_library, color: Colors.white),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const GalleryPage()),
            ),
          ),
          const Spacer(),
          _flashButton(),
          _timerButton(),
          IconButton(
            icon: Icon(_proOpen ? Icons.tune : Icons.tune_outlined, color: _proOpen ? Colors.amber : Colors.white),
            onPressed: () {
              setState(() => _proOpen = !_proOpen);
              _sendManual();
            },
          ),
          IconButton(
            icon: const Icon(Icons.cameraswitch, color: Colors.white),
            onPressed: _flipCamera,
          ),
        ],
      ),
    );
  }

  Widget _flashButton() {
    final (icon, label) = switch (_flash) {
      'torch' => (Icons.flash_on, 'Torch'),
      'on' => (Icons.flash_auto, 'Flash on'),
      'auto' => (Icons.flash_auto, 'Flash auto'),
      _ => (Icons.flash_off, 'Flash off'),
    };
    return TextButton.icon(
      onPressed: _cycleFlash,
      icon: Icon(icon, color: Colors.white, size: 20),
      label: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
    );
  }

  Widget _timerButton() {
    return PopupMenuButton<int>(
      icon: Icon(
        _timerSeconds == 0 ? Icons.timer_off_outlined : Icons.timer,
        color: Colors.white,
      ),
      onSelected: (v) => setState(() => _timerSeconds = v),
      itemBuilder: (_) => [0, 3, 10]
          .map((s) => PopupMenuItem(value: s, child: Text(s == 0 ? 'Timer off' : '${s}s timer')))
          .toList(),
    );
  }

  Widget _preview() {
    if (!_ready || _textureId == null) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        return GestureDetector(
          onTapUp: (d) => _onPreviewTap(d, constraints.biggest),
          child: Center(
            child: AspectRatio(
              aspectRatio: _previewAspect,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColorFiltered(
                    colorFilter: ui.ColorFilter.matrix(_filter.matrix),
                    child: ImageFiltered(
                      imageFilter: _beauty > 0.1
                          ? ui.ImageFilter.blur(sigmaX: _beauty, sigmaY: _beauty)
                          : ui.ImageFilter.blur(sigmaX: 0, sigmaY: 0),
                      child: Texture(textureId: _textureId!),
                    ),
                  ),
                  if (_focusPoint != null)
                    Positioned(
                      left: _focusPoint!.dx - 30,
                      top: _focusPoint!.dy - 30,
                      child: Container(
                        width: 60,
                        height: 60,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.yellow, width: 2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  if (_countdown != null)
                    Center(
                      child: Text(
                        '$_countdown',
                        style: const TextStyle(color: Colors.white, fontSize: 96, fontWeight: FontWeight.bold),
                      ),
                    ),
                  if (_recording)
                    Positioned(
                      top: 12,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.red.withValues(alpha: 0.8),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _formatTime(_recordSeconds),
                            style: const TextStyle(color: Colors.white, fontSize: 16),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _formatTime(int s) =>
      '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  Widget _modeHint() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        _mode == 'slowmo' ? 'Slo-mo: recording high frame rate' : 'Video',
        style: const TextStyle(color: Colors.white70, fontSize: 12),
      ),
    );
  }

  Widget _controlPanel() {
    return Column(
      children: [
        // mode selector
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'photo', label: Text('Photo', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 'video', label: Text('Video', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 'slowmo', label: Text('Slo-mo', style: TextStyle(fontSize: 12))),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() => _mode = s.first),
          ),
        ),
        // filters
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: CameraFilter.all.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final f = CameraFilter.all[i];
              final sel = i == _filterIndex;
              return ChoiceChip(
                label: Text(f.name, style: const TextStyle(fontSize: 11)),
                selected: sel,
                onSelected: (_) => setState(() => _filterIndex = i),
                selectedColor: Colors.white,
                labelStyle: TextStyle(color: sel ? Colors.black : Colors.white),
                backgroundColor: Colors.white24,
                side: BorderSide.none,
              );
            },
          ),
        ),
        // beauty slider
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          child: Row(
            children: [
              const Icon(Icons.face_retouching_natural, color: Colors.white70, size: 18),
              Expanded(
                child: Slider(
                  value: _beauty,
                  min: 0,
                  max: 6,
                  divisions: 12,
                  onChanged: (v) => setState(() => _beauty = v),
                ),
              ),
              Text('${_beauty.toStringAsFixed(1)}', style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ],
          ),
        ),
        // zoom slider
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Row(
            children: [
              const Icon(Icons.zoom_out, color: Colors.white70, size: 18),
              Expanded(
                child: Slider(
                  value: _zoom,
                  min: 1.0,
                  max: _maxZoom,
                  onChanged: _onZoomChanged,
                ),
              ),
              const Icon(Icons.zoom_in, color: Colors.white70, size: 18),
              Text('${_zoom.toStringAsFixed(1)}x', style: const TextStyle(color: Colors.white, fontSize: 12)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _bottomControls() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          const SizedBox(width: 48),
          GestureDetector(
            onTap: _onShutterTap,
            child: Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 4),
              ),
              child: Center(
                child: Container(
                  width: _recording ? 30 : 56,
                  height: _recording ? 30 : 56,
                  decoration: BoxDecoration(
                    shape: _recording ? BoxShape.rectangle : BoxShape.circle,
                    borderRadius: _recording ? BorderRadius.circular(6) : null,
                    color: _mode == 'photo' ? Colors.white : Colors.red,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 48,
            child: _recording
                ? const Icon(Icons.stop_circle, color: Colors.red, size: 28)
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _proPanel() {
    const shutterPresets = [
      (label: 'Auto', nanos: null),
      (label: '1/30', nanos: 33333333),
      (label: '1/60', nanos: 16666667),
      (label: '1/125', nanos: 8000000),
      (label: '1/250', nanos: 4000000),
      (label: '1/500', nanos: 2000000),
      (label: '1/1000', nanos: 1000000),
      (label: '1/2000', nanos: 500000),
      (label: '1/4000', nanos: 250000),
    ];
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.black87,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Pro Controls', style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold)),
          _sliderRow('ISO', _iso, 100, 6400, (v) {
            _iso = v;
            _sendManual();
          }),
          Row(
            children: [
              const SizedBox(width: 40, child: Text('WB', style: TextStyle(color: Colors.white70, fontSize: 12))),
              Expanded(
                child: Slider(
                  value: _wbKelvin.toDouble(),
                  min: 2800,
                  max: 10000,
                  divisions: 36,
                  onChanged: (v) {
                    setState(() => _wbKelvin = v.round());
                    _sendManual();
                  },
                ),
              ),
              Text('$_wbKelvin' 'K', style: const TextStyle(color: Colors.white, fontSize: 12)),
            ],
          ),
          Wrap(
            spacing: 6,
            children: shutterPresets.map((p) {
              final sel = _shutterNanos == p.nanos;
              return ChoiceChip(
                label: Text(p.label, style: const TextStyle(fontSize: 11)),
                selected: sel,
                onSelected: (_) {
                  setState(() => _shutterNanos = p.nanos);
                  _sendManual();
                },
                selectedColor: Colors.amber,
                backgroundColor: Colors.white12,
                side: BorderSide.none,
              );
            }).toList(),
          ),
          _sliderRow('Focus', _focusDistance, -1, 1, (v) {
            _focusDistance = v;
            _sendManual();
          }, label2: _focusDistance < 0 ? 'Auto' : _focusDistance.toStringAsFixed(2)),
        ],
      ),
    );
  }

  Widget _sliderRow(String label, double value, double min, double max, void Function(double) onChanged, {String? label2}) {
    return Row(
      children: [
        SizedBox(width: 40, child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12))),
        Expanded(
          child: Slider(
            value: value,
            min: min,
            max: max,
            divisions: label == 'ISO' ? 32 : 40,
            onChanged: onChanged,
          ),
        ),
        Text(label2 ?? value.round().toString(), style: const TextStyle(color: Colors.white, fontSize: 12)),
      ],
    );
  }
}
