import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'android_viewfinder.dart';
import 'camera_backend.dart';
import 'capture_store.dart';
import 'src/rust/api/camera.dart';
import 'thermal_canvas.dart';
import 'thermal_capture.dart';
import 'thermal_markers.dart';
import 'video_recorder.dart';
import 'viewer_geometry.dart';
import 'viewfinder_controls.dart';

String _errorMessage(Object error) => switch (error) {
  PlatformException(message: final String message) when message.isNotEmpty =>
    message,
  _ => error.toString(),
};

class ThermalViewer extends StatefulWidget {
  const ThermalViewer({
    super.key,
    required this.backend,
    this.captureStore,
    this.videoRecorder,
  });

  final CameraBackend backend;
  final CaptureStore? captureStore;
  final VideoRecorder? videoRecorder;

  @override
  State<ThermalViewer> createState() => _ThermalViewerState();
}

class _VideoRun {
  _VideoRun(this.id);

  final String id;
  final clock = Stopwatch();
  bool stopping = false;
  bool submitting = false;
  int dropped = 0;
}

class _ThermalViewerState extends State<ThermalViewer> {
  late final AppLifecycleListener _lifecycle;
  int? _session;
  Future<void>? _connecting;
  Future<void>? _disconnecting;
  Timer? _timer;
  bool _polling = false;
  final _preview = ValueNotifier<RenderedPreview?>(null);
  final _snapshots = ValueNotifier<CameraSnapshot?>(null);
  CameraSnapshot? get _snapshot => _snapshots.value;
  PreviewFrame? get _frame => _preview.value?.frame;
  String? _error;
  ({String message, String? summary})? _captureNotice;
  Timer? _captureNoticeTimer;
  bool _showLiveCaptureNotice = false;
  bool _savingPhoto = false;
  _VideoRun? _video;
  StreamSubscription<VideoOutcome>? _videoOutcomes;
  Palette _palette = Palette.inferno;
  final _luts = <Palette, List<Color>>{};
  bool _minSpan = true;
  bool _cropAuto = false;
  DisplayWindow? _locked;
  bool _releveling = false;
  PreviewOptions? _sentOptions;
  bool _sendingOptions = false;
  bool _optionsDirty = false;
  Timer? _cropTimer;
  ViewportGeometry? _geometry;
  double _zoom = 1;
  Offset _focus = sensorCenter;
  late int _mountTurns;
  int _displayTurns = 0;
  bool _followDisplay = true;
  bool _immersive = false;
  StreamSubscription<int>? _displaySubscription;
  bool _clean = false;
  ViewerTray? _tray;
  Set<ThermalMarker> _markers = {};
  final Stopwatch _previewClock = Stopwatch();
  int _previewFrames = 0;

