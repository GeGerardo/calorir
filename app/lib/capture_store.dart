import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

typedef CaptureNotice = ({String location, String name});

abstract interface class CaptureStore {
  Future<CaptureNotice> savePhoto(Uint8List png, Uint8List npy);
}

String captureStem() {
  final time = DateTime.now().toIso8601String().replaceAll(
    RegExp(r'[-:.]'),
    '',
  );
  final suffix = Random.secure()
      .nextInt(1 << 32)
      .toRadixString(16)
      .padLeft(8, '0');
  return 'mobir3_${time}_$suffix';
}

const androidCaptureChannel = MethodChannel('mobir3_usb/capture');

class AndroidCaptureStore implements CaptureStore {
  const AndroidCaptureStore();

  @override
  Future<CaptureNotice> savePhoto(Uint8List png, Uint8List npy) async {
    final stem = captureStem();
    final location = await androidCaptureChannel.invokeMethod<String>(
      'savePhoto',
      {'stem': stem, 'png': png, 'npy': npy},
    );
    return (location: location!, name: '$stem.png + .npy');
  }
}

class WindowsCaptureStore implements CaptureStore {
  const WindowsCaptureStore({this.directory, this.createStem = captureStem});

  static const _paths = MethodChannel('mobir3_usb/desktop_paths');
  final Directory? directory;
  final String Function() createStem;

  @override
  Future<CaptureNotice> savePhoto(Uint8List png, Uint8List npy) async {
    final folder =
        directory ??
        Directory(
          '${(await _paths.invokeMethod<String>('pictures'))!}\\MobIR3',
        );
    await folder.create(recursive: true);
    final stem = createStem();
    final staging = await folder.createTemp('.mobir3-');
    final raw = File('${staging.path}/$stem.npy');
    final rendered = File('${staging.path}/$stem.png');
    File? publishedRaw;
    try {
      await raw.writeAsBytes(npy, flush: true);
      await rendered.writeAsBytes(png, flush: true);
      publishedRaw = await raw.rename('${folder.path}/$stem.npy');
      await rendered.rename('${folder.path}/$stem.png');
    } catch (_) {
      if (publishedRaw != null) await _discard(publishedRaw);
      rethrow;
    } finally {
      await _discard(staging);
    }
    return (location: folder.path, name: '$stem.png + .npy');
  }

  Future<void> _discard(FileSystemEntity entity) async {
    try {
      await entity.delete(recursive: true);
    } on FileSystemException {
      // Preserve the original write error, if any.
    }
  }
}
