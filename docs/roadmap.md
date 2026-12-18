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
5. The outdoor viewer adds a preview-first layout, collapsible controls and
   diagnostics, manual rotation, Android display-rotation tracking, zoom and
   pan, and outdoor contrast and marker tools. Validate the image orientation
   with a known upright target in portrait and both landscape directions. Compare
   full-frame auto contrast, visible-crop auto contrast, and lock while panning
   outdoors before changing the default.

## FocusIR ideas for the viewer

The installed FocusIR V3.1.13 APK contains resources for center and high/low
markers, zoom buttons, rotation, a palette chooser, stills/video, picture-in-picture,
and temperature-based isotherms and alarms. The resources cover multiple camera
models and don't establish which controls appear on the ES2.

- **Outdoor viewer:** The viewer has a zoom multiplier and one-tap reset,
  White-Hot and Black-Hot with colour ramp previews, and optional center and
  relative high/low Y16 markers aligned with the visible crop.
- **After radiometry:** calibrated center/spot readings, upper/lower or band
  isotherms, and threshold alarms. An earlier hot-highlight palette can operate
  on relative display intensity. ES2 picture-in-picture would use the phone
  camera; built-in visible/IR fusion needs separate ES2+ hardware validation.

## Next: Step 5.5 polish and capture

- **Orientation:** On the directly mounted ES2/Galaxy S10+ setup the feed
  starts 90° clockwise; three clockwise taps made it upright. Use a 90°
  counterclockwise Android default for the verified setup, retain manual
  rotation and the fixed-mount option, and keep the desktop default unchanged.
  Verify an upright target from a fresh launch in portrait and both landscapes.
- **Markers:** Start with updates around four times per second while streaming
  and refresh immediately when the view or marker selection changes. Use
  tabular digits and keep the extrema from jumping between nearly equal
  pixels; reset on shutter and range changes or when the tracked pixel leaves
  the crop. Keep readouts labeled as Y16 counts and tune on hardware.
- **Palette guidance:** Put short, touch-discoverable use cases beside the
  existing ramp previews. For example, White-Hot is useful for finding warm
  objects on a cool background, Black-Hot reverses that visual emphasis, and
  Inferno makes warm areas stand out in mixed scenes. Evaluate descriptions
  against the actual ramps and avoid implying calibrated temperature.
- **Photos:** Save a rendered PNG with the corresponding full native frame's
  signed Y16 as a separate file. Keep the two tied to the same frame, and make
  it clear that the PNG reflects the viewer settings. Prefer MediaStore for
  Android gallery images (Android 10+) and the user's Pictures folder on
  Windows; choose a compatible save path for older Android versions and raw data.
- **Video:** Add a record/stop action with a visible timer. Start with Android
  MP4/H.264 using MediaCodec and MediaMuxer. Desktop format and encoder remain
  open: compare Windows Media Foundation, an FFmpeg dependency, or MJPEG/AVI
  before promising desktop parity. Keep encoding off the preview path and
  verify playback, dropped frames, and finalization on disconnect or backgrounding.

## Later: thermal image quality

The ES2/Galaxy S10+ screenshots show smoother gradients, more visible shadow
detail, and clearer toes and fabric edges in FocusIR. The apps were captured at
different times, and the screenshots do not establish FocusIR's processing or
the state of its SR toggle. Compare a fixed scene with matched view and palette,
and use recorded Y16 frames to isolate changes in our renderer. Start with
highlight/shadow roll-off and steadier auto contrast. Then evaluate edge-aware
denoising, motion-aware temporal filtering, and detail enhancement before trying
2× display upscaling or an Ironbow-style palette. Investigate column correction
only if repeatable striping is measurable; the `guogai` export is unverified.
Keep raw Y16 unchanged, offer a baseline preview for comparison, and measure
FPS, preview skips, and motion artifacts on the phone before changing defaults.

## Later: generic app name and multi-camera support

Choose a vendor-neutral name for the app; consider renaming the repository
separately. Keep the MobIR Rust crates and Python package model-specific. Add a
shared camera interface when a second driver exposes what needs to be common,
including capability differences. Decide Android application ID and upgrade
continuity before publishing under a new name: changing the application ID makes
Android install a separate app. No name or package migration is selected yet.

**iOS is exploratory.** Flutter can build an iOS UI, but ordinary App Store
apps do not have a general-purpose USB bulk API. Investigate whether the camera
exposes an authorized External Accessory session, which may require Guide
Sensmart's cooperation through Apple's MFi program. Verify the protocol and
authorization on hardware before committing to direct USB support or App Store
distribution. Sideloading does not establish that the camera is accessible.
