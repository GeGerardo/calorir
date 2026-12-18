import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/camera_backend.dart';
import 'package:mobir3_viewer/main.dart';
import 'package:mobir3_viewer/src/rust/api/camera.dart';

class FakeCamera implements CameraBackend {
  var connections = 0;
  var phase = CameraPhase.streaming;
  String? error;
  String? commandError;
  String? disconnectError;
  PreviewFrame? preview;
  Completer<CameraSnapshot>? pendingPoll;
  Completer<void>? pendingConnect;
  var disconnects = 0;
  final commands = <CameraCommand>[];
  final options = <(Palette, bool)>[];

  @override
  Future<int> connect(Palette palette, bool minSpan) async {
    await pendingConnect?.future;
    phase = CameraPhase.streaming;
    error = null;
    return ++connections;
  }

  @override
  Future<void> disconnect(int id) async {
    disconnects++;
    if (disconnectError case final error?) throw StateError(error);
    phase = CameraPhase.disconnected;
  }

  @override
  Future<CameraSnapshot> poll(int id) async {
    final pending = pendingPoll;
    pendingPoll = null;
    if (pending != null) return pending.future;
    final frame = preview;
    preview = null;
    return snapshot(preview: frame);
  }

  CameraSnapshot snapshot({PreviewFrame? preview}) => CameraSnapshot(
    phase: phase,
    model: 'ZC23A',
    error: error,
    preview: preview,
    stats: StreamStats(
      frames: 31,
      seconds: 1,
      cameraFps: 30,
      maxGap: 0.04,
      initialDroppedBytes: BigInt.zero,
      initialBadEndMarkers: BigInt.zero,
      streamDroppedBytes: BigInt.zero,
      streamBadEndMarkers: BigInt.zero,
      uiDroppedFrames: 0,
    ),
  );

  @override
  Future<void> command(int id, CameraCommand command) async {
    commands.add(command);
    if (commandError case final error?) throw StateError(error);
  }

  @override
  Future<void> setDisplayOptions(int id, PreviewOptions next) async =>
      options.add((next.palette, next.minSpan));

  @override
  Future<Uint8List> paletteLut(Palette palette) async => Uint8List(1024);
}

