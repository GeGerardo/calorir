"""Record a full-rate ES2 Low-range Y16 sequence for local image-quality analysis."""

import argparse
import math
import re
import time
from pathlib import Path

import numpy as np

from mobir3 import FrameStreamParser, MobIR3Device
from mobir3.protocol import RANGE_INDUSTRY_LOW

CAPTURES = Path(__file__).resolve().parents[1] / "captures"
SETTLE_SECONDS = 2.5


def capture(duration: float, shutter_at: float | None) -> dict[str, np.ndarray]:
    samples = []
    timestamps = []
    ranges = []
    flags = []
    shutter_command = math.nan

    with MobIR3Device() as camera:
        # The device config alone can fall back to ZC23A for an unknown model.
        if not (camera.serial or "").upper().startswith("ZC23A"):
            raise RuntimeError("This sequence tool requires a MobIR 3.0 ES2 (ZC23A)")
        parser = FrameStreamParser(camera.config)
        stream = camera.iter_frames(parser=parser)
        next(stream)
        camera.set_measure_range(RANGE_INDUSTRY_LOW)
        settle_until = time.perf_counter() + SETTLE_SECONDS
        while True:
            frame = next(stream)
            if time.perf_counter() >= settle_until:
                break
        status = frame.telemetry
        if status is None or status.measure_range != RANGE_INDUSTRY_LOW or not status.is_live:
            raise RuntimeError("Camera did not report live Low-range frames after settling")

        initial_drops = parser.dropped_bytes
        initial_bad_ends = parser.bad_end_markers
        started = None
        for frame in stream:
            received = time.perf_counter()
            if started is None:
                started = received
            elapsed = received - started
            if elapsed >= duration:
                break
            samples.append(frame.y16)
            timestamps.append(elapsed)
            # Store decoded telemetry only. -1 means unavailable or unknown.
            status = frame.telemetry
            reported_range = status.measure_range if status is not None else None
            ranges.append(-1 if reported_range is None else reported_range)
            flags.append(-1 if status is None else status.shutter_flags)
            if shutter_at is not None and math.isnan(shutter_command) and elapsed >= shutter_at:
                shutter_command = time.perf_counter() - started
                camera.trigger_shutter()

        dropped_bytes = parser.dropped_bytes - initial_drops
        bad_end_markers = parser.bad_end_markers - initial_bad_ends

    if len(samples) < 2:
        raise RuntimeError("Fewer than two frames arrived during capture")
    shutter_captured = shutter_command < timestamps[-1]
    if shutter_at is not None and not shutter_captured:
        raise RuntimeError("No frames arrived after the scheduled shutter command")

    return {
        "model_code": np.asarray("ZC23A"),
        "y16": np.stack(samples).astype("<i2", copy=False),
        "timestamps": np.asarray(timestamps),
        "measure_range": np.asarray(ranges, dtype=np.int16),
        "shutter_flags": np.asarray(flags, dtype=np.int32),
        "shutter_command": np.asarray(shutter_command),
        "dropped_bytes": np.asarray(dropped_bytes),
        "bad_end_markers": np.asarray(bad_end_markers),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("filename", help="New .npz filename to create under captures/")
    parser.add_argument("--duration", type=float, default=12.0, help="Seconds to record (1 to 60)")
    parser.add_argument("--shutter-at", type=float, help="Trigger the shutter at this elapsed time")
    parser.add_argument("--warmup-seconds", type=float, help="Estimated seconds since power-on")
    parser.add_argument("--seconds-since-shutter", type=float, help="Estimated age of last shutter")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_-]*\.npz", args.filename):
        parser.error("use a .npz filename with letters, numbers, hyphens or underscores")
    if re.fullmatch(r"(?:con|prn|aux|nul|com[1-9]|lpt[1-9])\.npz", args.filename, re.IGNORECASE):
        parser.error("use a filename that is not a reserved Windows device name")
    if not 1 <= args.duration <= 60:
        parser.error("--duration must be between 1 and 60 seconds")
    if args.shutter_at is not None and not 0 < args.shutter_at < args.duration:
        parser.error("--shutter-at must be between 0 and the capture duration")
    for option, value in (
        ("--warmup-seconds", args.warmup_seconds),
        ("--seconds-since-shutter", args.seconds_since_shutter),
    ):
        if value is not None and (not math.isfinite(value) or value < 0):
            parser.error(f"{option} must be non-negative and finite")

    output = CAPTURES / args.filename
    if output.exists():
        parser.error(f"output already exists: {output}")
    try:
        CAPTURES.mkdir(exist_ok=True)
        file = output.open("xb")
        try:
            with file:
                arrays = capture(args.duration, args.shutter_at)
                arrays["warmup_seconds"] = np.asarray(
                    math.nan if args.warmup_seconds is None else args.warmup_seconds
                )
                arrays["seconds_since_shutter"] = np.asarray(
                    math.nan if args.seconds_since_shutter is None else args.seconds_since_shutter
                )
                np.savez_compressed(file, **arrays)
        except BaseException:
            output.unlink(missing_ok=True)
            raise
    except (OSError, RuntimeError) as error:
        parser.exit(1, f"Capture failed: {error}\n")

    timestamps = arrays["timestamps"]
    fps = (len(timestamps) - 1) / timestamps[-1]
    max_gap = np.diff(timestamps).max()
    print(f"Saved {len(timestamps)} frames to {output}")
    print(f"{fps:.2f} FPS, max gap {max_gap:.3f} s (includes any shutter transition)")
    print(f"Parser: {arrays['dropped_bytes']} dropped bytes, {arrays['bad_end_markers']} bad ends")


if __name__ == "__main__":
    main()
