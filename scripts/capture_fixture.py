"""Capture a ZC23A shutter/range fixture from a connected camera."""

import argparse
import time
from collections.abc import Iterator
from pathlib import Path

import numpy as np

from mobir3 import Frame, MobIR3Device
from mobir3.protocol import RANGE_INDUSTRY_HIGH, RANGE_INDUSTRY_LOW

PARAM_SERIAL_OFFSET = 382


def sample_phase(frames: Iterator[Frame], started: float, count: int):
    # Keep the first frames at full rate, then sample the rest of the 2.5 s window
    # while continuing to read so the later samples aren't from a USB backlog.
    schedule = [0.0] * 8 + np.linspace(1.0, 2.5, count - 8).tolist()
    for offset in schedule:
        while True:
            frame = next(frames)
            received = time.monotonic()
            if received >= started + offset:
                yield frame, received
                break


def capture() -> dict[str, np.ndarray]:
    records = []
    with MobIR3Device() as cam:
        if cam.config.code != "ZC23A" or not cam.serial:
            raise RuntimeError(
                "Capture requires a ZC23A with a readable serial for the privacy check"
            )
        serial = cam.serial
        frames = cam.iter_frames()
        next(frames)
        start = time.monotonic()
        try:
            cam.set_measure_range(RANGE_INDUSTRY_LOW)
            settle_until = time.monotonic() + 2.5
            while time.monotonic() < settle_until:
                next(frames)

            phases = (
                ("low_baseline", None, 10),
                ("shutter_command", cam.trigger_shutter, 14),
                ("high_command", lambda: cam.set_measure_range(RANGE_INDUSTRY_HIGH), 14),
                ("low_command", lambda: cam.set_measure_range(RANGE_INDUSTRY_LOW), 12),
            )
            for event, command, count in phases:
                command_time = time.monotonic()
                if command is not None:
                    command()
                for frame, received in sample_phase(frames, command_time, count):
                    records.append((frame, received - start, event, command_time - start))
        finally:
            frames.close()
            cam.set_measure_range(RANGE_INDUSTRY_LOW)

    captured, timestamps, events, phase_starts = zip(*records, strict=True)
    arrays = {
        "model_code": np.asarray("ZC23A"),
        "headers": np.stack([np.frombuffer(frame.header, dtype=np.uint8) for frame in captured]),
        "y16": np.stack([frame.y16 for frame in captured]).astype("<i2", copy=False),
        "param_lines": np.stack([frame.param_line for frame in captured]).astype("<i2", copy=False),
        "timestamps": np.asarray(timestamps),
        "events": np.asarray(events),
        "phase_starts": np.asarray(phase_starts),
    }
    # This ZC23A embeds the ASCII serial at a fixed ParamLine offset. Zero only
    # matching bytes there so the adjacent fields stay at their original offsets.
    marker = serial.encode("ascii")
    raw_params = arrays["param_lines"].view(np.uint8)
    serial_fields = raw_params[:, PARAM_SERIAL_OFFSET : PARAM_SERIAL_OFFSET + len(marker)]
    matching = np.all(serial_fields == np.frombuffer(marker, dtype=np.uint8), axis=1)
    serial_fields[matching] = 0
    for encoding in ("ascii", "utf-16-le", "utf-16-be"):
        marker = serial.encode(encoding)
        if any(marker in array.tobytes() for array in arrays.values()):
            raise RuntimeError("Camera serial detected in the fixture; no file was written")
    return arrays


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New .npz file to write")
    args = parser.parse_args()
    if args.output.suffix != ".npz":
        parser.error("output must end in .npz")
    if args.output.exists():
        parser.error("output already exists")
    if not args.output.parent.is_dir():
        parser.error("output directory does not exist")

    arrays = capture()
    with args.output.open("xb") as output:
        np.savez_compressed(output, **arrays)
    print(
        f"Saved {len(arrays['headers'])} frames to {args.output} ({args.output.stat().st_size} B)"
    )


if __name__ == "__main__":
    main()
