import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/android_camera_backend.dart';
import 'package:mobir3_viewer/src/rust/api/camera.dart';

import 'viewer_test.dart' show FakeCamera;

class FakeUsbHost extends AndroidUsbHost {
  final events = <String>[];
  int _id = 0;

  @override
  Future<AndroidUsbConnection> open() async {
    events.add('open');
    return (id: ++_id, fd: 17, serial: 'ZC23A');
  }

  @override
  Future<void> close(int id) async => events.add('close $id');
}

void main() {
  test(
    'closes the Android USB connection even when the Rust worker fails to stop',
    () async {
      final host = FakeUsbHost();
      final rust = FakeCamera()..disconnectError = 'still stopping';
      final backend = AndroidCameraBackend(
        host: host,
        rust: rust,
        connectFd:
            ({required fd, serial, required palette, required minSpan}) async {
              expect(
                (fd, serial, palette, minSpan),
                (17, 'ZC23A', Palette.gray, true),
              );
              host.events.add('start Rust');
              return 42;
            },
      );
      final id = await backend.connect(Palette.gray, true);
      final disconnect = backend.disconnect(id);
      expect(rust.disconnects, 1);
      expect(host.events, ['open', 'start Rust']);
      await expectLater(disconnect, throwsStateError);
      expect(host.events, ['open', 'start Rust', 'close 1']);
      rust.disconnectError = null;
      await backend.disconnect(id);
      expect(rust.disconnects, 2);
      await backend.poll(id);
      expect(host.events, ['open', 'start Rust', 'close 1']);
    },
  );

  test('closes the host connection when the Rust call fails', () async {
    final host = FakeUsbHost();
    final backend = AndroidCameraBackend(
      host: host,
      connectFd:
          ({required fd, serial, required palette, required minSpan}) async {
            throw StateError('could not start');
          },
    );
    await expectLater(backend.connect(Palette.gray, true), throwsStateError);
    expect(host.events, ['open', 'close 1']);
  });

  test(
    'closes on unplug and ignores a disconnected poll for an old session',
    () async {
      final host = FakeUsbHost();
      final rust = FakeCamera();
      var sessionId = 0;
      final backend = AndroidCameraBackend(
        host: host,
        rust: rust,
        connectFd: ({
          required fd,
          serial,
          required palette,
          required minSpan,
        }) async => ++sessionId,
      );
      final first = await backend.connect(Palette.gray, true);
      final pending = rust.pendingPoll = Completer<CameraSnapshot>();
      final stalePoll = backend.poll(first);
      await backend.disconnect(first);
      final second = await backend.connect(Palette.gray, true);
      pending.complete(rust.snapshot());
      await stalePoll;
      expect(host.events, ['open', 'close 1', 'open']);
      rust.error = 'USB disconnected';
      expect((await backend.poll(second)).error, 'USB disconnected');
      expect(host.events, ['open', 'close 1', 'open', 'close 2']);
    },
  );
}
