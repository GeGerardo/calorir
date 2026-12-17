# MobIR 3.0 ES2 and ES2+ specifications

Source: [Guide Sensmart product comparison for ES2 and ES2+](https://www.guideir.com/product_comparison.html?ids=6867%2C6869), accessed 2026-12-17. These are manufacturer specifications for the camera and its FocusIR software. See the [USB protocol](protocol.md) for wire formats and the [README](../README.md) for what this project has verified on hardware.

## Model differences

| Specification | MobIR ES2 | MobIR ES2+ |
| --- | --- | --- |
| Guide product ID / USB model code | `6867` / `ZC23A` | `6869` / `ZC23B` |
| Built-in visible-light camera | None | 800 × 600 |
| FocusIR image modes | IR; picture-in-picture (PIP) using the smartphone camera | IR, visible-light (VIS), fusion (MIF), and PIP |
| Published power consumption | 400 mW | 620 mW |
| Weight | 31 g | 32 g |

## Shared specifications

| Specification | Both models |
| --- | --- |
| Detector | Uncooled VOx, 7.5–14 µm spectral band |
| Native thermal resolution | 256 × 192, 12 µm pixel pitch |
| Advertised super-resolution | Real-time reconstruction up to 512 × 384 (processed output) |
| Imaging platform | ApexVision S1: ApexCore S1 detector, Nexus 1.0 platform, SharpIR 2.0 processing |
| Thermal sensitivity (NETD) | ≤15 mK at 30 °C |
| Image frequency | 30 Hz |
| Optics | Fixed focus, 3.2 mm focal length, 56° × 42° field of view, 3.82 mrad IFOV |
| Minimum focus distance / distance-to-spot ratio | 0.3 m / 262:1 |
| Temperature ranges | −20 to 150 °C and 0 to 550 °C, with automatic range switching advertised |
| Published measurement accuracy | ±2 °C or ±2%, whichever is greater |
| Measurement and display tools | Spot, line, and area measurements; alarms; 12 preset palettes and custom palettes |
| Capture and updates | Photos, video, and OTA updates |
| Connection and power | Male USB-C; battery-free, powered by the host smartphone |
| Environmental rating | −20 to 50 °C operating temperature, IP54, 2 m drop test |
| Dimensions | 58 × 24 × 17.6 mm |
| Vendor software | FocusIR for iOS and Android |
| Optional accessories | USB-C-to-Lightning adapter, 15× magnetic macro lens, magnetic mounting kit |

## Project follow-ups

- **Radiometry and range:** Decode the active range and shutter freeze flag from frame telemetry. Verify temperatures against references in both ranges before adding automatic range switching, spot/line/area measurements, or temperature alarms. The advertised accuracy is a comparison point, not a result this driver has measured. NETD describes sensitivity, not absolute accuracy.
- **Viewer quality and capture:** Test a minimum auto-contrast span on uniform scenes, where the current stretch makes faint column striping more visible. Verify `guogai` before using it for correction. Measure sustained capture and rendering throughput against the published 30 Hz rate; consider custom palettes and video capture. Treat any 512 × 384 reconstruction as a display feature and preserve the original Y16 samples.
- **ES2+ visible-light modes:** Validate the 800 × 600 VIS stream on an actual `ZC23B`, then check timing and alignment with IR before implementing fusion or PIP. Any ES2 PIP implementation would need a separate visible-light source.
