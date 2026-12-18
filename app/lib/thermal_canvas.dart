import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'src/rust/api/camera.dart';
import 'thermal_markers.dart';
import 'viewer_geometry.dart';

typedef RenderedPreview = ({ui.Image image, PreviewFrame frame});

class ThermalCanvas extends StatefulWidget {
  const ThermalCanvas({
    super.key,
    required this.geometry,
    required this.preview,
    required this.markers,
    required this.onViewChanged,
    required this.onTap,
  });

  final ViewportGeometry geometry;
  final ValueNotifier<RenderedPreview?> preview;
  final Set<ThermalMarker> markers;
  final void Function(double zoom, Offset focus) onViewChanged;
  final VoidCallback onTap;

  @override
  State<ThermalCanvas> createState() => _ThermalCanvasState();
}

class _ThermalCanvasState extends State<ThermalCanvas> {
  final _markerTracker = ThermalMarkerTracker();
  final _clock = Stopwatch()..start();
  Offset? _anchor;
  Offset _doubleTapPoint = Offset.zero;
  double _startZoom = 1;

  void _zoomAt(double zoom, Offset localPoint) {
    final view = widget.geometry;
    final point = Offset(
      localPoint.dx.clamp(view.visible.left, view.visible.right),
      localPoint.dy.clamp(view.visible.top, view.visible.bottom),
    );
    final next = zoom.clamp(1.0, thermalZoomMax);
    widget.onViewChanged(
      next,
      view.focusFor(view.unproject(point), point, next),
    );
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: (event) {
      if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
        GestureBinding.instance.pointerSignalResolver.register(event, (signal) {
          final factor = event.scrollDelta.dy < 0 ? 1.2 : 1 / 1.2;
          _zoomAt(widget.geometry.zoom * factor, event.localPosition);
        });
      }
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onDoubleTapDown: (details) => _doubleTapPoint = details.localPosition,
      onDoubleTap: () =>
          _zoomAt(widget.geometry.zoom > 1 ? 1 : 2, _doubleTapPoint),
      onScaleStart: (details) {
        _startZoom = widget.geometry.zoom;
        _anchor = widget.geometry.unproject(details.localFocalPoint);
      },
      onScaleUpdate: (details) {
        final anchor = _anchor;
        if (anchor == null) return;
        final zoom = (_startZoom * details.scale).clamp(1.0, thermalZoomMax);
        widget.onViewChanged(
          zoom,
          widget.geometry.focusFor(anchor, details.localFocalPoint, zoom),
        );
      },
      onScaleEnd: (_) => _anchor = null,
      child: RepaintBoundary(
        child: ValueListenableBuilder<RenderedPreview?>(
          valueListenable: widget.preview,
          builder: (context, preview, _) {
            if (preview == null) return const SizedBox.expand();
            final geometry = widget.geometry;
            final readings = _markerTracker.update(
              preview.frame,
              geometry,
              widget.markers,
              _clock.elapsed,
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fromRect(
                  rect: geometry.image,
                  child: RotatedBox(
                    quarterTurns: geometry.turns,
                    child: RawImage(
                      image: preview.image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                ),
                if (readings.isNotEmpty)
                  CustomPaint(
                    painter: ThermalMarkerPainter(geometry, readings),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}
