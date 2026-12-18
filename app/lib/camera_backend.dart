import 'dart:typed_data';

import 'src/rust/api/camera.dart' as native;

abstract interface class CameraBackend {
  Future<int> connect(native.Palette palette, bool minSpan);
  Future<void> disconnect(int id);
  Future<native.CameraSnapshot> poll(int id);
  Future<void> command(int id, native.CameraCommand command);
  Future<void> setDisplayOptions(int id, native.PreviewOptions options);
  Future<Uint8List> paletteLut(native.Palette palette);
}

class RustCameraBackend implements CameraBackend {
  const RustCameraBackend();

  @override
  Future<int> connect(native.Palette palette, bool minSpan) =>
      native.connect(palette: palette, minSpan: minSpan);

  @override
  Future<void> disconnect(int id) => native.disconnect(sessionId: id);

  @override
  Future<native.CameraSnapshot> poll(int id) =>
      native.pollCamera(sessionId: id);

  @override
  Future<void> command(int id, native.CameraCommand command) =>
      native.sendCommand(sessionId: id, command: command);

  @override
  Future<void> setDisplayOptions(int id, native.PreviewOptions options) =>
      native.setDisplayOptions(sessionId: id, options: options);

  @override
  Future<Uint8List> paletteLut(native.Palette palette) =>
      native.paletteLut(palette: palette);
}