  @override
  void initState() {
    super.initState();
    _videoOutcomes = widget.videoRecorder?.outcomes.listen(_recordingEnded);
    _mountTurns = _android ? 3 : 0;
    _lifecycle = AppLifecycleListener(
      onStateChange: (_) {
        if (_androidInBackground) _startDisconnect();
        _updateBars();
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
    if (_android) {
      _displaySubscription = androidDisplayTurns.listen(
        (turns) {
          if (!mounted || _displayTurns == turns) return;
          setState(() {
            _focus = _geometry?.focus ?? _focus;
            _displayTurns = turns;
          });
        },
        onError: (Object _) {
          // Manual rotation remains available if there is no display feed.
        },
      );
    }
    unawaited(_loadPalettes());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer?.cancel();
    _captureNoticeTimer?.cancel();
    _cancelCropUpdate();
    unawaited(_displaySubscription?.cancel());
    unawaited(_videoOutcomes?.cancel());
    final video = _video;
    if (video != null && !video.stopping) {
      unawaited(
        widget.videoRecorder!
            .stop(video.id)
            .then<void>((_) {}, onError: (Object _) {}),
      );
    }
    _updateBars(forceVisible: true);
    _preview.value?.image.dispose();
    _preview.dispose();
    _snapshots.dispose();
    final id = _session;
    if (id != null && _disconnecting == null) {
      unawaited(widget.backend.disconnect(id).catchError((Object _) {}));
    }
    super.dispose();
  }

  bool get _android => defaultTargetPlatform == TargetPlatform.android;

  void _updateBars({bool forceVisible = false}) {
    final immersive =
        _android && !forceVisible && _streaming && !_androidInBackground;
    if (immersive == _immersive) return;
    _immersive = immersive;
    unawaited(setAndroidImmersive(immersive).catchError((Object _) {}));
  }

  Future<void> _loadPalettes() async {
    try {
      final tables = await Future.wait(
        Palette.values.map((palette) async {
          final rgba = await widget.backend.paletteLut(palette);
          return [
            for (var i = 0; i + 3 < rgba.length; i += 4)
              Color.fromARGB(rgba[i + 3], rgba[i], rgba[i + 1], rgba[i + 2]),
          ];
        }),
      );
      if (mounted) {
        setState(() {
          for (var i = 0; i < tables.length; i++) {
            if (tables[i].length == 256) _luts[Palette.values[i]] = tables[i];
          }
        });
      }
    } catch (error) {
      debugPrint('Could not load palette previews: $error');
    }
  }

  void _replacePreview(RenderedPreview? next) {
    final old = _preview.value;
    _preview.value = next;
    // RawImage gives its RenderImage a cloned handle before painting.
    old?.image.dispose();
  }

  Future<void> _takePhoto() async {
    final store = widget.captureStore;
    final preview = _preview.value;
    if (!_streaming || store == null || preview == null || _savingPhoto) return;
    final image = preview.image.clone();
    final turns = _turns;
    final frame = preview.frame;
    setState(() => _savingPhoto = true);
    try {
      final png = await encodeThermalPng(image, turns);
      final raw = encodeY16Npy(frame.y16, frame.width, frame.height);
      final saved = await store.savePhoto(png, raw);
      _showCaptureNotice(
        'Saved ${saved.name} to ${saved.location}. PNG uses the displayed palette and contrast.',
        summary: 'Photo saved',
      );
    } catch (error) {
      _showCaptureNotice(
        'Photo save failed: ${_errorMessage(error)}',
        failed: true,
      );
    } finally {
      image.dispose();
      if (mounted) setState(() => _savingPhoto = false);
    }
  }

  void _showCaptureNotice(
    String message, {
    String? summary,
    bool failed = false,
  }) {
    if (!mounted) return;
    _captureNoticeTimer?.cancel();
    setState(() {
      _captureNotice = (message: message, summary: summary);
      _showLiveCaptureNotice = true;
      if (failed) {
        _clean = false;
        _tray = null;
      }
    });
    _captureNoticeTimer = Timer(const Duration(seconds: 6), () {
      setState(() {
        _showLiveCaptureNotice = false;
        // Keep results delivered during a disconnect or backgrounding until
        // the user can see them on the connection card.
        if (_streaming) _captureNotice = null;
      });
    });
  }

  Widget _captureMessage(String message) => Semantics(
    liveRegion: true,
    child: Text(message, textAlign: TextAlign.center),
  );

  Future<void> _startRecording() async {
    final frame = _frame;
    final recorder = widget.videoRecorder;
    if (recorder == null ||
        !_streaming ||
        frame == null ||
        _video != null ||
        _androidInBackground) {
      return;
    }
    final run = _VideoRun(captureStem());
    setState(() => _video = run);
    try {
      await recorder.start(run.id, frame.width, frame.height, _turns);
      if (!mounted || _video != run || run.stopping) return;
      setState(run.clock.start);
      if (_frame case final current?) _submitVideoFrame(current);
    } catch (error) {
      _recordingEnded((
        id: run.id,
        location: null,
        error: _errorMessage(error),
      ));
    }
  }

  void _submitVideoFrame(PreviewFrame frame) {
    final run = _video;
    if (run == null || !run.clock.isRunning || run.stopping) return;
    if (run.submitting) {
      run.dropped++;
      return;
    }
    run.submitting = true;
    unawaited(_submitVideo(run, frame));
  }

  Future<void> _submitVideo(_VideoRun run, PreviewFrame frame) async {
    try {
      if (!await widget.videoRecorder!.submit(run.id, frame.rgba)) {
        run.dropped++;
      }
    } catch (_) {
      // A broken frame channel cannot keep producing video. Native stop still
      // gets a chance to publish frames already accepted or return its error.
      if (mounted && _video == run) unawaited(_stopRecording());
    } finally {
      run.submitting = false;
    }
  }

  Future<void> _stopRecording() async {
    final run = _video;
    if (run == null || run.stopping) return;
    setState(() => run.stopping = true);
    try {
      _recordingEnded(await widget.videoRecorder!.stop(run.id));
    } catch (error) {
      _recordingEnded((
        id: run.id,
        location: null,
        error: _errorMessage(error),
      ));
    }
  }

  void _recordingEnded(VideoOutcome result) {
    final run = _video;
    if (!mounted || run == null || run.id != result.id) return;
    setState(() => _video = null);
    final skipped = switch (run.dropped) {
      0 => '',
      1 => ' (1 recording frame skipped)',
      final count => ' ($count recording frames skipped)',
    };
    _showCaptureNotice(
      result.error == null
          ? 'Saved ${result.id}.mp4 to ${result.location}$skipped'
          : 'Video save failed: ${result.error}',
      summary: 'Video saved',
      failed: result.error != null,
    );
  }

  void _startConnect() {
    if (_connecting != null || _disconnecting != null || _session != null) {
      return;
    }
    final connecting = _connect();
    setState(() {
      _connecting = connecting;
      _captureNoticeTimer?.cancel();
      _captureNotice = null;
      _showLiveCaptureNotice = false;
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
      _snapshots.value = null;
      _replacePreview(null);
      _cancelCropUpdate();
      _sentOptions = PreviewOptions(palette: _palette, minSpan: _minSpan);
      _locked = null;
      _releveling = false;
      _zoom = 1;
      _focus = sensorCenter;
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
      _android &&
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
      _clean = false;
      _tray = null;
    });
    _updateBars();
  }

  Future<void> _disconnect() async {
    unawaited(_stopRecording());
    final id = _session;
    if (id == null) return;
    _timer?.cancel();
    _cancelCropUpdate();
    var stopped = false;
    try {
      await widget.backend.disconnect(id);
      stopped = true;
      final snapshot = await widget.backend.poll(id);
      if (!mounted) return;
      _snapshots.value = snapshot;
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
            _replacePreview(null);
          } else {
            // A timed-out stop request can still finish on the worker.
            _startPolling();
          }
        });
        if (!stopped) _requestOptions();
        _updateBars();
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
      final lastSnapshot = _snapshot;
      final previous = _frame;
      final stateChanged =
          snapshot.phase != lastSnapshot?.phase ||
          snapshot.model != lastSnapshot?.model;
      if (frame == null &&
          !stateChanged &&
          snapshot.error == lastSnapshot?.error &&
          snapshot.stats == lastSnapshot?.stats) {
        return;
      }
      var chromeChanged = stateChanged;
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
        _previewClock.start();
        _previewFrames++;
        chromeChanged |=
            previous == null ||
            previous.reportedRange != frame.reportedRange ||
            previous.shutterFlags != frame.shutterFlags ||
            previous.stuck != frame.stuck ||
            previous.contrastLocked != frame.contrastLocked ||
            previous.telemetryAvailable != frame.telemetryAvailable ||
            previous.width != frame.width ||
            previous.height != frame.height;
        if (frame.stuck) _clean = false;
        final rangeChanged =
            previous?.reportedRange != null &&
            frame.reportedRange != null &&
            previous!.reportedRange != frame.reportedRange;
        if ((frame.shutterFlags ?? 0) != 0 || rangeChanged) {
          if (_locked != null || _releveling) {
            _locked = null;
            _releveling = false;
            chromeChanged = true;
          }
        } else if (_releveling && !frame.contrastLocked) {
          _locked = frame.displayWindow;
          _releveling = false;
          chromeChanged = true;
        }
        _replacePreview((image: image, frame: frame));
        _submitVideoFrame(frame);
      }
      _snapshots.value = snapshot;
      if (snapshot.phase == CameraPhase.disconnected) {
        unawaited(_stopRecording());
        setState(() {
          _session = null;
          _error = snapshot.error;
          _timer?.cancel();
          _cancelCropUpdate();
          _previewClock.stop();
          _clean = false;
          _tray = null;
          _replacePreview(null);
        });
      } else if (chromeChanged) {
        setState(() {});
        _requestOptions();
      }
      if (stateChanged) _updateBars();
    } catch (error) {
      if (mounted && _session == id && _disconnecting == null) {
        unawaited(_stopRecording());
        _timer?.cancel();
        _cancelCropUpdate();
        _previewClock.stop();
        setState(() {
          _session = null;
          _error = _errorMessage(error);
          _clean = false;
          _tray = null;
          _replacePreview(null);
        });
        _updateBars();
        await widget.backend.disconnect(id).catchError((Object _) {});
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _send(CameraCommand command) async {
    final id = _session;
    if (!_streaming || id == null) return;
    if (_locked != null || _releveling) {
      _changeContrast(() {
        _locked = null;
        _releveling = false;
      });
    }
    await _runControl(id, () => widget.backend.command(id, command));
  }

  void _changeContrast(VoidCallback change) {
    if (!_streaming) return;
    setState(change);
    _requestOptions();
  }

  void _cancelCropUpdate() {
    _cropTimer?.cancel();
    _cropTimer = null;
  }

  void _requestOptions() {
    _cancelCropUpdate();
    _optionsDirty = true;
    if (!_sendingOptions) unawaited(_flushOptions());
  }

  Future<void> _flushOptions() async {
    _sendingOptions = true;
    try {
      while (mounted && _optionsDirty && _streaming) {
        _optionsDirty = false;
        final id = _session!;
        final options = PreviewOptions(
          palette: _palette,
          minSpan: _minSpan,
          crop: _cropAuto && _locked == null ? _geometry?.crop : null,
          locked: _locked,
        );
        if (_sentOptions == options) continue;
        try {
          await widget.backend.setDisplayOptions(id, options);
          if (mounted && _session == id) _sentOptions = options;
        } catch (error) {
          if (mounted && _session == id && _streaming) _showControlError(error);
        }
      }
    } finally {
      _sendingOptions = false;
    }
  }

  void _showControlError(Object error) {
    setState(() {
      _error = _errorMessage(error);
      _clean = false;
    });
  }

  Future<void> _runControl(int id, Future<void> Function() control) async {
    try {
      await control();
      if (mounted && _session == id && _streaming && _error != null) {
        setState(() => _error = null);
      }
    } catch (error) {
      if (mounted && _session == id && _streaming) {
        _showControlError(error);
      }
    }
  }

  bool get _streaming =>
      _session != null &&
      _disconnecting == null &&
      _snapshot?.phase == CameraPhase.streaming;

  void _cyclePalette() {
    final next = Palette.values[(_palette.index + 1) % Palette.values.length];
    _changeContrast(() => _palette = next);
  }

  int get _turns =>
      (_mountTurns - (_android && _followDisplay ? _displayTurns : 0)) % 4;

  void _rotate() => setState(() {
    _focus = _geometry?.focus ?? _focus;
    _mountTurns = (_mountTurns + 1) % 4;
  });

  void _changeView(double zoom, Offset focus) => setState(() {
    _zoom = zoom.clamp(1.0, thermalZoomMax);
    final geometry = _geometry;
    _focus = geometry == null
        ? sensorCenter
        : ViewportGeometry(
            geometry.viewport,
            geometry.sensor,
            _turns,
            _zoom,
            focus,
          ).focus;
  });

  void _layoutPreview(Size size) {
    final frame = _frame;
    final before = _geometry;
    _geometry = frame == null || size.isEmpty
        ? null
        : ViewportGeometry(
            size,
            Size(frame.width.toDouble(), frame.height.toDouble()),
            _turns,
            _zoom,
            _focus,
          );
    if (!_streaming ||
        !_cropAuto ||
        _locked != null ||
        _geometry?.crop == before?.crop) {
      return;
    }
    _cropTimer ??= Timer(const Duration(milliseconds: 50), () {
      _cropTimer = null;
      if (mounted) _requestOptions();
    });
  }

  void _toggleClean() => setState(() {
    if (_tray != null) {
      _tray = null;
    } else if (_error == null && _frame?.stuck != true) {
      _clean = !_clean;
    }
  });

  void _openTray(ViewerTray tray) => setState(() {
    _clean = false;
    _tray = _tray == tray ? null : tray;
  });

  bool get _canLock => _frame != null && (_frame!.shutterFlags ?? 0) == 0;

  void _toggleLock() => _changeContrast(() {
    if (_locked != null || _releveling) {
      _locked = null;
      _releveling = false;
    } else if (_canLock && !_frame!.contrastLocked) {
      _locked = _frame!.displayWindow;
    }
  });

  @override
  Widget build(BuildContext context) {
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
    return CallbackShortcuts(
      bindings: {
        if (widget.captureStore != null)
          const SingleActivator(
            LogicalKeyboardKey.keyP,
            includeRepeats: false,
          ): () =>
              unawaited(_takePhoto()),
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
        const SingleActivator(LogicalKeyboardKey.keyC, includeRepeats: false):
            _cyclePalette,
        const SingleActivator(
          LogicalKeyboardKey.keyM,
          includeRepeats: false,
        ): () => _changeContrast(() {
          if (_locked == null) _minSpan = !_minSpan;
        }),
        const SingleActivator(
          LogicalKeyboardKey.keyR,
          includeRepeats: false,
        ): () {
          if (_streaming) _rotate();
        },
        const SingleActivator(LogicalKeyboardKey.keyK, includeRepeats: false):
            _toggleLock,
        const SingleActivator(
          LogicalKeyboardKey.keyG,
          includeRepeats: false,
        ): () {
          if (_locked == null) _changeContrast(() => _cropAuto = !_cropAuto);
        },
        const SingleActivator(
          LogicalKeyboardKey.keyX,
          includeRepeats: false,
        ): () {
          if (_streaming) {
            setState(
              () => _markers = _markers.isEmpty
                  ? {ThermalMarker.center}
                  : _markers.length == 1
                  ? ThermalMarker.values.toSet()
                  : {},
            );
          }
        },
        const SingleActivator(
          LogicalKeyboardKey.keyI,
          includeRepeats: false,
        ): () =>
            _openTray(ViewerTray.diagnostics),
        const SingleActivator(
          LogicalKeyboardKey.keyV,
          includeRepeats: false,
        ): () {
          if (_streaming) _toggleClean();
        },
        for (final key in [
          LogicalKeyboardKey.equal,
          LogicalKeyboardKey.add,
          LogicalKeyboardKey.numpadAdd,
        ])
          SingleActivator(key): () {
            if (_streaming) {
              _changeView(_zoom * 1.5, _geometry?.focus ?? _focus);
            }
          },
        for (final key in [
          LogicalKeyboardKey.minus,
          LogicalKeyboardKey.numpadSubtract,
        ])
          SingleActivator(key): () {
            if (_streaming) {
              _changeView(_zoom / 1.5, _geometry?.focus ?? _focus);
            }
          },
        const SingleActivator(
          LogicalKeyboardKey.digit0,
          includeRepeats: false,
        ): () {
          if (_streaming) _changeView(1, sensorCenter);
        },
      },
      child: Focus(
        autofocus: true,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: LayoutBuilder(
              builder: (context, constraints) {
                _layoutPreview(constraints.biggest);
                if (!_streaming) {
                  return _connectionCard(status, connecting || disconnecting);
                }
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_geometry case final geometry?)
                      ThermalCanvas(
                        geometry: geometry,
                        preview: _preview,
                        markers: _markers,
                        onViewChanged: _changeView,
                        onTap: _toggleClean,
                      )
                    else
                      const Center(child: Text('Waiting for first frame…')),
                    SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: LayoutBuilder(
                          builder: (context, available) =>
                              _liveHud(available.biggest),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _connectionCard(String status, bool busy) => SafeArea(
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: ViewfinderPanel(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.sensors,
                  size: 36,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 10),
                Text(
                  'CalorIR',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                Text(busy ? status : 'Thermal viewer'),
                const SizedBox(height: 12),
                Text(
                  _error ??
                      (busy
                          ? 'This may take a moment.'
                          : 'Attach your MobIR camera over USB to start a live view.'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _error == null
                        ? null
                        : Theme.of(context).colorScheme.error,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: busy ? null : _startConnect,
                  icon: const Icon(Icons.usb),
                  label: Text(_error == null ? 'Connect' : 'Reconnect'),
                ),
                if (busy && _session != null && _disconnecting == null)
                  TextButton(
                    onPressed: _startDisconnect,
                    child: const Text('Cancel connection'),
                  ),
                if (_snapshot?.stats case final stats? when !busy) ...[
                  const SizedBox(height: 8),
                  Text(
                    '${stats.frames} frames · ${stats.cameraFps.toStringAsFixed(1)} camera FPS',
                  ),
                  TextButton(
                    onPressed: () => _openTray(ViewerTray.diagnostics),
                    child: const Text('Diagnostics'),
                  ),
                  if (_tray == ViewerTray.diagnostics) _diagnostics(),
                ],
                if (_captureNotice case final notice?) ...[
                  const SizedBox(height: 8),
                  _captureMessage(notice.message),
                ],
                if (!busy)
                  TextButton(
                    onPressed: () => showLicensePage(
                      context: context,
                      applicationName: 'CalorIR',
                      applicationLegalese: 'MPL-2.0 source: https://github.com/GeGerardo/calorir',
                    ),
                    child: const Text('Licenses'),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _liveHud(Size size) {
    final wide = size.width > size.height && size.width >= 440;
    final frame = _frame;
    final alert = switch (frame) {
      PreviewFrame(stuck: true, :final shutterFlags) =>
        '[STUCK 0x${(shutterFlags ?? 0).toRadixString(16).padLeft(4, '0')}]',
      PreviewFrame(:final shutterFlags) when (shutterFlags ?? 0) != 0 =>
        '[SHUTTER]',
      PreviewFrame(telemetryAvailable: false) => 'Shutter status unavailable',
      _ => null,
    };
    final primary = Theme.of(context).colorScheme.primary;
    final compact = size.height < 330;
    final labeledDock = !wide && size.width >= 312;
    String? caption(String text) => labeledDock ? text : null;
    final dockOffset = labeledDock ? 62.0 : 54.0;
    final notice = _showLiveCaptureNotice ? _captureNotice : null;
    final trayNotice = _tray == null ? null : notice?.summary;
    final tools = [
      _trayAction(
        ViewerTray.palette,
        Icons.palette_outlined,
        'Palette',
        caption: caption('Palette'),
      ),
      _trayAction(
        ViewerTray.contrast,
        Icons.contrast,
        'Contrast',
        caption: caption('Contrast'),
      ),
      ViewfinderAction(
        icon: Icons.camera,
        label: 'Shutter',
        caption: caption('Shutter'),
        selected: true,
        onPressed: () => unawaited(_send(CameraCommand.shutter)),
      ),
      _trayAction(
        ViewerTray.markers,
        Icons.gps_fixed,
        'Markers',
        caption: caption('Markers'),
      ),
      _trayAction(
        ViewerTray.camera,
        Icons.tune,
        'Camera controls',
        caption: caption('Camera'),
      ),
    ];
    return Stack(
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!_clean)
                  ViewfinderPanel(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.circle, size: 8, color: primary),
                        const SizedBox(width: 8),
                        Flexible(
                          child: trayNotice != null
                              ? _captureMessage(trayNotice)
                              : Text(
                                  frame == null
                                      ? [
                                          'Streaming',
                                          ?_snapshot?.model,
                                        ].join(' | ')
                                      : [
                                          'Live',
                                          ?frame.reportedRange,
                                          ?_snapshot?.model,
                                        ].join(' · '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                        ),
                        if (_locked != null && _frame?.contrastLocked == true)
                          ViewfinderAction(
                            icon: Icons.lock,
                            label: 'Unlock contrast',
                            onPressed: _toggleLock,
                          ),
                        ViewfinderAction(
                          icon: Icons.rotate_right,
                          label: 'Rotate 90°',
                          onPressed: _rotate,
                        ),
                        if (size.width >= 390)
                          _trayAction(
                            ViewerTray.diagnostics,
                            Icons.monitor_heart_outlined,
                            'Diagnostics',
                          ),
                        ViewfinderAction(
                          icon: Icons.power_settings_new,
                          label: 'Disconnect',
                          onPressed: _startDisconnect,
                        ),
                      ],
                    ),
                  ),
                if (alert != null || _error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: ViewfinderPanel(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          [?alert, ?_error].join(' · '),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: _error != null || frame?.stuck == true
                                ? Theme.of(context).colorScheme.error
                                : primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (notice != null && _tray == null)
                  ViewfinderPanel(
                    child: _captureMessage(
                      _clean
                          ? notice.summary ?? notice.message
                          : notice.message,
                    ),
                  ),
                if (_video case final run?
                    when run.clock.isRunning && !run.stopping)
                  ViewfinderPanel(child: RecordingTimer(elapsed: run.clock)),
              ],
            ),
          ),
        ),
        if (_clean)
          Align(
            alignment: Alignment.bottomRight,
            child: ViewfinderPanel(
              padding: EdgeInsets.zero,
              child: ViewfinderAction(
                icon: Icons.visibility,
                label: 'Show controls',
                onPressed: _toggleClean,
              ),
            ),
          )
        else ...[
          if (wide)
            Positioned(
              top: 58,
              bottom: 8,
              right: _android ? 8 : 0,
              child: Center(
                child: ViewfinderPanel(
                  padding: EdgeInsets.zero,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: tools,
                    ),
                  ),
                ),
              ),
            )
          else
            Align(
              alignment: Alignment.bottomCenter,
              child: ViewfinderPanel(
                padding: EdgeInsets.zero,
                child: Wrap(alignment: WrapAlignment.center, children: tools),
              ),
            ),
          if (frame != null) ...[
            if (wide && size.height >= 250)
              Align(
                alignment: Alignment.centerLeft,
                child: _displayScale(vertical: true),
              )
            else if (!wide && size.height >= 400 && _tray == null)
              Positioned(
                bottom: dockOffset + 56,
                left: 0,
                right: 0,
                child: Center(child: _displayScale(vertical: false)),
              ),
            Positioned(
              bottom: wide ? 0 : dockOffset,
              left: wide ? 60 : 0,
              right: wide ? 60 : 0,
              child: Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  children: [
                    _zoomControls(),
                    if (widget.captureStore != null ||
                        widget.videoRecorder != null)
                      ViewfinderPanel(
                        padding: EdgeInsets.zero,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.captureStore != null)
                              ViewfinderAction(
                                icon: Icons.photo_camera_outlined,
                                label: _savingPhoto
                                    ? 'Saving photo'
                                    : 'Save photo',
                                onPressed: _savingPhoto
                                    ? null
                                    : () => unawaited(_takePhoto()),
                              ),
                            if (widget.videoRecorder != null) _recordAction(),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (_tray != null)
            Positioned(
              top: alert != null || _error != null ? 104 : (compact ? 54 : 62),
              bottom: wide ? 56 : dockOffset + 54,
              left: wide ? 53 : 0,
              right: wide ? (_android ? 62 : 54) : 0,
              child: Align(
                alignment: wide
                    ? Alignment.centerRight
                    : Alignment.bottomCenter,
                child: _toolTray(_tray!),
              ),
            ),
        ],
      ],
    );
  }

  Widget _recordAction() {
    final run = _video;
    final active = run?.clock.isRunning == true && run?.stopping == false;
    return ViewfinderAction(
      icon: active ? Icons.stop_circle_outlined : Icons.fiber_manual_record,
      label: switch (run) {
        null => 'Record video',
        _VideoRun(stopping: true) => 'Saving video',
        _ when active => 'Stop recording',
        _ => 'Starting recording',
      },
      selected: active,
      onPressed: run == null
          ? () => unawaited(_startRecording())
          : active
          ? () => unawaited(_stopRecording())
          : null,
    );
  }

  Widget _zoomControls() => ViewfinderPanel(
    padding: EdgeInsets.zero,
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.center,
      children: [
        ViewfinderAction(
          icon: Icons.remove,
          label: 'Zoom out',
          onPressed: _zoom > 1
              ? () => _changeView(_zoom / 1.5, _geometry!.focus)
              : null,
        ),
        Text(
          '${_zoom.toStringAsFixed(1)}×',
          style: const TextStyle(
            fontSize: 12,
            fontFeatures: [ui.FontFeature.tabularFigures()],
          ),
        ),
        ViewfinderAction(
          icon: Icons.add,
          label: 'Zoom in',
          onPressed: _zoom < thermalZoomMax
              ? () => _changeView(_zoom * 1.5, _geometry!.focus)
              : null,
        ),
        if (_zoom > 1)
          TextButton(
            onPressed: () => _changeView(1, sensorCenter),
            child: const Text('Reset 1×'),
          ),
      ],
    ),
  );

  Widget _displayScale({
    required bool vertical,
  }) => ValueListenableBuilder<RenderedPreview?>(
    valueListenable: _preview,
    builder: (context, preview, _) {
      if (preview == null) return const SizedBox.shrink();
      final frame = preview.frame;
      final window = frame.displayWindow;
      final low = window.low.toStringAsFixed(0);
      final high = window.high.toStringAsFixed(0);
      final ramp = PaletteRamp(lut: _luts[frame.palette], vertical: vertical);
      return Semantics(
        label: 'Display Y16: $low to $high',
        child: ViewfinderPanel(
          child: DefaultTextStyle.merge(
            style: const TextStyle(fontSize: 11),
            child: vertical
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [Text(high), ramp, Text(low), const Text('Y16')],
                  )
                : SizedBox(
                    width: 152,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(low),
                              ),
                            ),
                            const Text('Y16'),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(high),
                              ),
                            ),
                          ],
                        ),
                        ramp,
                      ],
                    ),
                  ),
          ),
        ),
      );
    },
  );

  Widget _trayAction(
    ViewerTray tray,
    IconData icon,
    String label, {
    String? caption,
  }) => ViewfinderAction(
    icon: icon,
    label: label,
    caption: caption,
    selected: _tray == tray,
    onPressed: () => _openTray(tray),
  );

  Widget _toolTray(ViewerTray tray) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 360),
    child: ViewfinderPanel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(switch (tray) {
                  ViewerTray.palette => 'Palette',
                  ViewerTray.contrast => 'Contrast',
                  ViewerTray.markers => 'Relative Y16 markers',
                  ViewerTray.camera => 'Camera controls',
                  ViewerTray.diagnostics => 'Diagnostics',
                }, style: Theme.of(context).textTheme.titleMedium),
              ),
              ViewfinderAction(
                icon: Icons.close,
                label: 'Close panel',
                onPressed: () => _openTray(tray),
              ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 8),
              child: switch (tray) {
                ViewerTray.palette => _paletteTray(),
                ViewerTray.contrast => _contrastTray(),
                ViewerTray.markers => _markerTray(),
                ViewerTray.camera => _cameraTray(),
                ViewerTray.diagnostics => _diagnostics(),
              },
            ),
          ),
        ],
      ),
    ),
  );

  Widget _paletteTray() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text('Lower Y16', style: TextStyle(fontSize: 11))),
          Flexible(
            child: Text(
              'Higher Y16',
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 11),
            ),
          ),
        ],
      ),
      for (final palette in [
        Palette.inferno,
        Palette.gray,
        Palette.blackHot,
        Palette.hot,
        Palette.turbo,
        Palette.jet,
      ])
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text(palette.label),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(palette.description),
              const SizedBox(height: 4),
              PaletteRamp(lut: _luts[palette]),
            ],
          ),
          trailing: palette == _palette ? const Icon(Icons.check) : null,
          selected: palette == _palette,
          onTap: () => _changeContrast(() => _palette = palette),
        ),
    ],
  );

  Widget _contrastTray() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text(
        'Auto contrast uses either the whole image or just the area in view.',
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        children: [
          ChoiceChip(
            label: const Text('Full frame'),
            selected: !_cropAuto,
            onSelected: _locked != null
                ? null
                : (_) => _changeContrast(() => _cropAuto = false),
          ),
          ChoiceChip(
            label: const Text('Visible crop'),
            selected: _cropAuto,
            onSelected: _locked != null
                ? null
                : (_) => _changeContrast(() => _cropAuto = true),
          ),
          FilterChip(
            label: const Text('Minimum contrast span'),
            selected: _minSpan,
            onSelected: _locked != null
                ? null
                : (value) => _changeContrast(() => _minSpan = value),
          ),
        ],
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton.icon(
            icon: Icon(_locked == null ? Icons.lock_outline : Icons.lock_open),
            onPressed: _canLock || _locked != null || _releveling
                ? _toggleLock
                : null,
            label: Text(
              _locked != null
                  ? 'Unlock contrast'
                  : _releveling
                  ? 'Cancel re-level'
                  : 'Lock contrast',
            ),
          ),
          if (_locked != null)
            TextButton(
              onPressed: () => _changeContrast(() {
                _locked = null;
                _releveling = true;
              }),
              child: const Text('Re-level'),
            ),
        ],
      ),
    ],
  );

  Widget _markerTray() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text('Signed thermal counts from the visible crop.'),
      Wrap(
        spacing: 8,
        children: [
          for (final marker in ThermalMarker.values)
            FilterChip(
              label: Text(switch (marker) {
                ThermalMarker.center => 'Center',
                ThermalMarker.high => 'Highest',
                ThermalMarker.low => 'Lowest',
              }),
              selected: _markers.contains(marker),
              onSelected: (enabled) => setState(
                () => _markers = {
                  for (final previous in _markers)
                    if (previous != marker) previous,
                  if (enabled) marker,
                },
              ),
            ),
        ],
      ),
    ],
  );

  Widget _cameraTray() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          _control('Shutter', CameraCommand.shutter),
          _control('NUC', CameraCommand.nuc),
          _control('Low', CameraCommand.low),
          _control('High', CameraCommand.high),
        ],
      ),
      const SizedBox(height: 4),
      if (_android)
        FilterChip(
          label: const Text('Follow phone rotation'),
          selected: _followDisplay,
          onSelected: (follow) => setState(() {
            final turns = _turns;
            _followDisplay = follow;
            _mountTurns = (turns + (follow ? _displayTurns : 0)) % 4;
          }),
        ),
      if (_turns != 0) Text('Image rotation: ${_turns * 90}°'),
      Wrap(
        spacing: 8,
        children: [
          TextButton(
            onPressed: () => _openTray(ViewerTray.diagnostics),
            child: const Text('Diagnostics'),
          ),
          TextButton(
            onPressed: _error == null && _frame?.stuck != true
                ? () => setState(() {
                    _tray = null;
                    _clean = true;
                  })
                : null,
            child: const Text('Clean view'),
          ),
        ],
      ),
    ],
  );

  Widget _diagnostics() => ValueListenableBuilder<CameraSnapshot?>(
    valueListenable: _snapshots,
    builder: (context, snapshot, _) {
      final stats = snapshot?.stats;
      if (stats == null) return const Text('No stream diagnostics yet.');
      final frame = _frame;
      final fps = _previewFrames < 2 || _previewClock.elapsedMicroseconds == 0
          ? 0.0
          : (_previewFrames - 1) * 1000000 / _previewClock.elapsedMicroseconds;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${stats.frames} frames in ${stats.seconds.toStringAsFixed(2)} s',
          ),
          Text(
            'Camera ${stats.cameraFps.toStringAsFixed(1)} FPS · Preview ${fps.toStringAsFixed(1)} FPS',
          ),
          Text(
            'Longest gap ${stats.maxGap.toStringAsFixed(3)} s · Preview skips ${stats.uiDroppedFrames}',
          ),
          Text(
            'Parser drops ${stats.streamDroppedBytes} (initial ${stats.initialDroppedBytes})',
          ),
          Text(
            'Bad end markers ${stats.streamBadEndMarkers} (initial ${stats.initialBadEndMarkers})',
          ),
          if (stats.sinceLastFrame case final gap?)
            Text('Since last frame ${gap.toStringAsFixed(3)} s'),
          if (frame != null) ...[
            Text('Frame Y16: ${frame.minY16} to ${frame.maxY16}'),
            Text(
              'Display Y16: ${frame.displayWindow.low.toStringAsFixed(1)} to ${frame.displayWindow.high.toStringAsFixed(1)}',
            ),
            Text('Reported range: ${frame.reportedRange ?? 'Unavailable'}'),
          ],
        ],
      );
    },
  );

  Widget _control(String label, CameraCommand command) => OutlinedButton(
    onPressed: _streaming ? () => unawaited(_send(command)) : null,
    child: Text(label),
  );
}
