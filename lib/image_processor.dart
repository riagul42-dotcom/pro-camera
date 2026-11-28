import 'dart:typed_data';
import 'dart:ui' as ui;

/// Multiplies two 4x5 row-major color matrices (20 floats each).
/// Returns a matrix equivalent to applying [b] first, then [a].
List<double> multiplyColorMatrix(List<double> a, List<double> b) {
  final out = List<double>.filled(20, 0);
  for (var row = 0; row < 4; row++) {
    for (var col = 0; col < 4; col++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[row * 5 + k] * b[k * 5 + col];
      }
      out[row * 5 + col] = sum;
    }
    var offset = 0.0;
    for (var k = 0; k < 4; k++) {
      offset += a[row * 5 + k] * b[k * 5 + 4];
    }
    out[row * 5 + 4] = offset + a[row * 5 + 4];
  }
  return out;
}

List<double> brightnessMatrix(double amount) {
  // amount in -1..1
  final v = amount * 255;
  return [
    1, 0, 0, 0, v,
    0, 1, 0, 0, v,
    0, 0, 1, 0, v,
    0, 0, 0, 1, 0,
  ];
}

List<double> contrastMatrix(double amount) {
  // amount in -1..1
  final f = (259 * (amount * 255 + 255)) / (255 * (259 - amount * 255));
  final t = 128 - f * 128;
  return [
    f, 0, 0, 0, t,
    0, f, 0, 0, t,
    0, 0, f, 0, t,
    0, 0, 0, 1, 0,
  ];
}

List<double> saturationMatrix(double amount) {
  // amount in -1..1
  final s = amount + 1.0;
  final ir = 0.2126 * (1 - s);
  final ig = 0.7152 * (1 - s);
  final ib = 0.0722 * (1 - s);
  return [
    ir + s, ig, ib, 0, 0,
    ir, ig + s, ib, 0, 0,
    ir, ig, ib + s, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

/// Applies crop (normalized rect), color matrix, brightness/contrast/
/// saturation adjustments and gaussian blur (beauty smoothing) to [bytes]
/// using the GPU-accelerated dart:ui canvas. Returns PNG bytes.
Future<Uint8List?> processImageBytes(
  Uint8List bytes, {
  ui.Rect? cropRect,
  List<double>? colorMatrix,
  double beautySigma = 0,
  double brightness = 0,
  double contrast = 0,
  double saturation = 0,
}) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final src = frame.image;

    ui.Rect srcRect = ui.Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble());
    if (cropRect != null) {
      srcRect = ui.Rect.fromLTRB(
        (cropRect.left * src.width).clamp(0, src.width).toDouble(),
        (cropRect.top * src.height).clamp(0, src.height).toDouble(),
        (cropRect.right * src.width).clamp(0, src.width).toDouble(),
        (cropRect.bottom * src.height).clamp(0, src.height).toDouble(),
      );
      if (srcRect.width < 2 || srcRect.height < 2) srcRect = ui.Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble());
    }

    final outW = srcRect.width.round();
    final outH = srcRect.height.round();

    // Compose adjustment matrices: filter * saturation * contrast * brightness
    var matrix = colorMatrix ?? _identity;
    if (brightness != 0) matrix = multiplyColorMatrix(brightnessMatrix(brightness), matrix);
    if (contrast != 0) matrix = multiplyColorMatrix(contrastMatrix(contrast), matrix);
    if (saturation != 0) matrix = multiplyColorMatrix(saturationMatrix(saturation), matrix);

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final dst = ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble());
    final paint = ui.Paint()
      ..colorFilter = ui.ColorFilter.matrix(matrix)
      ..imageFilter = beautySigma > 0.1
          ? ui.ImageFilter.blur(sigmaX: beautySigma, sigmaY: beautySigma)
          : null;
    canvas.drawImageRect(src, srcRect, dst, paint);
    final picture = recorder.endRecording();
    final outImage = await picture.toImage(outW, outH);
    final byteData = await outImage.toByteData(format: ui.ImageByteFormat.png);
    src.dispose();
    outImage.dispose();
    return byteData?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}

const List<double> _identity = [
  1, 0, 0, 0, 0,
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];
