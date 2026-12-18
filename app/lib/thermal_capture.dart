import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

Future<Uint8List> encodeThermalPng(ui.Image source, int turns) async {
  final width = (turns.isEven ? source.width : source.height) * 3;
  final height = (turns.isEven ? source.height : source.width) * 3;
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..translate(width / 2, height / 2)
    ..rotate((turns % 4) * math.pi / 2)
    ..scale(3)
    ..drawImage(
      source,
      ui.Offset(-source.width / 2, -source.height / 2),
      ui.Paint()..filterQuality = ui.FilterQuality.low,
    );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw StateError('Could not encode the photo');
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Uint8List encodeY16Npy(Int16List samples, int width, int height) {
  if (width <= 0 || height <= 0 || samples.length != width * height) {
    throw ArgumentError('Invalid Y16 frame size');
  }
  const prefixLength = 10;
  final description =
      "{'descr': '<i2', 'fortran_order': False, 'shape': ($height, $width), }";
  final padding = -(prefixLength + description.length + 1) % 64;
  final header = ascii.encode('$description${' ' * padding}\n');
  final bytes = Uint8List(prefixLength + header.length + samples.lengthInBytes);
  bytes.setAll(0, [0x93, 0x4e, 0x55, 0x4d, 0x50, 0x59, 1, 0]);
  final data = ByteData.sublistView(bytes);
  data.setUint16(8, header.length, Endian.little);
  bytes.setAll(prefixLength, header);
  var offset = prefixLength + header.length;
  for (final sample in samples) {
    data.setInt16(offset, sample, Endian.little);
    offset += 2;
  }
  return bytes;
}
