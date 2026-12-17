"""Check a local Y16-to-Celsius fit with measured, held-out targets on a ZC23A."""

import argparse
import time
from contextlib import closing, suppress

import numpy as np
from usb.core import USBError

from mobir3 import MobIR3Device
from mobir3.protocol import RANGE_INDUSTRY_HIGH, RANGE_INDUSTRY_LOW

ROI = np.s_[80:112, 112:144]


def capture_counts(camera: MobIR3Device, range_id: int) -> tuple[float, float]:
    """Measure the median ROI count and log raw ParamLine[88] for drift comparisons."""
    counts = []
    sensor_words = []
    start = time.monotonic()
    with closing(camera.iter_frames()) as frames:
        for frame in frames:
            elapsed = time.monotonic() - start
            if elapsed > 10:
                raise TimeoutError("Could not sample 30 consecutive live frames in range")
            telemetry = frame.telemetry
            if telemetry is None or not telemetry.is_live or telemetry.measure_range != range_id:
                counts.clear()
                sensor_words.clear()
                continue
            if elapsed < 2:
                continue
            counts.append(float(np.median(frame.y16[ROI])))
            sensor_words.append(int(frame.param_line[88]))
            if len(counts) == 30:
                break
        else:
            raise RuntimeError("Frame stream ended before the sample was ready")
    camera.stop_stream()
    return float(np.median(counts)), float(np.median(sensor_words))


def collect(
    camera: MobIR3Device,
    range_id: int,
    label: str,
    *,
    bounds: tuple[float, float] | None = None,
    exclude_c: float | None = None,
) -> tuple[float, float]:
    while True:
        value = input(f"{label}: center the target and enter its measured temperature (°C): ")
        try:
            reference_c = float(value)
        except ValueError:
            print("Enter a numerical temperature.")
            continue
        if not np.isfinite(reference_c):
            print("Enter a finite temperature.")
            continue
        if bounds is not None and not bounds[0] < reference_c < bounds[1]:
            print(f"Enter a temperature strictly between {bounds[0]:g} and {bounds[1]:g} °C.")
            continue
        if reference_c == exclude_c:
            print(f"Enter a different temperature from {reference_c:g} °C.")
            continue
        break

    counts, sensor_word = capture_counts(camera, range_id)
    print(f"  {reference_c:.2f} °C, Y16 median {counts:.1f}, ParamLine[88] {sensor_word:.1f}")
    return counts, reference_c


def validate(
    calibration: list[tuple[float, float]], holdout: list[tuple[float, float]]
) -> bool:
    """Check a two-point local linear fit without extrapolating beyond either reference."""
    (low_counts, low_c), (high_counts, high_c) = sorted(calibration)
    if low_counts == high_counts or low_c == high_c:
        raise ValueError("Calibration needs two distinct temperatures and Y16 counts")

    passed = True
    c_min, c_max = sorted((low_c, high_c))
    for counts, reference_c in holdout:
        if not (low_counts < counts < high_counts and c_min < reference_c < c_max):
            print(f"  {reference_c:.2f} °C: outside the interior of the fitted interval")
            passed = False
            continue
        fraction = (counts - low_counts) / (high_counts - low_counts)
        predicted_c = low_c + fraction * (high_c - low_c)
        error = predicted_c - reference_c
        tolerance = max(2.0, 0.02 * abs(reference_c))
        within_tolerance = abs(error) <= tolerance
        passed &= within_tolerance
        result = "PASS" if within_tolerance else "FAIL"
        print(
            f"  {reference_c:.2f} °C reference, {predicted_c:.2f} °C predicted, "
            f"error {error:+.2f} °C (limit ±{tolerance:.2f} °C): {result}"
        )
    return passed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--range", choices=("low", "high"), required=True)
    args = parser.parse_args()
    range_id = RANGE_INDUSTRY_LOW if args.range == "low" else RANGE_INDUSTRY_HIGH
    print("Use a warmed-up camera and a matte, high-emissivity target filling the center ROI.")
    print("Prepare two calibration endpoints and two distinct temperatures between them.")

    with MobIR3Device() as camera:
        if camera.config.code != "ZC23A":
            parser.error("The spike requires a ZC23A camera")
        try:
            camera.set_measure_range(range_id)
            first = collect(camera, range_id, "Calibration endpoint 1")
            second = collect(camera, range_id, "Calibration endpoint 2", exclude_c=first[1])
            if first[0] == second[0]:
                parser.error("The calibration endpoints have the same Y16 count")

            bounds = (min(first[1], second[1]), max(first[1], second[1]))
            target1 = collect(camera, range_id, "Held-out target 1", bounds=bounds)
            target2 = collect(
                camera, range_id, "Held-out target 2", bounds=bounds, exclude_c=target1[1]
            )
        except BaseException:
            with suppress(USBError):
                camera.set_measure_range(RANGE_INDUSTRY_LOW)
            raise
        else:
            camera.set_measure_range(RANGE_INDUSTRY_LOW)

    return 0 if validate([first, second], [target1, target2]) else 1


if __name__ == "__main__":
    raise SystemExit(main())
