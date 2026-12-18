import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/src/rust/api/camera.dart';
import 'package:mobir3_viewer/thermal_markers.dart';
import 'package:mobir3_viewer/viewer_geometry.dart';

void main() {
  const sensor = Size(256, 192);

  test('all four turns project and recover a non-square cropped frame', () {
    const viewport = Size(800, 360);
    for (var turns = 0; turns < 4; turns++) {
      final geometry = ViewportGeometry(
        viewport,
        sensor,
        turns,
        4,
        const Offset(.55, .47),
      );
      final corner = geometry.visible.bottomRight;
      expect(
        (geometry.project(geometry.unproject(corner)) - corner).distance,
        lessThan(1e-8),
      );
      expect(
        geometry.image.width / geometry.image.height,
        closeTo(turns.isEven ? 4 / 3 : 3 / 4, 1e-8),
      );
      expect(geometry.crop.left, greaterThan(0));
      expect(geometry.crop.bottom, lessThan(192));
      expect(
        (geometry.focus - const Offset(.55, .47)).distance,
        lessThan(1e-8),
      );
    }
  });

  test('letterboxed axis stays centered and samples the entire axis', () {
    final view = ViewportGeometry(
      const Size(360, 800),
      sensor,
      1,
      1.5,
      const Offset(.1, .5),
    );
    expect(view.image.center.dy, 400);
    expect((view.crop.left, view.crop.right), (0, 256));
    expect((view.crop.top, view.crop.bottom), (32, 160));
  });

  test('zoom keeps the same sample under the pointer', () {
    const viewport = Size(540, 440);
    const pointer = Offset(310, 230);
    final before = ViewportGeometry(viewport, sensor, 3, 2, sensorCenter);
    final anchor = before.unproject(pointer);
    final after = ViewportGeometry(
      viewport,
      sensor,
      3,
      3,
      before.focusFor(anchor, pointer, 3),
    );
    expect((after.project(anchor) - pointer).distance, lessThan(1e-8));
  });

  test('signed crop extrema exclude an offscreen outlier', () {
    final y16 = Int16List(256 * 192);
    final view = ViewportGeometry(
      const Size(512, 384),
      sensor,
      0,
      2,
      sensorCenter,
    );
    y16[0] = 1000;
    y16[48 * 256 + 64] = -80;
    y16[143 * 256 + 191] = 60;
    final readings = cropReadings(
      PreviewFrame(
        width: 256,
        height: 192,
        rgba: Uint8List(0),
        y16: y16,
        displayWindow: const DisplayWindow(low: -32, high: 32),
        palette: Palette.gray,
        contrastLocked: false,
        minY16: -80,
        maxY16: 1000,
        stuck: false,
        telemetryAvailable: false,
      ),
      view.crop,
      ThermalMarker.values.toSet(),
      view.focus,
    );
    expect(readings[ThermalMarker.high], (x: 191, y: 143, value: 60));
    expect(readings[ThermalMarker.low], (x: 64, y: 48, value: -80));
    expect(readings[ThermalMarker.center], (x: 128, y: 96, value: 0));
  });
}
