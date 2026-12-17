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
4. On Android, prototype a Kotlin transport using `UsbManager` and the USB
   Host permission flow. Verify bulk transfers on a physical Android device
   before integrating it with Flutter.

**iOS is exploratory.** Flutter can build an iOS UI, but ordinary App Store
apps do not have a general-purpose USB bulk API. Investigate whether the camera
exposes an authorized External Accessory session, which may require Guide
Sensmart's cooperation through Apple's MFi program. Verify the protocol and
authorization on hardware before committing to direct USB support or App Store
distribution. Sideloading does not establish that the camera is accessible.
