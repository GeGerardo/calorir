import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/main.dart';
import 'package:mobir3_viewer/src/rust/api/camera.dart';
import 'package:mobir3_viewer/video_recorder.dart';

import 'viewer_test.dart' show FakeCamera, deliverFrame, outdoorFrame;

class FakeVideo implements VideoRecorder {
  final events = StreamController<VideoOutcome>.broadcast();
  final firstFrame = Completer<bool>();
  final stopped = Completer<VideoOutcome>();
  late String id;
  (int, int, int)? dimensions;
  int submits = 0;
  int stops = 0;

  @override
  Stream<VideoOutcome> get outcomes => events.stream;

  @override
  Future<void> start(String id, int width, int height, int turns) async {
    this.id = id;
    dimensions = (width, height, turns);
  }

  @override
  Future<bool> submit(String id, Uint8List rgba) {
    expect(id, this.id);
    expect(rgba.length, 256 * 192 * 4);
    return ++submits == 1 ? firstFrame.future : Future.value(true);
  }

  @override
  Future<VideoOutcome> stop(String id) {
    expect(id, this.id);
    stops++;
    return stopped.future;
  }
}

void main() {
  for (final background in [false, true]) {
    testWidgets(
      'finalizes Android video on ${background ? 'background' : 'unplug'}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const bars = MethodChannel('mobir3_usb/viewfinder');
        const rotation = MethodChannel('mobir3_usb/display_rotation');
        messenger.setMockMethodCallHandler(bars, (_) async => null);
        messenger.setMockMethodCallHandler(rotation, (_) async => null);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        });
        final camera = FakeCamera();
        final recorder = FakeVideo();
        addTearDown(recorder.events.close);
        await tester.pumpWidget(
          Mobir3App(backend: camera, videoRecorder: recorder),
        );
        await tester.tap(find.text('Connect'));
        await tester.pump();
        await deliverFrame(tester, camera, outdoorFrame());
        await tester.tap(find.byTooltip('Record video'));
        await tester.pump();
        expect(recorder.dimensions, (256, 192, 3));
        expect(find.textContaining('REC 00:'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.pump();
        expect(find.textContaining('REC 00:'), findsOneWidget);
        await deliverFrame(tester, camera, outdoorFrame());
        expect(recorder.submits, 1);
        recorder.firstFrame.complete(true);
        await tester.pump();
        await deliverFrame(tester, camera, outdoorFrame());
        expect(recorder.submits, 2);

        if (background) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
        } else {
          camera.phase = CameraPhase.disconnected;
          camera.error = 'USB disconnected';
        }
        await tester.pump(const Duration(milliseconds: 32));
        expect(recorder.stops, 1);
        // The native lifecycle notification and Flutter stop response can both
        // arrive. Handle the result only once.
        final saved = (id: recorder.id, location: 'Movies/MobIR3', error: null);
        recorder.events.add(saved);
        recorder.stopped.complete(saved);
        await tester.pump();
        if (background) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
        } else {
          expect(find.text('USB disconnected'), findsOneWidget);
        }
        expect(
          find.textContaining('1 recording frame skipped'),
          findsOneWidget,
        );
        expect(find.textContaining('REC 00:'), findsNothing);
      },
    );
  }

  testWidgets('encoder errors end recording without ending preview', (
    tester,
  ) async {
    final camera = FakeCamera();
    final recorder = FakeVideo();
    addTearDown(recorder.events.close);
    await tester.pumpWidget(
      Mobir3App(backend: camera, videoRecorder: recorder),
    );
    await tester.tap(find.text('Connect'));
    await tester.pump();
    await deliverFrame(tester, camera, outdoorFrame());
    await tester.tap(find.byTooltip('Record video'));
    await tester.pump();
    recorder.firstFrame.complete(true);
    recorder.events.add((
      id: recorder.id,
      location: null,
      error: 'Encoder failed',
    ));
    await tester.pump();
    expect(find.text('Video save failed: Encoder failed'), findsOneWidget);
    expect(find.byTooltip('Record video'), findsOneWidget);
    expect(find.byTooltip('Disconnect'), findsOneWidget);
    expect(find.textContaining('REC 00:'), findsNothing);
  });
}
