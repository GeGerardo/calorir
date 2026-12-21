# Project roadmap

## Work with other thermal camera projects

Keep CalorIR independent under MPL-2.0. LibreTherm's own code and trained
models come with [noncommercial terms](https://github.com/delphicchen/LibreTherm/blob/main/LICENSE).
A merge would tie the combined viewer to those terms. Keeping the driver here
lets other projects use it without taking on our viewer or needing a camera
manufacturer's software kit. Keep Python and NumPy available for protocol and
calibration research.

Share the [MobIR 3.0 protocol notes](protocol.md) and the checked-in frame
sample now. Another project can reuse the driver or write its own using the
same notes and sample. The verified streaming work covers the MobIR 3.0 ES2;
temperature conversion is still unverified. LibreTherm's current MobIR 2S and
2T support is for a different camera family. A note to its maintainer can ask
about interest in the ES2 today. Its temperature features would still need a
verified conversion for the ES2.

## Make the viewer easier to try

Prepare preview downloads for Windows and 64-bit Android while image quality and
calibration work continue. Label them clearly: the preview shows raw sensor
counts, and temperature readings in degrees Celsius are unavailable.

- **Windows:** Package the viewer and its required files in a zip archive. Test
  it on a machine without the build tools. Document how to select Interface 0
  in Zadig and how to restore the previous driver. Verify both steps on Windows
  before publishing those instructions.
- **Android:** Provide an installable preview for phones with 64-bit ARM
  processors. Choose the application identifier and signing key before promising
  that users can install later versions over the preview. Changing either may
  require a separate install or an uninstall.
- **Hardware reports:** Ask testers for the camera model, system version, and
  probe output. Reports from MobIR 3.0 ES1 and ES2+ owners and from Linux users
  are especially useful. On macOS, the Rust probe has been tested on an ES2;
  live checks of the viewer and Python capture are still welcome.

## Calibrate temperature readings

Start with the ES2 in its Low range. Warm up the camera and run the existing
experiment. Check the readings against measured targets that were left out of
the fit, and see whether they drift over time or change after the shutter runs.
Set a time limit for investigating the factory calibration data before starting
that work. Review the results before moving on to High or other models.

- If the factory conversion can be verified, document the formula, the inputs
  it uses, and the temperatures and camera models it was checked against. Check
  it on another unit before claiming it works generally.
- If the factory conversion remains unclear, publish a per-camera calibration
  procedure only if it passes the reference checks. State the tested range and
  conditions. If it fails, record the results and keep the viewer in raw counts.

Use synthetic calibration examples and deliberately selected frame samples with
device identifiers removed. Keep the original captures and each camera's
factory calibration files out of the repository. Add temperature readouts only
after the conversion has passed physical reference checks for their intended use.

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

## Step 5.5 polish and capture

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
- **Video:** The Android recorder uses MediaCodec and MediaMuxer for H.264 MP4.
  Verify playback, dropped frames, and finalization on disconnect and
  backgrounding on hardware. Desktop video is a separate follow-up: compare
  Windows Media Foundation, an FFmpeg dependency, and MJPEG/AVI.

## Next viewer work: thermal image quality

The ES2/Galaxy S10+ screenshots show smoother gradients, more visible shadow
detail, and clearer toes and fabric edges in FocusIR. The apps were captured at
different times, and the screenshots do not establish FocusIR's processing or
whether its super-resolution option was on. Compare a fixed scene with matched
view and palette, and use recorded Y16 frames to isolate changes in our
renderer. Start with
highlight/shadow roll-off and steadier auto contrast. Then evaluate edge-aware
denoising, motion-aware temporal filtering, and detail enhancement before trying
2× display upscaling or an Ironbow-style palette. Investigate column correction
only if repeatable striping is measurable; the `guogai` export is unverified.
Keep raw Y16 unchanged, offer a baseline preview for comparison, and measure
frame rate, preview skips, and motion artifacts on the phone before changing
defaults.

### Record the ES2 baseline

Warm up the ES2 on USB and close any other app using it. Keep the camera propped
in the same position for the static checks. For the FocusIR comparison, use a
steady scene, switch apps or hosts promptly, match framing and use White-Hot in
both apps if available. Note any difference in warm-up, shutter timing, or
super-resolution settings. Put the reference screenshots in `captures/` too.

From the repository root, run these commands with the camera connected to the
PC. `uv sync --locked` installs the headless capture dependencies.

```powershell
uv run --locked python scripts/capture_y16_sequence.py static.npz --duration 12
uv run --locked python scripts/capture_y16_sequence.py uniform.npz --duration 30 --shutter-at 15
uv run --locked python scripts/capture_y16_sequence.py high-contrast.npz --duration 12
uv run --locked python scripts/capture_y16_sequence.py motion.npz --duration 12
```

- **Static:** Choose a scene with both edges and subtle thermal gradients.
- **Uniform:** Fill the frame with a matte wall or similar uniform target, and
  hold still across the shutter. Use the two settled portions to compare noise
  and repeatable column bias before trying detail enhancement.
- **High contrast:** Keep a warm object and a cool, textured area in frame.
- **Motion:** Move a warm object or hand across the scene, then pan slowly so
  the capture includes motion with both fixed and moving framing.

Each command saves a new archive under the ignored `captures/` directory.
Expect roughly 30 FPS during steady streaming and no steady parser
resynchronization; a shutter can affect the reported maximum gap. Add
`--warmup-seconds` and `--seconds-since-shutter` when you can estimate those
times at capture start. `numpy.load()` reads the native signed `int16` frames
(`y16`), host receipt times relative to the first sample (`timestamps`, in
seconds), and per-frame `measure_range` and `shutter_flags` (`-1` if unknown).
`shutter_command` is the relative host time the command was sent; use the
telemetry to identify the actual transition. Unrecorded times are `NaN`.
No USB serial, raw headers, or parameter lines are saved.
The recorder buffers frames in memory and discards incomplete runs on capture
errors or Ctrl+C. A 60-second run at 30 FPS uses about 170 MiB for its raw
frames and briefly another 170 MiB while assembling the archive.

Replay identical frames through the current renderer and each candidate.
Compare spatial column bias and temporal noise on the uniform clip, retained
detail and edge width on the static and high-contrast clips, and contrast
flicker and visible trails on the motion clip. Advance a candidate only if it
improves its target metric without visibly worsening stripes, edges, or motion.
Use the FocusIR image as a visual reference and repeat the final A/B on the
Galaxy S10+ while checking camera and preview FPS, frame gaps, and skips.

## Later: multi-camera support

CalorIR is the viewer and project name. Keep the MobIR Rust crates and Python
package model-specific. Add a shared camera interface when a second driver
exposes what needs to be common, including capability differences. CalorIR uses
`com.gegerardo.calorir` on Android; choose a signing key before promising
in-place upgrades for public preview APKs.

**iOS is exploratory.** Flutter can build an iOS UI, but ordinary App Store
apps do not have a general-purpose USB bulk API. Investigate whether the camera
exposes an authorized External Accessory session, which may require Guide
Sensmart's cooperation through Apple's MFi program. Verify the protocol and
authorization on hardware before committing to direct USB support or App Store
distribution. Sideloading does not establish that the camera is accessible.
