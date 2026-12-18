import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mobir3_viewer/capture_store.dart';
import 'package:mobir3_viewer/thermal_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('NumPy output stores the signed sample view in sensor order', () {
    final buffer = Int16List.fromList([900, -32768, -1, 2, 32767, 901]);
    final npy = encodeY16Npy(Int16List.sublistView(buffer, 1, 5), 2, 2);
    expect(npy.sublist(0, 8), [0x93, 0x4e, 0x55, 0x4d, 0x50, 0x59, 1, 0]);
    final endpoint = 10 + ByteData.sublistView(npy).getUint16(8, Endian.little);
    expect(endpoint % 64, 0);
    expect(
      ascii.decode(npy.sublist(10, endpoint)).trim(),
      "{'descr': '<i2', 'fortran_order': False, 'shape': (2, 2), }",
    );
    expect(npy.sublist(endpoint), [0, 128, 255, 255, 2, 0, 255, 127]);
  });

  test('PNG contains the full frame at 3× and rotates clockwise', () async {
    final pixels = Uint8List.fromList([255, 0, 0, 255, 0, 0, 255, 255]);
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: 2,
      height: 1,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final image = (await codec.getNextFrame()).image;
    addTearDown(() {
      image.dispose();
      codec.dispose();
      descriptor.dispose();
      buffer.dispose();
    });
    final png = await encodeThermalPng(image, 1);
    final decoded = await ui.instantiateImageCodec(png);
    addTearDown(decoded.dispose);
    final rotated = (await decoded.getNextFrame()).image;
    addTearDown(rotated.dispose);
    expect((rotated.width, rotated.height), (3, 6));
    final rgba = (await rotated.toByteData())!.buffer.asUint8List();
    expect(rgba.sublist(4, 8), [255, 0, 0, 255]);
    expect(rgba.sublist(64, 68), [0, 0, 255, 255]);
  });

  test('Windows store writes matching pairs with distinct names', () async {
    final directory = await Directory.systemTemp.createTemp('mobir3-test-');
    addTearDown(() => directory.delete(recursive: true));
    final store = WindowsCaptureStore(directory: directory);
    final png = Uint8List.fromList([1, 2]);
    final npy = Uint8List.fromList([3, 4]);
    final first = await store.savePhoto(png, npy);
    final second = await store.savePhoto(png, npy);
    expect(first.name, isNot(second.name));
    expect(await directory.list().length, 4);
    final stem = first.name.split('.png').first;
    expect(await File('${directory.path}/$stem.png').readAsBytes(), png);
    expect(await File('${directory.path}/$stem.npy').readAsBytes(), npy);
  });

  test(
    'Windows store rolls back the raw file if the PNG cannot be published',
    () async {
      final folder = await Directory.systemTemp.createTemp('mobir3-test-');
      addTearDown(() => folder.delete(recursive: true));
      const stem = 'mobir3_test';
      final blocked = await Directory('${folder.path}/$stem.png').create();
      final store = WindowsCaptureStore(
        directory: folder,
        createStem: () => stem,
      );
      await expectLater(
        store.savePhoto(Uint8List(1), Uint8List(1)),
        throwsA(isA<FileSystemException>()),
      );
      expect(await blocked.exists(), isTrue);
      expect(await folder.list().length, 1);
    },
  );
}
