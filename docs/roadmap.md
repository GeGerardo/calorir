# CalorIR roadmap

CalorIR is an open-source thermal camera viewer. The MobIR 3.0 ES2 is the
first camera tested with it. The viewer shows raw sensor counts today;
temperature readings in °C still need calibration.

## Done

- [x] Document the MobIR 3.0 [USB protocol](protocol.md) and publish a
  [scrubbed ES2 sample](../tests/fixtures/zc23a_shutter_range.npz).
- [x] Build the Python tools and Rust driver. Test the Rust probe with an ES2
  on Windows and macOS.
- [x] Get the live viewer working on Windows and the Galaxy S10+, with shutter
  and range controls, zoom, rotation, palettes, and reconnect.
- [x] Save PNG photos with matching raw frames on Windows and Android, and
  record MP4 video on Android.
- [x] Add a [raw sequence recorder](../scripts/capture_y16_sequence.py) for
  image-quality experiments.

## Next: improve image quality

- [x] Compare FocusIR and the current CalorIR rendering on the same raw stills.
- [x] Generate an [offline still comparison](#compare-still-rendering) of the
  current stretch, a linear min–max stretch, and two fixed roll-off strengths.
- [ ] Review the stills and, if a candidate wins, add it as an opt-in display
  mode. Preserve the baseline, raw Y16 files, marker readings, and contrast lock.
- [ ] Record four full-rate ES2 clips: static, uniform with a shutter event,
  high contrast, and motion. Measure noise and repeatable column stripes.
- [ ] Try steadier auto contrast if the clips show distracting flicker.
- [ ] If needed, test denoising, sharpening, and better scaling. Check for
  stripes and motion trails before keeping any change.
- [ ] Compare the results on the Galaxy S10+ while streaming and recording.
  Check frame rate, gaps, and skipped previews before changing the defaults.

## Make CalorIR easier to try

- [ ] Publish a Windows preview ZIP. Test it on a PC without development tools
  and verify how to install and restore the Interface 0 driver with Zadig.
- [ ] Publish an ARM64 Android preview. Keep `com.gegerardo.calorir` and choose
  a signing key before promising in-place upgrades.
- [ ] Test the ES2 viewer on Linux and macOS, and the Python capture tool on
  both. Invite [hardware reports](../README.md#help-test-a-camera).

## Add cameras and work with other projects

- [ ] Test the MobIR 3.0 ES1 and ES2+ on real hardware. Check frame parsing,
  controls, and reconnect. Verify the ES2+ visible feed before promising fusion.
- [ ] Try a camera from a different family. Use what we learn to design a
  shared camera interface, while keeping the MobIR driver model-specific.
- [ ] Revisit [LibreTherm](https://github.com/delphicchen/LibreTherm) later. Ask
  whether its maintainer wants MobIR 3.0 support, then explore reusing the driver
  or writing a LibreTherm driver from our protocol notes and scrubbed sample.
  Its MobIR 2S and 2T support is for a different camera family. Keep CalorIR
  independent under MPL-2.0 and check license compatibility before sharing code.

## Add temperature readings

- [ ] Start with the ES2 in Low range. Fit against two independently measured
  matte targets and check two temperatures left out of the fit. Repeat after
  the camera warms up and after a shutter cycle. Use FocusIR as a comparison.
- [ ] Time-box the factory calibration investigation. If a per-camera fit is
  the only method that passes, document the tested range and conditions.
- [ ] Verify on another unit before claiming general accuracy. Add °C readouts,
  temperature bands, and alarms once their intended use is validated.

## Explore later

- [ ] Compare approaches for desktop video recording.
- [ ] Explore phone-camera picture-in-picture and additional palettes.
- [ ] Check whether iOS can access the camera through an authorized accessory
  connection. Verify on hardware before promising iOS support.

## Compare still rendering

From the repository root, point the offline tool at a local directory under
`captures/`. It reads portrait ES2 FocusIR JPEGs from `focusir-jpg/` and native
ES2 signed Y16 `.npy` stills from `calorir-npy/`. Either input folder can be
omitted. For example:

```powershell
uv sync --locked --extra viewer
uv run --no-sync python scripts/eval_image_quality.py s10_20261221
```

The ignored `image-quality/` subdirectory holds same-pixel A/B sheets, luma
plots for White-Hot FocusIR stills, a Jet/Turbo scaling comparison, and
`metrics.csv`. CalorIR variants use the same palette within each sheet and
hold the 64-count contrast floor constant. The metrics count near-endpoint
palette indices (0–2 and 253–255) and distinct indices in the raw percentile
tails. The FocusIR JPEGs are visual references: their overlays, resampling,
and palette differences limit pixel-wise comparisons. Keep the inputs and
outputs local.

## Record the ES2 baseline

<details>
<summary>Capture commands and verification notes</summary>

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

</details>
