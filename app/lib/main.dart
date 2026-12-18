import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'android_camera_backend.dart';
import 'camera_backend.dart';
import 'capture_store.dart';
import 'src/rust/frb_generated.dart';
import 'viewer.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
    ),
  );
}

class Mobir3App extends StatelessWidget {
  const Mobir3App({super.key, required this.backend, this.captureStore});

  final CameraBackend backend;
  final CaptureStore? captureStore;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'MobIR 3.0 Thermal Viewer',
    theme: ThemeData(
      colorSchemeSeed: const Color(0xffffb75e),
      brightness: Brightness.dark,
    ),
    debugShowCheckedModeBanner: false,
    home: ThermalViewer(backend: backend, captureStore: captureStore),
  );
}
