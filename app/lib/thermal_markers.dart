import 'package:flutter/rendering.dart';

import 'src/rust/api/camera.dart';
import 'viewer_geometry.dart';

enum ThermalMarker { center, high, low }

typedef PixelReading = ({int x, int y, int value});

Map<ThermalMarker, PixelReading> cropReadings(
  PreviewFrame frame,
  SensorCrop crop,
  Set<ThermalMarker> enabled,
  Offset center,
) {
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
  return {
    if (enabled.contains(ThermalMarker.center)) ThermalMarker.center: middle,
    if (enabled.contains(ThermalMarker.high)) ThermalMarker.high: high,
    if (enabled.contains(ThermalMarker.low)) ThermalMarker.low: low,
  };
}

class ThermalMarkerPainter extends CustomPainter {
  ThermalMarkerPainter(this.frame, this.geometry, this.enabled);

  final PreviewFrame frame;
  final ViewportGeometry geometry;
  final Set<ThermalMarker> enabled;

  @override
  void paint(Canvas canvas, Size size) {
    final visible = geometry.visible;
    final used = <Rect>[];
    for (final entry in cropReadings(
      frame,
      geometry.crop,
      enabled,
      geometry.focus,
    ).entries) {
      final (label, color) = switch (entry.key) {
        ThermalMarker.center => ('CTR', const Color(0xffffffff)),
        ThermalMarker.high => ('MAX', const Color(0xffffae7c)),
        ThermalMarker.low => ('MIN', const Color(0xff91e8ff)),
      };
      final reading = entry.value;
      final projected = geometry.project(
        Offset(
          (reading.x + 0.5) / frame.width,
          (reading.y + 0.5) / frame.height,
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
      oldDelegate.frame != frame ||
      oldDelegate.geometry != geometry ||
      oldDelegate.enabled != enabled;
}
