import 'dart:math' as math;
import 'dart:ui';

import 'src/rust/api/camera.dart';

const thermalZoomMax = 8.0;
const sensorCenter = Offset(0.5, 0.5);

/// Geometry for a fitted image, in unrotated sensor coordinates (0..1).
class ViewportGeometry {
  ViewportGeometry(
    this.viewport,
    this.sensor,
    this.turns,
    this.zoom,
    Offset focus,
  ) {
    final rotated = turns.isEven ? sensor : sensor.flipped;
    final scale = math.min(
      viewport.width / rotated.width,
      viewport.height / rotated.height,
    );
    final size = rotated * (scale * zoom);
    final requested = _rotate(focus, turns);
    final center = Offset(
      _clampAxis(requested.dx, viewport.width, size.width),
      _clampAxis(requested.dy, viewport.height, size.height),
    );
    final topLeft =
        viewport.center(Offset.zero) -
        Offset(center.dx * size.width, center.dy * size.height);
    image = topLeft & size;
  }

  final Size viewport;
  final Size sensor;
  final int turns;
  final double zoom;
  late final Rect image;

  static double _clampAxis(double center, double available, double image) {
    final half = math.min(available / image, 1.0) / 2;
    return center.clamp(half, 1 - half);
  }

  static Offset _rotate(Offset point, int turns) => switch (turns % 4) {
    1 => Offset(1 - point.dy, point.dx),
    2 => Offset(1 - point.dx, 1 - point.dy),
    3 => Offset(point.dy, 1 - point.dx),
    _ => point,
  };

  Offset project(Offset point) {
    final rotated = _rotate(point, turns);
    return image.topLeft +
        Offset(rotated.dx * image.width, rotated.dy * image.height);
  }

  Offset unproject(Offset point) {
    final local = point - image.topLeft;
    return _rotate(
      Offset(local.dx / image.width, local.dy / image.height),
      -turns,
    );
  }

  Offset get focus => unproject(viewport.center(Offset.zero));

  Rect get visible => image.intersect(Offset.zero & viewport);

  SensorCrop get crop {
    final a = unproject(visible.topLeft);
    final b = unproject(visible.bottomRight);
    final width = sensor.width.toInt();
    final height = sensor.height.toInt();
    double snap(double value) =>
        (value - value.round()).abs() < 1e-8 ? value.roundToDouble() : value;
    final left = snap(math.min(a.dx, b.dx) * width).floor().clamp(0, width - 1);
    final top = snap(math.min(a.dy, b.dy) * height)
        .floor()
        .clamp(0, height - 1);
    return SensorCrop(
      left: left,
      top: top,
      right: snap(math.max(a.dx, b.dx) * width).ceil().clamp(left + 1, width),
      bottom: snap(math.max(a.dy, b.dy) * height).ceil().clamp(top + 1, height),
    );
  }

  /// Keep the given sensor point under the pointer if the pan bounds allow it.
  Offset focusFor(Offset anchor, Offset pointer, double nextZoom) {
    final size = image.size * (nextZoom / zoom);
    final delta = viewport.center(Offset.zero) - pointer;
    final center =
        _rotate(anchor, turns) +
        Offset(delta.dx / size.width, delta.dy / size.height);
    return _rotate(center, -turns);
  }
}
