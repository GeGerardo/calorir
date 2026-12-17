# MobIR 3.0 (`0525:A4A0`) USB Protocol Specification

USB bulk protocol specification for Guide Sensmart MobIR 3.0 thermal camera modules (`ZC23A` / `ZC23B` / `ZC23C`).

## 1. USB Device Identity & Descriptors

| Field | Value |
| --- | --- |
| VID / PID | `0x0525` / `0xA4A0` (USB 2.0 High-Speed) |
| Serial prefix → model | `ZC23A` → ES2 (`256×192`), `ZC23B` → ES2+ (`256×192` + `800×600` VIS), `ZC23C` → ES1 (`120×90`) |
| Active interface | **Interface 0, Alt Setting 0** (`iAP Interface`, class `FF/F0/00`) |
| Bulk OUT endpoint (commands) | **`0x02`** (512 B max packet) |
| Bulk IN endpoint (responses + frames) | **`0x82`** (512 B max packet) |
| Secondary interface | Interface 1 (`com.guide.ZC23A`, class `FF/F0/01`): Alt 0 has 0 endpoints; Alt 1 has Bulk OUT `0x01` and Bulk IN `0x81`. |

## 2. Command Packet Framing

All structured commands sent to Bulk OUT `0x02` use a `13 + N` byte envelope:

| Offset | Size | Field | Description |
| ---: | ---: | --- | --- |
| `0` | 1 | `STX` | Always `0x02` |
| `1` | 2 | `cmd_id` | 2-byte command identifier (see table below) |
| `3` | 1 | `reserve` | Always `0x00` |
| `4` | 4 | `length` | `len(payload)` as `uint32` little-endian |
| `8` | 4 | `crc` | `guide_crc32(payload)` as `uint32` little-endian |
| `12` | `N` | `payload` | Command payload bytes |
| `12+N` | 1 | `ETX` | Always `0x03` |

### CRC-32 Algorithm

- Reflected IEEE 802.3 polynomial **`0xEDB88320`**
- **Initial value = `0x00000000`** (not `0xFFFFFFFF`)
- **Final XOR = `0x00000000`** (not `0xFFFFFFFF`)

Because both `init` and `xorout` are `0`, a 4-byte zero payload (`00 00 00 00`) produces CRC `0x00000000`.

### Known Commands

| Operation | `cmd_id` | Payload | Exact wire bytes (when fixed) |
| --- | --- | --- | --- |
| Stop stream (`stopUsb`) | `02 00` | `00 00 00 00` | `02 02 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03` |
| Device probe (`sendDeviceType`) | *(raw)* | — | `ff 55 02 00 ee 20` (6 raw bytes, no envelope) |
| **Start live stream (`exportState`)** | **`3e 00`** | `00 00 00 00` | `02 3e 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03` |
| Trigger shutter (`CMD_SHUTTER`) | `15 00` | `02 00 00 00` | Envelope with `guide_crc32(02 00 00 00)` |
| Trigger NUC (`CMD_NUC`) | `15 00` | `03 00 00 00` | Envelope with `guide_crc32(03 00 00 00)` |
| Reset (`CMD_RESET`) | `13 00` | `00 00 00 00` | `02 13 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03` |
| Switch temp range (`SET_MEASURE_RANGE`) | `20 01` | `01 00 00 00` (Low) / `02 00 00 00` (High) | Envelope with `guide_crc32(payload)` |
| Export calibration (`export`) | `3b 00` | `uint32 LE` (`EnumITARange`: `1`=Low, `2`=High) | Response wrapped in 13-byte envelope (`[1]=0x3c` Low / `0x3d` High) |
| Export flat-field (`guogai`) | `5a 00` | `00 00 00 00` | Response wrapped in 13-byte envelope (`[1]=0x5b`) |

### Export transactions

Stop streaming and drain Bulk IN until it goes quiet before sending the device probe and
the export command. On the tested Windows/WinUSB ZC23A, the probe produced no reply during
a 50 ms read window. Low and High exports returned payloads of `748,558 B` and `885,758 B`,
respectively, and `guogai` returned `98,304 B` (one Y16 frame's worth of bytes). Each response
had a 13-byte envelope in addition to the payload, and its CRC field was zero.
The role of `guogai` and its payload size on other models still need verification.

Both Python export methods leave streaming stopped by default. Close any active frame
iterator before exporting. Use `restart_stream=True` to restart after a successful export,
and create a fresh iterator to resume reading frames.

## 3. Streaming & Frame Layout

After sending `exportState` (`3e 00`), read Bulk IN `0x82` continuously in chunks (default read size `7,680` bytes for `ZC23A` and `4,608` bytes for `ZC23C`).

Each frame is delimited by little-endian `uint16` markers:
- **Header start:** `0xBB66` followed immediately by `0xFFFF` → bytes **`66 BB FF FF`**
- **Frame end:** `0xCC77` → bytes **`77 CC`** at the final 2 bytes of the frame

### Per-Model Frame Geometry

| Model | IR (`W × H`) | Header | Y16 (`W×H×2`) | VIS | ParamLine | End | **Total frame** | Low cal pkg | High cal pkg |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `ZC23A` (ES2) | `256 × 192` | `64 B` | `98,304 B` | `0 B` | `1,470 B` | `2 B` | **`99,840 B`** | `748,558 B` | `885,758 B` |
| `ZC23B` (ES2+) | `256 × 192` | `64 B` | `98,304 B` | `720,000 B` | `1,342 B` | `2 B` | **`819,712 B`** | `748,558 B` | `885,758 B` |
| `ZC23C` (ES1) | `120 × 90` | `64 B` | `21,600 B` | `0 B` | `1,374 B` | `2 B` | **`23,040 B`** | `211,630 B` | `326,430 B` |

### Byte Order Within a Frame (`Y16_VIS_ParamLine`)

```text
[ Header (64 B) | Y16 (W*H*2 B, int16 LE) | VIS (vis_size B) | ParamLine (param_size B, int16 LE) | 0x77 0xCC ]
```
