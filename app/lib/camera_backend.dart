import 'src/rust/api/camera.dart' as native;

abstract interface class CameraBackend {
  Future<int> connect(native.Palette palette, bool minSpan);
  Future<void> disconnect(int id);
  Future<native.CameraSnapshot> poll(int id);
  Future<void> command(int id, native.CameraCommand command);
  Future<void> setPreviewOptions(int id, native.Palette palette, bool minSpan);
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
  Future<void> setPreviewOptions(
    int id,
    native.Palette palette,
    bool minSpan,
  ) => native.setPreviewOptions(
    sessionId: id,
    palette: palette,
    minSpan: minSpan,
  );
}
