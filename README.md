# mobir3-usb

Cross-platform (Windows & Linux) Python driver, protocol specification, and live thermal viewer for **Guide Sensmart MobIR 3.0** USB-C thermal cameras (`VID:PID 0525:A4A0`, models `ZC23A` / ES2, `ZC23B` / ES2+, `ZC23C` / ES1).

> **Status:** Live `256 × 192` signed `int16` `Y16` streaming is **verified working on Windows** (`ZC23A` / MobIR 3.0 ES2 via WinUSB on Interface 0). Radiometric `°C` temperature conversion is in progress; Linux and macOS are currently untested on hardware.

## Supported Models

| Model code | Product name | IR resolution | VIS resolution | Frame size |
| --- | --- | --- | --- | ---: |
| `ZC23A` | MobIR 3.0 ES2 | `256 × 192` | — | `99,840 B` |
| `ZC23B` | MobIR 3.0 ES2+ | `256 × 192` | `800 × 600` (NV12/YUV420) | `819,712 B` |
| `ZC23C` | MobIR 3.0 ES1 | `120 × 90` | — | `23,040 B` |

## Setup

### 1. Install with uv

Install [uv](https://docs.astral.sh/uv/getting-started/installation/), then run from the repository root:

```bash
uv sync --locked
```

To install OpenCV for the live viewer or `mobir3-probe --save`:

```bash
uv sync --locked --extra viewer
```

### 2. Driver / Permissions

#### Windows (WinUSB)
Windows does not bind a driver to the MobIR 3.0 by default. Use [Zadig](https://zadig.akeo.ie/):

1. Plug in the MobIR 3.0.
2. Open Zadig → **Options → List All Devices**.
3. Select **`iAP Interface (Interface 0)`** (`USB ID: 0525 A4A0`, `MI_00`).
4. Set the target driver to **WinUSB** and click **Install Driver**.

*(Do **not** bind Interface 1 / `com.guide.ZC23A` unless you specifically test fallback endpoints — the default transport uses Interface 0, EP `0x02` OUT and EP `0x82` IN.)*

#### Linux (`libusb` + `udev`)
No kernel driver is required. Install the udev rule for non-root access:

```bash
sudo cp udev/99-mobir3.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
```

#### macOS (`IOKit` + `libusb`)
No driver installation is required. `libusb-package` bundles `libusb`, and `mobir3` also checks Homebrew’s `libusb` (`/opt/homebrew/lib/libusb-1.0.dylib` on Apple Silicon and `/usr/local/lib/libusb-1.0.dylib` on Intel) if you install it with `brew install libusb`.

If macOS claims Interface 0 (`iAP Interface`) with a system driver, run with `sudo` or test Interface 1 (`--interface 1 --alt 1 --ep-out 0x01 --ep-in 0x81`).

## Usage

### Probe connection and grab one frame

```powershell
uv run --locked mobir3-probe
```

### Live thermal viewer

```powershell
uv run --locked --extra viewer mobir3-view
```

Viewer keyboard shortcuts:
- `c` — cycle colormap (Inferno, Ironbow/Hot, Jet, Turbo, Grayscale)
- `s` — trigger mechanical shutter
- `n` — trigger NUC
- `l` / `h` — switch to Low / High temperature range
- `m` — toggle the minimum display contrast span (raw counts)
- `w` — save current raw `Y16` frame (`.npy`) and colorized `.png`
- `q` / `Esc` — quit cleanly (sends stop-stream command)

The viewer stretches the 1st–99th percentile of each image, using a minimum
span of 64 raw counts by default to limit noise amplification in near-uniform
scenes. Set `--min-span` to adjust the floor, or `--min-span 0` to start with
the floor off (`m` then enables the default). This only affects the preview.

On the ES2 (`ZC23A`), the viewer holds the last frame with normal shutter
status and shows `[SHUTTER]` while the camera reports a transition. If no such
frame has arrived yet, it shows the incoming image with the same badge. After
five seconds of stuck status the viewer shows incoming frames and marks the
status `[STUCK]`. `w` saves the displayed frame's raw counts and its preview.

On exit, the viewer reports average FPS and the longest gap between frames it
received. These include rendering and key handling time. If an error ends
the viewer after a frame has arrived, `since_last_frame` shows the elapsed
time from that frame to error reporting. `dropped_bytes` and
`bad_end_markers` count parser resynchronization, with `init` covering alignment
through the first frame and `stream` covering the rest. Initial drops can occur
when reading starts mid-frame. Zero parser drops do not rule out skipped frames
or stalls; compare the frame rate and longest gap with the expected cadence.

## Development & Tests

```powershell
uv sync --locked --extra viewer
uv run --no-sync ruff check .
uv run --no-sync pytest -q
```

The tests include a real ZC23A shutter/range capture and run without a camera. To record
another fixture with a connected ZC23A, choose a new output file:

```powershell
uv run --locked python scripts/capture_fixture.py tests/fixtures/zc23a_new.npz
```

The checked-in capture contains 50 frames. `timestamps` and `phase_starts` are host
monotonic seconds relative to capture start. `events` identifies the baseline or the
command sent at the start of a phase; it does not mark when the camera applied it.
The 15 ASCII serial bytes at offset 382 in each captured `ParamLine` were zeroed;
the other frame bytes were preserved in the saved header, Y16, and ParamLine arrays.

### Rust protocol core

`rust/crates/mobir3-core` ports command framing, frame parsing, and ZC23A
telemetry without USB, UI, or runtime crate dependencies. Its tests use the same
scrubbed ZC23A capture as Python and run without a camera. With `rustup` installed,
run the following from the repository root to use the toolchain pinned in
`rust/rust-toolchain.toml`:

```powershell
cd rust
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
```

### Rust USB capture prototype

`rust/crates/mobir3-usb` uses `nusb` for bulk transfers and `mobir3-core` for
command framing and frame parsing. Live capture and controls were verified on
Windows 11 with the MobIR 3.0 ES2 (`ZC23A`) and the [WinUSB setup above](#windows-winusb).
Linux and macOS hardware verification is pending.

From `rust/`, capture one frame, measure sustained capture, or exercise the controls:

```powershell
cargo run --release --locked -p mobir3-usb --bin mobir3-probe
cargo run --release --locked -p mobir3-usb --bin mobir3-probe -- --duration 30 --discard-initial
cargo run --release --locked -p mobir3-usb --bin mobir3-probe -- --frames 300 --discard-initial --low-at 15 --shutter-at 45 --nuc-at 90 --high-at 135 --low-at 220
```

Close other camera apps before running the probe. It reports signed Y16 counts,
changes in reported range and shutter status, FPS, longest frame gap, and parser
resync counters. `--duration` starts at the first valid frame, and scripted controls
are sent after receiving the specified one-based frame number. Use `--help` for
connection and timeout options.

## Documentation

- [`docs/camera-specs.md`](docs/camera-specs.md) — manufacturer specifications for the ES2 and ES2+, plus feature follow-ups.
- [`docs/protocol.md`](docs/protocol.md) — USB protocol specification (endpoints, framing, CRC-32, commands, frame layout).
- [`docs/roadmap.md`](docs/roadmap.md) — Python milestones and the planned cross-platform Rust + Flutter app.

## License

Copyright © 2026. Licensed under the Apache License, Version 2.0 — see [`LICENSE`](LICENSE).
