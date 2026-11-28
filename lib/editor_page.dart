import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'image_processor.dart';

/// Image editor: drag on the image to select a crop area, adjust
/// brightness / contrast / saturation, then apply.
class EditorPage extends StatefulWidget {
  final Uint8List imageBytes;

  const EditorPage({super.key, required this.imageBytes});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  ui.Image? _image;
  Offset? _dragStart;
  Offset? _dragEnd;
  double _brightness = 0;
  double _contrast = 0;
  double _saturation = 0;
  bool _processing = false;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    final codec = await ui.instantiateImageCodec(widget.imageBytes);
    final frame = await codec.getNextFrame();
    if (mounted) setState(() => _image = frame.image);
  }

  ui.Rect _fitRect(ui.Image img, Size size) {
    final imgAspect = img.width / img.height;
    final boxAspect = size.width / size.height;
    if (imgAspect > boxAspect) {
      final h = size.width / imgAspect;
      return ui.Rect.fromLTWH(0, (size.height - h) / 2, size.width, h);
    }
    final w = size.height * imgAspect;
    return ui.Rect.fromLTWH((size.width - w) / 2, 0, w, size.height);
  }

  ui.Rect? get _cropRect {
    final s = _dragStart;
    final e = _dragEnd;
    if (s == null || e == null) return null;
    final left = (s.dx < e.dx ? s.dx : e.dx).clamp(0.0, 1.0);
    final right = (s.dx < e.dx ? e.dx : s.dx).clamp(0.0, 1.0);
    final top = (s.dy < e.dy ? s.dy : e.dy).clamp(0.0, 1.0);
    final bottom = (s.dy < e.dy ? e.dy : s.dy).clamp(0.0, 1.0);
    if ((right - left) < 0.05 || (bottom - top) < 0.05) return null;
    return ui.Rect.fromLTRB(left, top, right, bottom);
  }

  Future<void> _apply() async {
    setState(() => _processing = true);
    try {
      final result = await processImageBytes(
        widget.imageBytes,
        cropRect: _cropRect,
        brightness: _brightness,
        contrast: _contrast,
        saturation: _saturation,
      );
      if (mounted && result != null) {
        Navigator.pop(context, result);
      }
    } finally {
      if (mounted) setState(() => _processing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Edit', style: TextStyle(color: Colors.white)),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          TextButton(
            onPressed: _processing ? null : _apply,
            child: const Text('Apply', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: img == null
                ? const Center(child: CircularProgressIndicator(color: Colors.white))
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final size = constraints.biggest;
                      final fit = _fitRect(img, size);
                      Offset? toNorm(Offset p) {
                        final nx = ((p.dx - fit.left) / fit.width).clamp(0.0, 1.0);
                        final ny = ((p.dy - fit.top) / fit.height).clamp(0.0, 1.0);
                        return Offset(nx, ny);
                      }

                      return GestureDetector(
                        onPanStart: (d) => setState(() {
                          _dragStart = toNorm(d.localPosition);
                          _dragEnd = _dragStart;
                        }),
                        onPanUpdate: (d) => setState(() {
                          _dragEnd = toNorm(d.localPosition);
                        }),
                        onPanEnd: (_) => setState(() {
                          // keep the selection visible; cleared on next drag
                        }),
                        child: CustomPaint(
                          size: size,
                          painter: _EditorPainter(
                            image: img,
                            cropRect: _cropRect,
                            brightness: _brightness,
                            contrast: _contrast,
                            saturation: _saturation,
                          ),
                        ),
                      );
                    },
                  ),
          ),
          _adjustSlider('Brightness', _brightness, (v) => setState(() => _brightness = v)),
          _adjustSlider('Contrast', _contrast, (v) => setState(() => _contrast = v)),
          _adjustSlider('Saturation', _saturation, (v) => setState(() => _saturation = v)),
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: Text('Drag on the image to select crop area',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _adjustSlider(String label, double value, ValueChanged<double> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ),
          Expanded(
            child: Slider(
              value: value,
              min: -1,
              max: 1,
              onChanged: onChanged,
            ),
          ),
          Text(value.toStringAsFixed(2), style: const TextStyle(color: Colors.white, fontSize: 12)),
        ],
      ),
    );
  }
}

class _EditorPainter extends CustomPainter {
  final ui.Image image;
  final ui.Rect? cropRect;
  final double brightness;
  final double contrast;
  final double saturation;

  _EditorPainter({
    required this.image,
    required this.cropRect,
    required this.brightness,
    required this.contrast,
    required this.saturation,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // fit image inside size (contain)
    final imgAspect = image.width / image.height;
    final boxAspect = size.width / size.height;
    double drawW, drawH, offX = 0, offY = 0;
    if (imgAspect > boxAspect) {
      drawW = size.width;
      drawH = size.width / imgAspect;
      offY = (size.height - drawH) / 2;
    } else {
      drawH = size.height;
      drawW = size.height * imgAspect;
      offX = (size.width - drawW) / 2;
    }
    final dst = ui.Rect.fromLTWH(offX, offY, drawW, drawH);

    var matrix = _identity;
    if (brightness != 0) matrix = multiplyColorMatrix(brightnessMatrix(brightness), matrix);
    if (contrast != 0) matrix = multiplyColorMatrix(contrastMatrix(contrast), matrix);
    if (saturation != 0) matrix = multiplyColorMatrix(saturationMatrix(saturation), matrix);

    canvas.drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      ui.Paint()..colorFilter = ui.ColorFilter.matrix(matrix),
    );

    final crop = cropRect;
    if (crop != null) {
      final r = ui.Rect.fromLTRB(
        offX + crop.left * drawW,
        offY + crop.top * drawH,
        offX + crop.right * drawW,
        offY + crop.bottom * drawH,
      );
      final dim = ui.Paint()..color = Colors.black.withValues(alpha: 0.55);
      canvas.drawRect(ui.Rect.fromLTWH(0, 0, size.width, size.height), dim);
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTRB(
          crop.left * image.width,
          crop.top * image.height,
          crop.right * image.width,
          crop.bottom * image.height,
        ),
        r,
        ui.Paint()..colorFilter = ui.ColorFilter.matrix(matrix),
      );
      canvas.drawRect(
        r,
        ui.Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_EditorPainter old) =>
      old.cropRect != cropRect ||
      old.brightness != brightness ||
      old.contrast != contrast ||
      old.saturation != saturation;
}

const List<double> _identity = [
  1, 0, 0, 0, 0,
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];
