# Cross-platform app roadmap

Finish the Python library and tooling first. Keep Python and NumPy for protocol
and calibration research. `Thermometer.to_celsius(frame)` and temperature
overlays depend on physical reference measurements that establish a valid
conversion and its range. The existing viewer can display raw thermal counts in
the meantime.

## Rust core and Flutter app

1. Port the verified command framing, frame parser, and telemetry to a Rust
   library with no USB or UI dependencies. Use [the protocol specification](protocol.md)
   and [the captured ZC23A fixture](../tests/fixtures/zc23a_shutter_range.npz)
   to check parity with Python, including signed Y16, arbitrary USB chunk
   boundaries, resynchronization, and reported range and shutter status.
2. Prototype live capture with `nusb` on Windows, Linux, and macOS. Verify the
   actual camera on each OS before claiming support. Windows still needs WinUSB
   on Interface 0, Linux needs user access to the device, and macOS needs a
   hardware check for whether the app can claim the required interface.
3. Use Flutter for the shared app UI and evaluate `flutter_rust_bridge` for
   calling into Rust. Start with a live raw-count preview, shutter, and range
   controls; test sustained streaming and unplug/replug before expanding the UI.
4. On Android, use Kotlin `UsbManager` for USB Host permission and file
   descriptor acquisition. Reuse the Rust `nusb` transport, parser, and Flutter
   preview. Verify sustained streaming, controls, and reconnect on a physical
   Android device before claiming support.
5. Improve the shared viewer for outdoor use. Android field feedback: the
   buttons and diagnostics take too much room, especially in landscape, and the
   thermal image appeared rotated by 90°. Prioritize a preview-first layout with
   collapsible controls and diagnostics, then validate image orientation with a
   known upright target in portrait and both landscape directions. Include a
   manual rotation control for different camera mountings.

## FocusIR ideas for the viewer

The installed FocusIR V3.1.13 APK contains resources for center and high/low
markers, zoom buttons, rotation, a palette chooser, stills/video, picture-in-picture,
and temperature-based isotherms and alarms. The resources cover multiple camera
models and don't establish which controls appear on the ES2.

- **Outdoor viewer first:** a visible zoom multiplier and one-tap reset, clear
  White-Hot/Black-Hot choices with examples, and optional center and relative
  high/low markers. Keep the markers aligned with the visible crop and label
  them as relative Y16 values. Compare crop-based auto-contrast and contrast
  lock during panning before choosing defaults.
- **Capture next:** start with a still that preserves the signed Y16 samples
  alongside the rendered image, then evaluate video if it is useful in the field.
- **After radiometry:** calibrated center/spot readings, upper/lower or band
  isotherms, and threshold alarms. An earlier hot-highlight palette can operate
  on relative display intensity. ES2 picture-in-picture would use the phone
  camera; built-in visible/IR fusion needs separate ES2+ hardware validation.

**iOS is exploratory.** Flutter can build an iOS UI, but ordinary App Store
apps do not have a general-purpose USB bulk API. Investigate whether the camera
exposes an authorized External Accessory session, which may require Guide
Sensmart's cooperation through Apple's MFi program. Verify the protocol and
authorization on hardware before committing to direct USB support or App Store
distribution. Sideloading does not establish that the camera is accessible.
