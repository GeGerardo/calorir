import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'camera_backend.dart';
import 'src/rust/api/camera.dart';

String _errorMessage(Object error) => switch (error) {
  PlatformException(message: final String message) when message.isNotEmpty =>
    message,
  _ => error.toString(),
};

class ThermalViewer extends StatefulWidget {
  const ThermalViewer({super.key, required this.backend});

  final CameraBackend backend;

  @override
  State<ThermalViewer> createState() => _ThermalViewerState();
}

class _ThermalViewerState extends State<ThermalViewer> {
  late final AppLifecycleListener _lifecycle;
  int? _session;
  Future<void>? _connecting;
  Future<void>? _disconnecting;
  Timer? _timer;
  bool _polling = false;
  CameraSnapshot? _snapshot;
  PreviewFrame? _frame;
  ui.Image? _image;
  String? _error;
  Palette _palette = Palette.inferno;
  bool _minSpan = true;
  final Stopwatch _previewClock = Stopwatch();
  int _previewFrames = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (_) {
        if (_androidInBackground) _startDisconnect();
      },
      onExitRequested: () async {
        try {
          await (_connecting ?? Future<void>.value()).timeout(
            const Duration(seconds: 6),
          );
          await (_disconnecting ?? _disconnect()).timeout(
            const Duration(seconds: 6),
          );
        } on TimeoutException {
          // The native worker bounds USB transfers and also expires abandoned sessions.
        }
        return ui.AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    _image?.dispose();
    final id = _session;
    if (id != null && _disconnecting == null) {
      unawaited(widget.backend.disconnect(id).catchError((Object _) {}));
    }
    super.dispose();
  }

  void _startConnect() {
    if (_connecting != null || _disconnecting != null || _session != null) {
      return;
    }
    final connecting = _connect();
    setState(() {
      _connecting = connecting;
    });
  }

  Future<void> _connect() async {
    _error = null;
    final backend = widget.backend;
    try {
      final id = await backend.connect(_palette, _minSpan);
      if (!mounted) {
        await backend.disconnect(id);
        return;
      }
      _snapshot = null;
      _image?.dispose();
      _image = null;
      _frame = null;
      _previewClock
        ..reset()
        ..stop();
      _previewFrames = 0;
      _session = id;
      if (_androidInBackground) {
        _startDisconnect();
      } else {
        _startPolling();
      }
    } catch (error) {
      _error = _errorMessage(error);
    } finally {
      if (mounted) setState(() => _connecting = null);
    }
  }

  bool get _androidInBackground =>
      defaultTargetPlatform == TargetPlatform.android &&
      switch (WidgetsBinding.instance.lifecycleState) {
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached => true,
        _ => false,
      };

