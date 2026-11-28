/// Color matrices (20 floats, row-major 4x5) for real-time preview filters
/// and post-capture processing.
class CameraFilter {
  final String name;
  final List<double> matrix;

  const CameraFilter(this.name, this.matrix);

  static const identity = CameraFilter('Normal', [
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  static const vivid = CameraFilter('Vivid', [
    1.25, 0, 0, 0, 10,
    0, 1.15, 0, 0, 5,
    0, 0, 1.25, 0, -10,
    0, 0, 0, 1, 0,
  ]);

  static const warm = CameraFilter('Warm', [
    1.1, 0, 0, 0, 15,
    0, 1.0, 0, 0, 5,
    0, 0, 0.85, 0, -10,
    0, 0, 0, 1, 0,
  ]);

  static const cool = CameraFilter('Cool', [
    0.9, 0, 0, 0, -5,
    0, 1.0, 0, 0, 0,
    0, 0, 1.15, 0, 15,
    0, 0, 0, 1, 0,
  ]);

  static const bAndW = CameraFilter('B&W', [
    0.299, 0.587, 0.114, 0, 0,
    0.299, 0.587, 0.114, 0, 0,
    0.299, 0.587, 0.114, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  static const sepia = CameraFilter('Sepia', [
    0.393, 0.769, 0.189, 0, 0,
    0.349, 0.686, 0.168, 0, 0,
    0.272, 0.534, 0.131, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  static const vintage = CameraFilter('Vintage', [
    0.9, 0.1, 0, 0, 10,
    0.1, 0.9, 0.05, 0, 5,
    0, 0.05, 0.9, 0, -15,
    0, 0, 0, 1, 0,
  ]);

  static const fade = CameraFilter('Fade', [
    0.85, 0.05, 0.05, 0, 25,
    0.05, 0.85, 0.05, 0, 25,
    0.05, 0.05, 0.85, 0, 25,
    0, 0, 0, 1, 0,
  ]);

  static const drama = CameraFilter('Drama', [
    1.4, 0, 0, 0, -30,
    0, 1.2, 0, 0, -15,
    0, 0, 1.3, 0, -40,
    0, 0, 0, 1, 0,
  ]);

  static const all = [identity, vivid, warm, cool, bAndW, sepia, vintage, fade, drama];
}
