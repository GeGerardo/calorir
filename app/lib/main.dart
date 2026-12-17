import 'package:material_ui/material_ui.dart';

import 'camera_backend.dart';
import 'src/rust/frb_generated.dart';
import 'viewer.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  runApp(const Mobir3App(backend: RustCameraBackend()));
}

class Mobir3App extends StatelessWidget {
  const Mobir3App({super.key, required this.backend});

  final CameraBackend backend;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'MobIR 3.0 Thermal Viewer',
    theme: ThemeData(
      colorSchemeSeed: Colors.deepOrange,
      brightness: Brightness.dark,
    ),
    home: ThermalViewer(backend: backend),
  );
}
