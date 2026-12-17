import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/src/rust/api/camera.dart';
import 'package:mobir3_viewer/src/rust/frb_generated.dart';

void main() {
  test('loads the native library and calls the Rust session API', () async {
    await RustLib.init();
    await expectLater(
      pollCamera(sessionId: 0),
      throwsA(
        predicate(
          (Object error) => error.toString().contains('Camera session ended'),
        ),
      ),
    );
  });
}
