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

### 1. Create a virtual environment and install

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -e ".[dev]"
```

On Linux:

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -e ".[dev]"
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
mobir3-probe
```

### Live thermal viewer

```powershell
mobir3-view
```

Viewer keyboard shortcuts:
- `c` — cycle colormap (Inferno, Ironbow/Hot, Jet, Turbo, Grayscale)
- `s` — trigger mechanical shutter
- `n` — trigger NUC
- `l` / `h` — switch to Low / High temperature range
- `w` — save current raw `Y16` frame (`.npy`) and colorized `.png`
- `q` / `Esc` — quit cleanly (sends stop-stream command)

## Development & Tests

```powershell
pytest
```

## Documentation

- [`docs/protocol.md`](docs/protocol.md) — USB protocol specification (endpoints, framing, CRC-32, commands, frame layout).

## License

MIT — see [`LICENSE`](LICENSE).