  void _startPolling() {
    _timer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => unawaited(_poll()),
    );
  }

  void _startDisconnect() {
    if (_disconnecting != null || _session == null) return;
    final disconnecting = _disconnect();
    setState(() {
      _disconnecting = disconnecting;
    });
  }

  Future<void> _disconnect() async {
    final id = _session;
    if (id == null) return;
    _timer?.cancel();
    var stopped = false;
    try {
      await widget.backend.disconnect(id);
      stopped = true;
      final snapshot = await widget.backend.poll(id);
      if (!mounted) return;
      _snapshot = snapshot;
      _error = snapshot.error;
    } catch (error) {
      _error = _errorMessage(error);
    } finally {
      if (mounted) {
        setState(() {
          _disconnecting = null;
          if (stopped) {
            _session = null;
            _previewClock.stop();
          } else {
            // A timed-out stop request can still finish on the worker.
            _startPolling();
          }
        });
      }
    }
  }

  Future<void> _poll() async {
    final id = _session;
    if (_polling || id == null || _disconnecting != null) return;
    _polling = true;
    try {
      final snapshot = await widget.backend.poll(id);
      if (!mounted || _session != id || _disconnecting != null) return;
      final frame = snapshot.preview;
      if (frame == null && snapshot.phase == _snapshot?.phase) return;
      if (frame != null) {
        final ready = Completer<ui.Image>();
        ui.decodeImageFromPixels(
          frame.rgba,
          frame.width,
          frame.height,
          ui.PixelFormat.rgba8888,
          ready.complete,
        );
        final image = await ready.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {
            unawaited(ready.future.then((lateImage) => lateImage.dispose()));
            throw TimeoutException('Thermal preview did not decode');
          },
        );
        if (!mounted || _session != id || _disconnecting != null) {
          image.dispose();
          return;
        }
        _image?.dispose();
        _image = image;
        _frame = frame;
        _previewClock.start();
        _previewFrames++;
      }
      setState(() {
        _snapshot = snapshot;
        if (snapshot.phase == CameraPhase.disconnected) {
          _session = null;
          _error = snapshot.error;
          _timer?.cancel();
          _previewClock.stop();
        }
      });
    } catch (error) {
      if (mounted && _session == id && _disconnecting == null) {
        _timer?.cancel();
        _previewClock.stop();
        setState(() {
          _session = null;
          _error = _errorMessage(error);
        });
        await widget.backend.disconnect(id).catchError((Object _) {});
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _send(CameraCommand command) async {
    final id = _session;
    if (!_streaming || id == null) return;
    await _runControl(id, () => widget.backend.command(id, command));
  }

  Future<void> _setOptions(Palette palette, bool minSpan) async {
    final id = _session;
    if (!_streaming || id == null) return;
    setState(() {
      _palette = palette;
      _minSpan = minSpan;
    });
    await _runControl(
      id,
      () => widget.backend.setDisplayOptions(
        id,
        PreviewOptions(palette: palette, minSpan: minSpan),
      ),
    );
  }

  Future<void> _runControl(int id, Future<void> Function() control) async {
    try {
      await control();
      if (mounted && _session == id && _streaming && _error != null) {
        setState(() => _error = null);
      }
    } catch (error) {
      if (mounted && _session == id && _streaming) {
        setState(() => _error = _errorMessage(error));
      }
    }
  }

  bool get _streaming =>
      _session != null &&
      _disconnecting == null &&
      _snapshot?.phase == CameraPhase.streaming;

  void _cyclePalette() {
    final next = Palette.values[(_palette.index + 1) % Palette.values.length];
    unawaited(_setOptions(next, _minSpan));
  }

  String _paletteName(Palette palette) => switch (palette) {
    Palette.inferno => 'Inferno',
    Palette.hot => 'Hot',
    Palette.jet => 'Jet',
    Palette.turbo => 'Turbo',
    Palette.gray => 'White-Hot',
    Palette.blackHot => 'Black-Hot',
  };

  @override
  Widget build(BuildContext context) {
    final stats = _snapshot?.stats;
    final frame = _frame;
    final connecting =
        _connecting != null ||
        (_session != null && _snapshot == null) ||
        (_session != null && _snapshot?.phase == CameraPhase.connecting);
    final disconnecting = _disconnecting != null;
    final status = switch ((disconnecting, connecting, _streaming)) {
      (true, _, _) => 'Disconnecting…',
      (_, true, _) => 'Connecting…',
      (_, _, true) => 'Streaming',
      _ => 'Disconnected',
    };
    final fps = _previewClock.elapsedMicroseconds == 0
        ? 0.0
        : (_previewFrames - 1) * 1000000 / _previewClock.elapsedMicroseconds;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(
          LogicalKeyboardKey.keyS,
          includeRepeats: false,
        ): () =>
            unawaited(_send(CameraCommand.shutter)),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          includeRepeats: false,
        ): () =>
            unawaited(_send(CameraCommand.nuc)),
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          includeRepeats: false,
        ): () =>
            unawaited(_send(CameraCommand.low)),
        const SingleActivator(
          LogicalKeyboardKey.keyH,
          includeRepeats: false,
        ): () =>
            unawaited(_send(CameraCommand.high)),
        const SingleActivator(LogicalKeyboardKey.keyC): _cyclePalette,
        const SingleActivator(LogicalKeyboardKey.keyM): () =>
            unawaited(_setOptions(_palette, !_minSpan)),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(title: const Text('MobIR 3.0 Thermal Viewer')),
          body: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) => Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton(
                          onPressed: disconnecting || _connecting != null
                              ? null
                              : _session != null
                              ? _startDisconnect
                              : _startConnect,
                          child: Text(
                            _session != null
                                ? 'Disconnect'
                                : _error != null
                                ? 'Reconnect'
                                : 'Connect',
                          ),
                        ),
                        _control('Shutter', CameraCommand.shutter),
                        _control('NUC', CameraCommand.nuc),
                        _control('Low', CameraCommand.low),
                        _control('High', CameraCommand.high),
                        OutlinedButton(
                          onPressed: _streaming ? _cyclePalette : null,
                          child: Text(_paletteName(_palette)),
                        ),
                        FilterChip(
                          label: const Text('Minimum contrast span'),
                          selected: _minSpan,
                          onSelected: _streaming
                              ? (enabled) =>
                                    unawaited(_setOptions(_palette, enabled))
                              : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: ColoredBox(
                        color: Colors.black,
                        child: Center(
                          child: _image == null || !_streaming
                              ? Text(
                                  status,
                                  style: const TextStyle(color: Colors.white),
                                )
                              : SizedBox.expand(
                                  child: RawImage(
                                    image: _image,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight / 3,
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              [
                                status,
                                ?_snapshot?.model,
                                if (frame != null && _streaming) ...[
                                  ?frame.reportedRange,
                                  if (!frame.telemetryAvailable)
                                    'Shutter telemetry unavailable',
                                  if (frame.stuck)
                                    '[STUCK 0x${frame.shutterFlags!.toRadixString(16).padLeft(4, '0')}]'
                                  else if ((frame.shutterFlags ?? 0) != 0)
                                    '[SHUTTER]',
                                  'Y16 [${frame.minY16}..${frame.maxY16}]',
                                  _minSpan ? 'Span ≥ 64' : 'Span auto',
                                ],
                              ].join(' | '),
                            ),
                            if (_error case final error?)
                              Text(
                                error,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            if (stats != null)
                              Text(
                                '${stats.frames} frames in ${stats.seconds.toStringAsFixed(2)} s | '
                                'Camera ${stats.cameraFps.toStringAsFixed(1)} FPS | '
                                'Preview ${fps.toStringAsFixed(1)} FPS | '
                                'Max gap ${stats.maxGap.toStringAsFixed(3)} s | '
                                'Preview skips ${stats.uiDroppedFrames}\n'
                                'Parser drops ${stats.streamDroppedBytes} (initial ${stats.initialDroppedBytes}) | '
                                'Bad end markers ${stats.streamBadEndMarkers} (initial ${stats.initialBadEndMarkers})'
                                '${stats.sinceLastFrame == null ? '' : ' | Since last frame ${stats.sinceLastFrame!.toStringAsFixed(3)} s'}',
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _control(String label, CameraCommand command) => OutlinedButton(
    onPressed: _streaming ? () => unawaited(_send(command)) : null,
    child: Text(label),
  );
}
