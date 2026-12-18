import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'src/rust/api/camera.dart';
import 'viewer_geometry.dart';

enum ThermalMarker { center, high, low }

typedef PixelReading = ({int x, int y, int value});

Map<ThermalMarker, PixelReading> cropReadings(
  PreviewFrame frame,
  SensorCrop crop,
  Set<ThermalMarker> enabled,
  Offset center, {
  Map<ThermalMarker, PixelReading> previous = const {},
}) {
  if (enabled.isEmpty || frame.y16.length != frame.width * frame.height) {
    return {};
  }
  final centerX = (center.dx * frame.width).floor().clamp(
    crop.left,
    crop.right - 1,
  );
  final centerY = (center.dy * frame.height).floor().clamp(
    crop.top,
    crop.bottom - 1,
  );
  PixelReading read(int x, int y) =>
      (x: x, y: y, value: frame.y16[y * frame.width + x]);
  final middle = read(centerX, centerY);
  var high = middle;
  var low = middle;
  if (enabled.contains(ThermalMarker.high) ||
      enabled.contains(ThermalMarker.low)) {
    for (var y = crop.top; y < crop.bottom; y++) {
      for (var x = crop.left; x < crop.right; x++) {
        final value = frame.y16[y * frame.width + x];
        if (value > high.value) high = (x: x, y: y, value: value);
        if (value < low.value) low = (x: x, y: y, value: value);
      }
    }
  }
  PixelReading stabilize(ThermalMarker marker, PixelReading candidate) {
    final old = previous[marker];
    if (old == null ||
        old.x < crop.left ||
        old.x >= crop.right ||
        old.y < crop.top ||
        old.y >= crop.bottom) {
      return candidate;
    }
    final current = read(old.x, old.y);
    // Keep the old location only while it is within sensor noise of the best.
    return (current.value - candidate.value).abs() < 4 ? current : candidate;
  }

  return {
    if (enabled.contains(ThermalMarker.center)) ThermalMarker.center: middle,
    if (enabled.contains(ThermalMarker.high))
      ThermalMarker.high: stabilize(ThermalMarker.high, high),
    if (enabled.contains(ThermalMarker.low))
      ThermalMarker.low: stabilize(ThermalMarker.low, low),
  };
}

class ThermalMarkerTracker {
  Duration? _sampledAt;
  ({Rect image, Size viewport, Size sensor, int turns})? _view;
  Set<ThermalMarker> _enabled = const {};
  ({String? range, int flags, bool stuck})? _status;
  Map<ThermalMarker, PixelReading> _readings = const {};

  Map<ThermalMarker, PixelReading> update(
    PreviewFrame frame,
    ViewportGeometry geometry,
    Set<ThermalMarker> enabled,
    Duration now,
  ) {
    final view = (
      image: geometry.image,
      viewport: geometry.viewport,
      sensor: geometry.sensor,
      turns: geometry.turns,
    );
    final status = (
      range: frame.reportedRange,
      flags: frame.shutterFlags ?? 0,
      stuck: frame.stuck,
    );
    final reset = _status != status || _view?.sensor != view.sensor;
    final sampledAt = _sampledAt;
    if (sampledAt != null &&
        !reset &&
        _view == view &&
        setEquals(_enabled, enabled) &&
        now - sampledAt < const Duration(milliseconds: 250)) {
      return _readings;
    }
    _sampledAt = now;
    _status = status;
    _view = view;
    _enabled = enabled;
    return _readings = cropReadings(
      frame,
      geometry.crop,
      enabled,
      geometry.focus,
      previous: reset || status.flags != 0 ? const {} : _readings,
    );
  }
}

class ThermalMarkerPainter extends CustomPainter {
  ThermalMarkerPainter(this.geometry, this.readings);

  final ViewportGeometry geometry;
  final Map<ThermalMarker, PixelReading> readings;

  @override
  void paint(Canvas canvas, Size size) {
    final visible = geometry.visible;
    final used = <Rect>[];
    for (final entry in readings.entries) {
      final (label, color) = switch (entry.key) {
        ThermalMarker.center => ('CTR', const Color(0xffffffff)),
        ThermalMarker.high => ('MAX', const Color(0xffffae7c)),
        ThermalMarker.low => ('MIN', const Color(0xff91e8ff)),
      };
      final reading = entry.value;
      final projected = geometry.project(
        Offset(
          (reading.x + 0.5) / geometry.sensor.width,
          (reading.y + 0.5) / geometry.sensor.height,
        ),
      );
      final point = Offset(
        projected.dx.clamp(visible.left, visible.right),
        projected.dy.clamp(visible.top, visible.bottom),
      );
      final path = Path();
      if (entry.key == ThermalMarker.center) {
        for (final axis in [const Offset(1, 0), const Offset(0, 1)]) {
          for (final direction in [-1.0, 1.0]) {
            final start = point + axis * (direction * 4);
            final end = point + axis * (direction * 10);
            path.moveTo(start.dx, start.dy);
            path.lineTo(end.dx, end.dy);
          }
        }
      } else {
        final direction = entry.key == ThermalMarker.high ? -1.0 : 1.0;
        path.moveTo(point.dx - 5, point.dy + direction * 9);
        path.lineTo(point.dx, point.dy + direction * 2);
        path.lineTo(point.dx + 5, point.dy + direction * 9);
      }
      final stroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(
        path,
        stroke
          ..color = const Color(0xff000000)
          ..strokeWidth = 4,
      );
      canvas.drawPath(
        path,
        stroke
          ..color = color
          ..strokeWidth = 1.5,
      );
      final text = TextPainter(
        text: TextSpan(
          text: '$label ${reading.value} Y16',
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final width = text.width + 8;
      final height = text.height + 4;
      if (size.width >= width + 4 && size.height >= height + 4) {
        for (final candidate in [
          point + const Offset(12, -12),
          point + const Offset(12, 12),
          point - Offset(width + 12, 12),
          point - Offset(width + 12, -12),
        ]) {
          final rect = Rect.fromLTWH(
            candidate.dx.clamp(2, size.width - width - 2),
            candidate.dy.clamp(2, size.height - height - 2),
            width,
            height,
          );
          if (used.any(rect.overlaps)) continue;
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(4)),
            Paint()..color = const Color(0xe6000000),
          );
          text.paint(canvas, rect.topLeft + const Offset(4, 2));
          used.add(rect);
          break;
        }
      }
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(ThermalMarkerPainter oldDelegate) =>
      oldDelegate.geometry.image != geometry.image ||
      oldDelegate.geometry.viewport != geometry.viewport ||
      oldDelegate.geometry.sensor != geometry.sensor ||
      oldDelegate.geometry.turns != geometry.turns ||
      !mapEquals(oldDelegate.readings, readings);
}