void main() {
  testWidgets('shows the USB error message without the platform wrapper', (
    tester,
  ) async {
    final connect = Completer<void>();
    final camera = FakeCamera()..pendingConnect = connect;
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    connect.completeError(
      PlatformException(
        code: 'usb_permission',
        message: 'USB permission denied',
      ),
    );
    await tester.pump();
    expect(find.text('USB permission denied'), findsOneWidget);
    expect(find.text('Reconnect'), findsOneWidget);
  });

  testWidgets(
    'stops an Android session when backgrounded during connect or streaming',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final camera = FakeCamera()..pendingConnect = Completer<void>();
      await tester.pumpWidget(Mobir3App(backend: camera));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(camera.disconnects, 0);
      camera.pendingConnect!.complete();
      await tester.pump();
      expect(camera.disconnects, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('Streaming | ZC23A'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(camera.disconnects, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(camera.disconnects, 2);
    },
  );

  for (final size in [const Size(360, 800), const Size(800, 360)]) {
    testWidgets('fits the preview and an error at $size', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final camera = FakeCamera();
      await tester.pumpWidget(Mobir3App(backend: camera));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      camera.phase = CameraPhase.disconnected;
      camera.error = 'Could not open the camera. Check the USB connection and try reconnecting.';
      await tester.pump(const Duration(milliseconds: 32));
      expect(tester.takeException(), isNull);
      expect(find.text('Reconnect'), findsOneWidget);
    });
  }

  testWidgets('ignores held camera shortcuts and clears a recovered error', (
    tester,
  ) async {
    final camera = FakeCamera()..commandError = 'Camera is busy';
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    await tester.pump();
    expect(camera.commands, [CameraCommand.shutter]);
    expect(find.textContaining('Camera is busy'), findsOneWidget);

    camera.commandError = null;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pump();
    expect(camera.commands, [CameraCommand.shutter, CameraCommand.nuc]);
    expect(find.textContaining('Camera is busy'), findsNothing);
    await tester.tap(find.text('Disconnect'));
    await tester.pump();
  });

  testWidgets('continues polling if disconnect times out', (tester) async {
    final camera = FakeCamera()
      ..disconnectError = 'Camera is still shutting down';
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    await tester.tap(find.text('Disconnect'));
    await tester.pump();
    expect(
      find.textContaining('Camera is still shutting down'),
      findsOneWidget,
    );
    expect(find.text('Disconnect'), findsOneWidget);

    camera.phase = CameraPhase.disconnected;
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.text('Connect'), findsOneWidget);
  });

  testWidgets('renders RGBA and ignores a late poll from the previous session', (
    tester,
  ) async {
    final camera = FakeCamera()
      ..preview = PreviewFrame(
        width: 2,
        height: 2,
        rgba: Uint8List.fromList(List.filled(16, 255)),
        y16: Int16List.fromList([-50, 0, 0, 10]),
        displayWindow: const DisplayWindow(low: -50, high: 10),
        palette: Palette.inferno,
        contrastLocked: false,
        minY16: -50,
        maxY16: 10,
        reportedRange: 'Low',
        shutterFlags: 5,
        stuck: false,
        telemetryAvailable: true,
      );
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.pump(const Duration(milliseconds: 32));
      // The engine decodes ui.Image outside the widget test's simulated clock.
      final deadline = Stopwatch()..start();
      while (find.byType(RawImage).evaluate().isEmpty &&
          deadline.elapsed < const Duration(seconds: 1)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect((image.width, image.height), (2, 2));
    expect(find.textContaining('[SHUTTER]'), findsOneWidget);

    final pending = camera.pendingPoll = Completer<CameraSnapshot>();
    await tester.pump(const Duration(milliseconds: 32));
    expect(camera.pendingPoll, isNull);
    await tester.tap(find.text('Disconnect'));
    await tester.pump();
    await tester.tap(find.text('Connect'));
    await tester.pump();
    pending.complete(
      CameraSnapshot(
        phase: CameraPhase.disconnected,
        error: 'Stale USB error',
        stats: camera.snapshot().stats,
      ),
    );
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.text('Streaming | ZC23A'), findsOneWidget);
    expect(find.byType(RawImage), findsNothing);
    expect(find.text('Stale USB error'), findsNothing);
    await tester.tap(find.text('Disconnect'));
    await tester.pump();
  });

  testWidgets('connects, sends controls, and reconnects after a USB error', (
    tester,
  ) async {
    final camera = FakeCamera();
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.text('Streaming | ZC23A'), findsOneWidget);

    await tester.tap(find.text('Shutter'));
    await tester.tap(find.text('NUC'));
    await tester.tap(find.text('High'));
    await tester.tap(find.text('Low'));
    await tester.tap(find.text('Inferno'));
    await tester.tap(find.text('Minimum contrast span'));
    await tester.pump();
    expect(camera.commands, [
      CameraCommand.shutter,
      CameraCommand.nuc,
      CameraCommand.high,
      CameraCommand.low,
    ]);
    expect(camera.options, [(Palette.hot, true), (Palette.hot, false)]);

    camera.phase = CameraPhase.disconnected;
    camera.error = 'Bulk IN: endpoint stalled';
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.text('Bulk IN: endpoint stalled'), findsOneWidget);
    expect(find.textContaining('31 frames'), findsOneWidget);
    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(camera.connections, 2);
    expect(find.text('Streaming | ZC23A'), findsOneWidget);

    await tester.tap(find.text('Disconnect'));
    await tester.pump();
    expect(find.text('Connect'), findsOneWidget);
  });
}
