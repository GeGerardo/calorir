import 'package:flutter/services.dart';

import 'camera_backend.dart';
import 'src/rust/api/camera.dart' as native;

typedef AndroidUsbConnection = ({int id, int fd, String? serial});
typedef ConnectAndroidFd = Future<int> Function({
  required int fd,
  String? serial,
  required native.Palette palette,
  required bool minSpan,
});

class AndroidUsbHost {
  const AndroidUsbHost();

  static const _channel = MethodChannel('mobir3_usb/android_usb');

  Future<AndroidUsbConnection> open() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'openDevice',
    );
    return (
      id: result!['id'] as int,
      fd: result['fd'] as int,
      serial: result['serial'] as String?,
    );
  }

  Future<void> close(int id) =>
      _channel.invokeMethod<void>('closeDevice', {'id': id});
}

class AndroidCameraBackend implements CameraBackend {
  AndroidCameraBackend({
    this._host = const AndroidUsbHost(),
    this._rust = const RustCameraBackend(),
    this._connectFd = native.connectFd,
  });

  final AndroidUsbHost _host;
  final CameraBackend _rust;
  final ConnectAndroidFd _connectFd;
  ({int sessionId, int hostId})? _connection;

  @override
  Future<int> connect(native.Palette palette, bool minSpan) async {
    final opened = await _host.open();
    try {
      final id = await _connectFd(
        fd: opened.fd,
        serial: opened.serial,
        palette: palette,
        minSpan: minSpan,
      );
      _connection = (sessionId: id, hostId: opened.id);
      return id;
    } catch (_) {
      await _host.close(opened.id);
      rethrow;
    }
  }

  @override
  Future<void> disconnect(int id) async {
    try {
      await _rust.disconnect(id);
    } catch (_) {
      // Rust owns a duplicate, so the Android host can close its connection
      // even if the worker has not finished stopping. Preserve the stop error.
      await _close(id).catchError((Object _) {});
      rethrow;
    }
    await _close(id);
  }

  @override
  Future<native.CameraSnapshot> poll(int id) async {
    final snapshot = await _rust.poll(id);
    if (snapshot.phase == native.CameraPhase.disconnected) await _close(id);
    return snapshot;
  }

  Future<void> _close(int id) async {
    final connection = _connection;
    if (connection == null || connection.sessionId != id) return;
    _connection = null;
    await _host.close(connection.hostId);
  }

  @override
  Future<void> command(int id, native.CameraCommand command) =>
      _rust.command(id, command);

  @override
  Future<void> setDisplayOptions(int id, native.PreviewOptions options) =>
      _rust.setDisplayOptions(id, options);

  @override
  Future<Uint8List> paletteLut(native.Palette palette) =>
      _rust.paletteLut(palette);
}
