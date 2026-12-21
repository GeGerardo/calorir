# CalorIR

A Flutter thermal viewer and Rust USB driver for Guide Sensmart MobIR
3.0 USB-C cameras (`0525:A4A0`). The project also includes a headless Python
library and a [USB protocol specification](docs/protocol.md).

The viewer displays signed `Y16` thermal counts. Temperature readings in °C
await calibration against physical references.

## Hardware verification

All hardware results below are for the MobIR 3.0 ES2 (`ZC23A`, 256 × 192 IR).

| Platform | Flutter viewer (Rust / nusb) | Rust probe (nusb) | Python (PyUSB / libusb) | USB setup |
| --- | --- | --- | --- | --- |
| Windows 11 | Verified: live preview, controls, resize, and reconnect | Verified: capture, controls, and unplug/replug | Verified: capture and OpenCV viewer | [WinUSB on Interface 0](#windows-winusb) |
| macOS | Runner configured; hardware checks pending | Verified: capture, controls, and unplug/replug | Hardware checks pending | IOKit on Interface 0 for the [Rust probe](#rust-cli-probe) |
| Linux | Runner configured; hardware checks pending | Hardware checks pending | Hardware checks pending | [udev permissions](#linux-udev-permissions) |
| Android | Verified on Galaxy S10+ (Android 12, ARM64): live preview, controls, and unplug/reconnect | — | — | [USB Host permission](#android-prototype) |

The Windows ES2 sustained 30.0 camera FPS in Rust probe and Flutter bridge
tests. On Android, the ES2 sustained 30.0 FPS for capture and preview over
37 seconds, with a 40 ms maximum frame gap and no parser drops or preview
skips. The macOS Rust probe passed a 30-second streaming check; its FPS was not
reported. See the [roadmap](docs/roadmap.md) for cross-platform work and future
viewer features.

## Windows Quick Start

### Windows (WinUSB)

1. Plug in the MobIR 3.0. Open [Zadig](https://zadig.akeo.ie/) and select
   **Options → List All Devices**.
2. Select **`iAP Interface (Interface 0)`** (`USB ID: 0525 A4A0`, `MI_00`).
3. Choose **WinUSB** as the target driver and click **Install Driver**.

Leave Interface 1 (`com.guide.ZC23A` on the ES2) alone. The default transport
uses Interface 0, with bulk endpoints `0x02` OUT and `0x82` IN.

### Build and launch the viewer

On Windows x64, install Flutter **3.50.3**, Rust via [rustup](https://rustup.rs/)
(`cargo` and `rustup` on `PATH`), and Visual Studio's **Desktop development with
C++** workload, including **C++ CMake tools for Windows**. From the repository root:

```powershell
cd app
flutter pub get --enforce-lockfile
flutter build windows --no-pub
.\build\windows\x64\runner\Release\calorir.exe
```

If you built the old `mobir3_viewer.exe` in this checkout, run `flutter clean`
once from `app/` before following the build commands. This clears cached CMake
references to the previous target name.

Close other apps using the camera and click **Connect**. If the camera is
unplugged during capture, plug it back in and click **Reconnect**.

### Viewer controls

| Control | Shortcut | What it does |
| --- | --- | --- |
| Connect / Disconnect / Reconnect | — | Start or stop capture, or reconnect after an error |
| Shutter | `S` | Trigger the mechanical shutter |
| Save photo | `P` | Save a rendered PNG and its matching raw Y16 frame on Android and Windows |
| Record video / Stop recording | — | Record an H.264 MP4 on Android; the REC timer is visible in Clean View |
| Camera controls → NUC | `N` | Trigger non-uniformity correction |
| Camera controls → Low / High | `L` / `H` | Switch measurement range |
| Palette | `C` | Choose Inferno, White-Hot, Black-Hot, Hot, Turbo, or Jet; the picker shows each colour ramp and a suggested use |
| Contrast | `G` / `K` / `M` | Switch between full-frame and visible-crop auto contrast, lock/unlock the display window, or toggle the 64-count floor |
| Rotate 90° | `R` | Rotate the preview clockwise without changing the phone's orientation |
| Zoom | `=` / `-` / `0` | Zoom in, out, or reset to 1×; scroll or pinch to zoom around a point, and drag to pan |
| Markers | `X` | Show the center sample or the highest and lowest samples in the visible crop |
| Diagnostics | `I` | Open stream stats and frame information |
| Clean View | `V` | Hide the controls; tap the viewfinder or use **Show controls** to restore them |

Shortcuts apply while streaming with the viewer focused. Only zoom in and out
repeat when held. After a range change, wait for the `[SHUTTER]` badge to clear
and the reported range to update before switching again.

The default preview uses Inferno and stretches the full frame's 1st–99th
percentile. **Visible crop** recalculates the stretch from the area in view;
**Lock contrast** keeps the current display bounds fixed as you pan. **Re-level**
samples new bounds. A shutter, NUC, range change, or new connection releases the
lock. The contrast floor limits noise amplification in near-uniform scenes and
affects only the display. Markers show signed Y16 counts from individual pixels
about four times per second and update immediately when the view changes. Near
ties keep the previous marker position to reduce jumping;
extreme pixels can fall outside the display stretch. The scale labels the display
window; diagnostics also show the full frame's minimum and maximum.
On the ES2, `[SHUTTER]` indicates a reported transition; the viewer holds the
last normal frame if one is available. If the status persists for five seconds,
the viewer shows incoming frames and marks the status `[STUCK]`. Diagnostics
include the reported range, signed Y16 min/max, camera and preview FPS, longest
frame gap, preview skips, and parser resynchronization counters.

**Save photo** captures the displayed frame with its palette and contrast and
the current image rotation. The PNG shows the full thermal image at 3× scale
without zoom or overlays. The matching `.npy` file stores full-resolution,
unrotated signed 16-bit counts in sensor row order; load it with `numpy.load()`.
Windows saves both files in `Pictures/CalorIR`. On Android 10 and later, the PNG
appears in the gallery under `Pictures/CalorIR` and the raw file is in
`Download/CalorIR`. On Android 7–9, both files go to the app's external
`Pictures/CalorIR` directory, outside the gallery, and are removed on uninstall.

Android video records the full thermal image without sound or overlays, using
the preview's palette and contrast. The image angle is fixed at the start of
each clip. Stop recording to save to `Movies/CalorIR`; Android 7–9 uses the
app's external `Movies/CalorIR` instead. Disconnecting, unplugging the camera,
or sending the app to the background also stops and saves. If encoding falls
behind, the viewer skips recording frames to keep the preview responsive and
reports how many frames delivered to the preview were skipped by the recording
path. Diagnostics counts frames skipped before the preview separately.
Force-stopping the app or losing power can interrupt saving. Desktop recording
is deferred.

On the Galaxy S10+ with the ES2, the viewer saved a matching PNG/Y16 pair
and playable H.264 clips after Stop, Home, and a physical camera unplug.
One 107-second portrait clip decoded at 29.99 FPS. With 1.5× zoom,
visible-crop contrast, and all three markers enabled, a separate 32-second
sample sustained 30.0 camera and preview FPS with no preview skips.
The Windows capture path and Android 7–9 storage fallback still need live
hardware verification.

## Python Library and Research Toolkit

The `mobir3` library supports headless capture and scripting. The Python tools
also cover protocol experiments, [fixture capture](scripts/capture_fixture.py),
and [radiometry experiments](scripts/spike_radiometry.py).

Install [uv](https://docs.astral.sh/uv/getting-started/installation/) and run
from the repository root. The headless probe captures one frame:

```powershell
uv sync --locked
uv run --locked mobir3-probe
```

Install the viewer extra for the OpenCV live viewer or to save a probe image:

```powershell
uv sync --locked --extra viewer
uv run --locked --extra viewer mobir3-view
uv run --locked --extra viewer mobir3-probe --save preview.png
```

The OpenCV viewer uses the same letter keys for shutter, NUC, range, palette,
and contrast floor. Press `w` to save the displayed frame's signed Y16 counts
(`.npy`) and preview (`.png`), or `q` / `Esc` to quit. Use `--min-span` to set
the contrast floor in raw counts (`64` by default, `0` to start with it off).
The viewer prints frame timing and parser stats on exit.

Python uses `libusb-package` and also checks Homebrew's `libusb` on macOS.
Python USB capture on macOS is unverified; use the [Rust probe](#rust-cli-probe)
for the hardware-tested path.

## Rust CLI Probe

`mobir3-usb` uses `nusb` for USB bulk transfers and `mobir3-core` for command
framing, frame parsing, and ZC23A telemetry. `mobir3-core` has no USB or UI
dependencies. `mobir3-ffi` connects the driver to the Flutter viewer.

With `rustup` installed, run from `rust/` to capture one frame, measure sustained
capture, or exercise the controls:

```powershell
cargo run --release --locked -p mobir3-usb --bin mobir3-probe
cargo run --release --locked -p mobir3-usb --bin mobir3-probe -- --duration 30 --discard-initial
cargo run --release --locked -p mobir3-usb --bin mobir3-probe -- --frames 300 --discard-initial --low-at 15 --shutter-at 45 --nuc-at 90 --high-at 135 --low-at 220
```

Close other apps using the camera before running the probe. `--duration` starts
at the first valid frame; scripted commands are sent after receiving the specified
one-based frame number. Pass `--help` after `--` for connection and timeout options.

On macOS, the ES2 worked through IOKit on the default interface without a
separate driver install. Unplugging during capture can report
`Bulk IN: unknown (error 0xe00002ed)` (IOKit's `kIOReturnNotResponding`). Plug
the camera back in and rerun the probe to resume capture.

## Other Platforms and Camera Models

The macOS Flutter runner includes the sandbox USB entitlement. The macOS and
Linux Flutter runners have not been verified with a live camera.

### Android prototype

Using the camera requires an ARM64 phone with USB Host support and Android 7.0
or later. Hardware testing so far covers the Galaxy S10+ on Android 12.
Permission denial, permission timeout, and screen lock have not been tested on
hardware.
Android grants access through the USB permission prompt. The Kotlin host opens
the connection, and the same Rust driver used on desktop takes a duplicate file
descriptor. Close FocusIR or any other app using the camera before connecting.

To build a local test APK on Windows with Flutter **3.50.3**, use JDK **17** and
the Android command-line SDK with platform-tools, Android SDK Platform **36**,
Build-Tools **36.0.0**, and NDK **28.2.13676358**. Point `ANDROID_HOME` to the SDK
and `ANDROID_NDK_HOME` to its `ndk/28.2.13676358` directory. With the current
command-line tools, install the packages using `android sdk install` with
`platform-tools`, `platforms/android-36`, `build-tools/36.0.0`, and
`ndk/28.2.13676358`. Then, from `app/`:

```powershell
rustup toolchain install 1.92.0 --profile minimal --target aarch64-linux-android
flutter pub get --enforce-lockfile
flutter build apk --release --target-platform android-arm64 --no-pub
```

The release-mode APK uses local debug signing for testing. CalorIR uses
`com.gegerardo.calorir` and installs separately from the old MobIR 3.0 viewer.
On Android 11 or later, enable **Wireless debugging** and pair once to keep
`adb` available while the ES2 uses the phone's USB-C port. Put the phone and
computer on the same network:

```powershell
adb pair PHONE_IP:PAIRING_PORT
adb connect PHONE_IP:DEBUGGING_PORT
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

Use the pairing port shown under **Pair device with pairing code** and the
debugging port shown on the main **Wireless debugging** page. On the phone, tap
**Connect** and grant USB permission if prompted. Disconnecting or sending the
app into the background stops capture; tap **Connect** again to resume. After
unplugging during capture, reinsert the camera and tap **Reconnect**.

Android hides the system bars while streaming; swipe from a system edge to
reveal them. The Android startup angle matches the directly mounted ES2 on the
Galaxy S10+. Use **Rotate 90°** if your mount or USB-C insertion differs.
**Follow phone rotation** is
enabled by default so the view tracks changes in display orientation. Turn it
off under **Camera controls** if the camera is mounted independently, such as
on a USB-C extension cable.

### Linux (udev permissions)

To grant non-root access to the camera, install the repository's
[udev rule](udev/99-mobir3.rules) from the repository root:

```bash
sudo cp udev/99-mobir3.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
```

### Camera model configurations

| Model code | Product | IR resolution | VIS resolution | Frame size | Hardware status |
| --- | --- | --- | --- | ---: | --- |
| `ZC23A` | MobIR 3.0 ES2 | 256 × 192 | — | 99,840 B | See [hardware verification](#hardware-verification) |
| `ZC23B` | MobIR 3.0 ES2+ | 256 × 192 | 800 × 600 (NV12/YUV420) | 819,712 B | Parser configuration; hardware checks pending |
| `ZC23C` | MobIR 3.0 ES1 | 120 × 90 | — | 23,040 B | Parser configuration; hardware checks pending |

## Development and Tests

The test suites run without a camera. On a fresh checkout, dependency
installation may require network access.

**Python** (from the repository root):

```powershell
uv sync --locked --extra viewer
uv run --no-sync ruff check .
uv run --no-sync pytest -q
```

For headless dependency changes, also verify `uv sync --locked` without the viewer extra.

**Rust** (from `rust/`):

```powershell
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
```

**Flutter** (from `app/`, Windows):

```powershell
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build windows --no-pub
```

### Native build and generated files

The Flutter Native Assets hook builds and bundles `mobir3-ffi`. Keep the Rust
`1.92.0` toolchain pins aligned in [`rust/rust-toolchain.toml`](rust/rust-toolchain.toml)
and [`rust/crates/mobir3-ffi/rust-toolchain.toml`](rust/crates/mobir3-ffi/rust-toolchain.toml).
After changing the bridge API, use `flutter_rust_bridge_codegen` **2.13.0** and
a Rust 1.92-compatible `cargo-expand` (for example **1.0.127**). From `app/`:

```powershell
flutter_rust_bridge_codegen generate --config-file flutter_rust_bridge.yaml
cargo fmt --manifest-path ../rust/Cargo.toml --all
```

The preview palette tables come from OpenCV; see the
[third-party notice](app/THIRD_PARTY_NOTICES.md). From the repository root,
regenerate them with `uv run --locked --extra viewer python scripts/generate_preview_palettes.py`.

### Capture fixtures

Python and Rust tests share the [scrubbed ZC23A capture](tests/fixtures/zc23a_shutter_range.npz)
of 50 frames. `timestamps` and `phase_starts` are relative host monotonic seconds;
`events` identifies the baseline or the command sent at phase start rather than
when the camera applied it. The 15 serial bytes at ParamLine offset 382 were
zeroed; the other frame bytes were preserved.

To record a local capture with a connected ZC23A, choose a new output file
outside the repo, for example on PowerShell from the repository root:

```powershell
uv run --locked python scripts/capture_fixture.py "$env:TEMP/zc23a_new.npz"
```

### Stream diagnostics

Parser counters distinguish initial alignment (`init`) through the first frame
from steady streaming (`stream`). `dropped_bytes` and `bad_end_markers` measure
parser resynchronization; initial drops can occur when a read starts mid-frame.
Compare FPS and the longest gap with the expected cadence, since zero parser
drops can still accompany skips or stalls. On an error exit after at least one
frame, `since_last_frame` reports the elapsed time since the last frame.

## Help test a camera

Reports from MobIR 3.0 ES1 and ES2+ owners are especially useful. Linux camera
checks and macOS viewer or Python capture checks are also welcome. If you can
run the [Rust probe](#rust-cli-probe), try a 30-second capture from `rust/`:

```powershell
cargo run --release --locked -p mobir3-usb --bin mobir3-probe -- --duration 30 --discard-initial
```

Open a [hardware report](https://github.com/GeGerardo/calorir/issues/new?template=hardware-report.md)
with your camera model, system version, and the probe output or error. Remove
any serial numbers before posting. If a frame sample would help, ask in the
issue how to prepare it. Keep original captures and factory calibration exports
out of public reports.

## Documentation and License

- [Camera specifications](docs/camera-specs.md) — manufacturer specifications for ES2 and ES2+.
- [USB protocol](docs/protocol.md) — endpoints, framing, CRC-32, commands, and frame layouts.
- [Roadmap](docs/roadmap.md) — preview downloads, image quality, calibration, and working with other projects.

Copyright © 2026. Project source is licensed under the [Mozilla Public License 2.0](LICENSE).
Earlier revisions retain the license in their own `LICENSE` file: Apache-2.0
from `6fa5955` through `88ed8a1`, and MIT before that switch.
See the [third-party notices](app/THIRD_PARTY_NOTICES.md) for the preview palettes.
The app also includes these notices under **Licenses** on the connection screen.
