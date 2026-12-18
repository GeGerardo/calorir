import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/src/rust/api/camera.dart';
import 'package:mobir3_viewer/src/rust/frb_generated.dart';

void main() {
  test('loads the native library and calls the Rust session API', () async {
    await RustLib.init();
    final white = await paletteLut(palette: Palette.gray);
    final black = await paletteLut(palette: Palette.blackHot);
    expect(white.length, 1024);
    expect(black.length, 1024);
    expect(white.sublist(0, 4), [0, 0, 0, 255]);
    expect(black.sublist(0, 4), [255, 255, 255, 255]);
    expect(black.sublist(1020), [0, 0, 0, 255]);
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
