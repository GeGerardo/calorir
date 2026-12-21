import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:calorir/camera_backend.dart';
import 'package:calorir/capture_store.dart';
import 'package:calorir/main.dart';
import 'package:calorir/src/rust/api/camera.dart';
import 'package:calorir/thermal_canvas.dart';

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
  final options = <PreviewOptions>[];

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
      options.add(next);

  @override
  Future<Uint8List> paletteLut(Palette palette) async => Uint8List(1024);
}

class FakeCaptureStore implements CaptureStore {
  final pending = Completer<CaptureNotice>();
  int photos = 0;

  @override
  Future<CaptureNotice> savePhoto(Uint8List png, Uint8List npy) {
    photos++;
    expect(png.sublist(0, 4), [137, 80, 78, 71]);
    expect(npy.sublist(npy.length - 2), [214, 255]); // -42, little-endian
    return pending.future;
  }
}

PreviewFrame outdoorFrame({
  int flags = 0,
  bool locked = false,
  DisplayWindow window = const DisplayWindow(low: -32, high: 32),
}) => PreviewFrame(
  width: 256,
  height: 192,
  rgba: Uint8List(256 * 192 * 4),
  y16: Int16List(256 * 192),
  displayWindow: window,
  palette: Palette.inferno,
  contrastLocked: locked,
  minY16: 0,
  maxY16: 0,
  stuck: false,
  telemetryAvailable: true,
  shutterFlags: flags,
  reportedRange: 'Low',
);

