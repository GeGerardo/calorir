import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'android_camera_backend.dart';
import 'camera_backend.dart';
import 'capture_store.dart';
import 'src/rust/frb_generated.dart';
import 'video_recorder.dart';
import 'viewer.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    for (final asset in ['THIRD_PARTY_NOTICES.md', 'LICENSE.Apache-2.0']) {
      yield LicenseEntryWithLineBreaks([
        'CalorIR preview palettes',
      ], await rootBundle.loadString(asset));
    }
  });
  await RustLib.init();
  final backend = Platform.isAndroid
      ? AndroidCameraBackend()
      : const RustCameraBackend();
  runApp(
    Mobir3App(
      backend: backend,
      captureStore: Platform.isAndroid
          ? const AndroidCaptureStore()
          : Platform.isWindows
          ? const WindowsCaptureStore()
          : null,
      videoRecorder: Platform.isAndroid ? AndroidVideoRecorder() : null,
    ),
  );
}

class Mobir3App extends StatelessWidget {
  const Mobir3App({
    super.key,
    required this.backend,
    this.captureStore,
    this.videoRecorder,
  });

  final CameraBackend backend;
  final CaptureStore? captureStore;
  final VideoRecorder? videoRecorder;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'CalorIR',
    theme: ThemeData(
      colorSchemeSeed: const Color(0xffffb75e),
      brightness: Brightness.dark,
    ),
    debugShowCheckedModeBanner: false,
    home: ThermalViewer(
      backend: backend,
      captureStore: captureStore,
      videoRecorder: videoRecorder,
    ),
  );
}
