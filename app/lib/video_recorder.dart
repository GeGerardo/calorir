import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

typedef VideoOutcome = ({String id, String? location, String? error});

abstract interface class VideoRecorder {
  Stream<VideoOutcome> get outcomes;
  Future<void> start(String id, int width, int height, int turns);
  Future<bool> submit(String id, Uint8List rgba);
  Future<VideoOutcome> stop(String id);
}

class AndroidVideoRecorder implements VideoRecorder {
  AndroidVideoRecorder() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'ended') throw MissingPluginException(call.method);
      _outcomes.add(_decode(call.arguments as Map<Object?, Object?>));
    });
  }

  static const _channel = MethodChannel('mobir3_usb/video');
  final _outcomes = StreamController<VideoOutcome>.broadcast();

  @override
  Stream<VideoOutcome> get outcomes => _outcomes.stream;

  VideoOutcome _decode(Map<Object?, Object?> result) => (
    id: result['id'] as String,
    location: result['location'] as String?,
    error: result['error'] as String?,
  );

  @override
  Future<void> start(String id, int width, int height, int turns) =>
      _channel.invokeMethod<void>('start', {
        'id': id,
        'width': width,
        'height': height,
        'turns': turns,
      });

  @override
  Future<bool> submit(String id, Uint8List rgba) async =>
      await _channel.invokeMethod<bool>('frame', {'id': id, 'rgba': rgba}) ??
      false;

  @override
  Future<VideoOutcome> stop(String id) async => _decode(
    (await _channel.invokeMapMethod<Object?, Object?>('stop', {'id': id}))!,
  );
}

class RecordingTimer extends StatefulWidget {
  const RecordingTimer({super.key, required this.elapsed});

  final Stopwatch elapsed;

  @override
  State<RecordingTimer> createState() => _RecordingTimerState();
}

class _RecordingTimerState extends State<RecordingTimer> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = widget.elapsed.elapsed.inSeconds;
    String digits(int n) => n.toString().padLeft(2, '0');
    return Text(
      '● REC ${digits(seconds ~/ 60)}:${digits(seconds % 60)}',
      style: const TextStyle(
        color: Color(0xffff8c8c),
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
  }
}