Future<void> deliverFrame(
  WidgetTester tester,
  FakeCamera camera,
  PreviewFrame frame,
) async {
  camera.preview = frame;
  await tester.runAsync(() async {
    final clock = Stopwatch()..start();
    await tester.pump(const Duration(milliseconds: 32));
    while (clock.elapsed < const Duration(seconds: 2)) {
      final canvas = tester
          .widgetList<ThermalCanvas>(find.byType(ThermalCanvas))
          .firstOrNull;
      if (identical(canvas?.preview.value?.frame, frame)) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
    fail('The thermal preview did not decode');
  });
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const display = MethodChannel('calorir/display_rotation');
  const bars = MethodChannel('calorir/viewfinder');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final barUpdates = <bool>[];
  setUp(() {
    barUpdates.clear();
    messenger.setMockMethodCallHandler(display, (_) async => null);
    messenger.setMockMethodCallHandler(bars, (call) async {
      expect(call.method, 'setImmersive');
      barUpdates.add(call.arguments as bool);
      return null;
    });
  });

  testWidgets('opens the licenses page from the connection screen', (
    tester,
  ) async {
    await tester.pumpWidget(Mobir3App(backend: FakeCamera()));
    await tester.tap(find.text('Licenses'));
    await tester.pumpAndSettle();

    expect(find.textContaining('MPL-2.0 source:'), findsOneWidget);
  });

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

  testWidgets('saves a photo once and reports its result after unplug', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final camera = FakeCamera();
    final store = FakeCaptureStore();
    await tester.pumpWidget(Mobir3App(backend: camera, captureStore: store));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    final frame = outdoorFrame();
    frame.y16.last = -42;
    await deliverFrame(tester, camera, frame);
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Save photo'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      final clock = Stopwatch()..start();
      while (store.photos == 0 && clock.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(store.photos, 1);
    camera.phase = CameraPhase.disconnected;
    camera.error = 'USB disconnected';
    await tester.pump(const Duration(milliseconds: 32));
    await tester.runAsync(() async {
      store.pending.complete((name: 'test.png + .npy', location: 'Pictures'));
      await store.pending.future;
      await tester.pump();
    });
    expect(find.text('USB disconnected'), findsOneWidget);
    expect(find.textContaining('Saved test.png + .npy'), findsOneWidget);
    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    expect(find.textContaining('Saved test.png + .npy'), findsNothing);
  });

  for (final mode in ['tray', 'clean', 'failure']) {
    testWidgets('reports the photo result in $mode mode', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final camera = FakeCamera();
      final store = FakeCaptureStore();
      await tester.pumpWidget(Mobir3App(backend: camera, captureStore: store));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      final frame = outdoorFrame();
      frame.y16.last = -42;
      await deliverFrame(tester, camera, frame);
      if (mode == 'clean') {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      } else {
        await tester.tap(find.byTooltip('Palette'));
      }
      await tester.pump();
      await tester.runAsync(() async {
        if (mode == 'clean') {
          await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
        } else {
          await tester.tap(find.byTooltip('Save photo'));
        }
        final clock = Stopwatch()..start();
        while (store.photos == 0 &&
            clock.elapsed < const Duration(seconds: 2)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(store.photos, 1);
        if (mode == 'failure') {
          store.pending.completeError(
            PlatformException(code: 'full', message: 'Disk full'),
          );
        } else {
          store.pending.complete((
            name: 'test.png + .npy',
            location: 'Pictures',
          ));
        }
        await tester.pump();
      });
      if (mode == 'failure') {
        expect(find.text('Photo save failed: Disk full'), findsOneWidget);
        expect(find.byTooltip('Close panel'), findsNothing);
        expect(find.byTooltip('Save photo'), findsOneWidget);
      } else {
        expect(find.text('Photo saved'), findsOneWidget);
        expect(
          find.byTooltip(mode == 'clean' ? 'Show controls' : 'Close panel'),
          findsOneWidget,
        );
      }
    });
  }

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
      expect(barUpdates, [true]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(camera.disconnects, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(camera.disconnects, 2);
      expect(barUpdates, [true, false]);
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
    await tester.tap(find.byTooltip('Disconnect'));
    await tester.pump();
  });

  testWidgets('continues polling if disconnect times out', (tester) async {
    final camera = FakeCamera()
      ..disconnectError = 'Camera is still shutting down';
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    await tester.tap(find.byTooltip('Disconnect'));
    await tester.pump();
    expect(
      find.textContaining('Camera is still shutting down'),
      findsOneWidget,
    );
    expect(find.byTooltip('Disconnect'), findsOneWidget);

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
    await tester.tap(find.byTooltip('Disconnect'));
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
    await tester.tap(find.byTooltip('Disconnect'));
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

    await tester.tap(find.byTooltip('Camera controls'));
    await tester.pump();
    await tester.tap(find.text('Shutter'));
    await tester.tap(find.text('NUC'));
    await tester.tap(find.text('High'));
    await tester.tap(find.text('Low'));
    await tester.tap(find.byTooltip('Palette'));
    await tester.pump();
    await tester.tap(find.text('Hot'));
    await tester.tap(find.byTooltip('Contrast'));
    await tester.pump();
    await tester.tap(find.text('Minimum contrast span'));
    await tester.pump();
    expect(camera.commands, [
      CameraCommand.shutter,
      CameraCommand.nuc,
      CameraCommand.high,
      CameraCommand.low,
    ]);
    expect(camera.options, [
      const PreviewOptions(palette: Palette.hot, minSpan: true),
      const PreviewOptions(palette: Palette.hot, minSpan: false),
    ]);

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

    await tester.tap(find.byTooltip('Disconnect'));
    await tester.pump();
    expect(find.text('Connect'), findsOneWidget);
  });

  testWidgets('compact landscape stays usable at 150% text with Clean View', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(480, 320));
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(() async {
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await tester.binding.setSurfaceSize(null);
    });
    final camera = FakeCamera();
    await tester.pumpWidget(Mobir3App(backend: camera));
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await deliverFrame(tester, camera, outdoorFrame());
    expect(tester.getSize(find.byType(ThermalCanvas)), const Size(480, 320));
    await tester.tap(find.byTooltip('Zoom in'));
    await tester.pump();
    expect(find.text('Reset 1×'), findsOneWidget);
    await tester.tap(find.text('Reset 1×'));
    await tester.pump();
    expect(
      tester.widget<ThermalCanvas>(find.byType(ThermalCanvas)).geometry.zoom,
      1,
    );
    await tester.tap(find.byTooltip('Palette'));
    await tester.pump();
    expect(find.text('White-Hot'), findsOneWidget);
    await tester.tap(find.byTooltip('Close panel'));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.pump();
    expect(find.byTooltip('Show controls'), findsOneWidget);
    await deliverFrame(tester, camera, outdoorFrame(flags: 5));
    expect(find.text('[SHUTTER]'), findsOneWidget);
    camera.phase = CameraPhase.disconnected;
    camera.error = 'USB disconnected';
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.byTooltip('Show controls'), findsNothing);
    expect(find.text('Reconnect'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'crop updates coalesce and shutter releases the exact locked window',
    (tester) async {
      final camera = FakeCamera();
      await tester.pumpWidget(Mobir3App(backend: camera));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await deliverFrame(tester, camera, outdoorFrame());
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.pump();
      expect(
        camera.options.single.crop,
        const SensorCrop(left: 0, top: 0, right: 256, bottom: 192),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pump(const Duration(milliseconds: 30));
      expect(camera.options, hasLength(1));
      await tester.pump(const Duration(milliseconds: 20));
      expect(camera.options, hasLength(2));
      expect(
        camera.options.last.crop,
        tester.widget<ThermalCanvas>(find.byType(ThermalCanvas)).geometry.crop,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.pump();
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        camera.options.last.crop,
        tester.widget<ThermalCanvas>(find.byType(ThermalCanvas)).geometry.crop,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.pump();
      expect(
        camera.options.last.locked,
        const DisplayWindow(low: -32, high: 32),
      );
      expect(camera.options.last.crop, isNull);
      await deliverFrame(tester, camera, outdoorFrame(locked: true));
      await tester.tap(find.byTooltip('Contrast'));
      await tester.pump();
      await tester.tap(find.text('Re-level'));
      await tester.pump();
      expect(camera.options.last.locked, isNull);
      const newWindow = DisplayWindow(low: 100, high: 200);
      await deliverFrame(tester, camera, outdoorFrame(window: newWindow));
      expect(camera.options.last.locked, newWindow);
      await deliverFrame(tester, camera, outdoorFrame(flags: 1, locked: true));
      expect(camera.options.last.locked, isNull);
      expect(camera.options.last.crop, isNotNull);
    },
  );

  testWidgets(
    'crop updates resume after an immediate palette change cancels a timer',
    (tester) async {
      final camera = FakeCamera();
      await tester.pumpWidget(Mobir3App(backend: camera));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await deliverFrame(tester, camera, outdoorFrame());
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pump();
      expect(camera.options, hasLength(1));

      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      final firstCrop = camera.options.last.crop;
      expect(camera.options, hasLength(2));

      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(camera.options, hasLength(3));
      expect(camera.options.last.crop, isNot(firstCrop));
      expect(
        camera.options.last.crop,
        tester.widget<ThermalCanvas>(find.byType(ThermalCanvas)).geometry.crop,
      );
    },
  );

  testWidgets(
    'held contrast lock toggles once and crop scope cannot change while locked',
    (tester) async {
      final camera = FakeCamera();
      await tester.pumpWidget(Mobir3App(backend: camera));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await deliverFrame(tester, camera, outdoorFrame());
      const key = LogicalKeyboardKey.keyK;
      await tester.sendKeyDownEvent(key);
      await tester.sendKeyRepeatEvent(key);
      await tester.sendKeyUpEvent(key);
      await tester.pump();
      expect(camera.options.single.locked, isNotNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(camera.options, hasLength(2));
      expect(camera.options.last.locked, isNull);
      expect(camera.options.last.crop, isNull);
    },
  );

  testWidgets(
    'Android follows both landscape turns and supports fixed mounts',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final camera = FakeCamera();
      await tester.pumpWidget(Mobir3App(backend: camera));
      await tester.tap(find.text('Connect'));
      await tester.pump();
      await deliverFrame(tester, camera, outdoorFrame());
      int turns() => tester
          .widget<ThermalCanvas>(find.byType(ThermalCanvas))
          .geometry
          .turns;
      Future<void> updateDisplay(int value) async {
        await messenger.handlePlatformMessage(
          display.name,
          const StandardMethodCodec().encodeSuccessEnvelope(value),
          (_) {},
        );
        await tester.pump();
      }

      expect(turns(), 3);
      await updateDisplay(1);
      expect(turns(), 2);
      await updateDisplay(3);
      expect(turns(), 0);
      await tester.tap(find.byTooltip('Rotate 90°'));
      await tester.pump();
      expect(turns(), 1);
      await tester.binding.setSurfaceSize(const Size(360, 800));
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(() async {
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        await tester.binding.setSurfaceSize(null);
      });
      await deliverFrame(
        tester,
        camera,
        outdoorFrame(window: const DisplayWindow(low: -30000, high: -29000)),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Camera controls'));
      await tester.pump();
      await tester.tap(find.text('Follow phone rotation'));
      await tester.pump();
      await updateDisplay(0);
      expect(turns(), 1);
    },
  );
}
