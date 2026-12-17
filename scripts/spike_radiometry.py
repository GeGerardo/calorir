"""Check a local Y16-to-Celsius fit with measured, held-out targets on a ZC23A."""

import argparse
import time

import numpy as np

from mobir3 import MobIR3Device
from mobir3.protocol import RANGE_INDUSTRY_HIGH, RANGE_INDUSTRY_LOW

ROI = np.s_[80:112, 112:144]


def capture_counts(camera: MobIR3Device, range_id: int) -> tuple[float, float]:
    """Measure the median ROI count and log raw ParamLine[88] for drift comparisons."""
    frames = camera.iter_frames()
    counts = []
    sensor_words = []
    start = time.monotonic()
    try:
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
                return float(np.median(counts)), float(np.median(sensor_words))
    finally:
        frames.close()
        camera.stop_stream()
    raise RuntimeError("Frame stream ended before the sample was ready")


def collect(camera: MobIR3Device, range_id: int, label: str) -> tuple[float, float]:
    while True:
        value = input(f"{label}: center the target and enter its measured temperature (°C): ")
        try:
            reference_c = float(value)
        except ValueError:
            print("Enter a numerical temperature.")
            continue
        if np.isfinite(reference_c):
            break
        print("Enter a finite temperature.")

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
            calibration = [collect(camera, range_id, f"Calibration endpoint {i}") for i in (1, 2)]
            holdout = [collect(camera, range_id, f"Held-out target {i}") for i in (1, 2)]
        finally:
            camera.set_measure_range(RANGE_INDUSTRY_LOW)

    if len({temperature for _, temperature in holdout}) != len(holdout):
        parser.error("Held-out target temperatures must be distinct")
    return 0 if validate(calibration, holdout) else 1


if __name__ == "__main__":
    raise SystemExit(main())
