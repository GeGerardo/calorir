"""Compare CalorIR display curves offline on local FocusIR and CalorIR stills."""

import argparse
import base64
import csv
import json
from pathlib import Path
from types import ModuleType

import numpy as np

CAPTURES = Path(__file__).resolve().parents[1] / "captures"
FOCUSIR_SHAPE = (256, 192)
CURVES = (
    ("Linear p1-p99", 0.0, 1),
    ("Linear min-max", 0.0, 0),
    ("Roll-off m=0.06", 0.06, 1),
    ("Roll-off m=0.08", 0.08, 1),
)


def focusir_y16(data: bytes) -> tuple[np.ndarray, dict]:
    offset = data.find(b'{"alarm_param"')
    if offset < 0:
        raise ValueError("FocusIR metadata marker not found")
    metadata, _ = json.JSONDecoder().raw_decode(data[offset:].decode("utf-8", errors="replace"))
    try:
        pixels = base64.b64decode(metadata["y16Data"], validate=True)
    except (KeyError, ValueError, TypeError) as error:
        raise ValueError("Invalid FocusIR y16Data") from error
    if len(pixels) != 2 * np.prod(FOCUSIR_SHAPE):
        raise ValueError("Expected 98,304 bytes of portrait ES2 Y16 data")
    return np.frombuffer(pixels, dtype="<i2").reshape(FOCUSIR_SHAPE), metadata


def display_window(y16: np.ndarray, percentile: int) -> tuple[float, float]:
    low, high = np.percentile(y16, (percentile, 100 - percentile))
    if high - low < 64:
        center = (low + high) / 2
        return center - 32, center + 32
    return low, high


def display_levels(y16: np.ndarray, low: float, high: float, margin: float = 0) -> np.ndarray:
    span = high - low
    if margin == 0:
        # Match mobir3-ffi's f32 stretch, 64-count special case, and truncation.
        if abs(span - 64) < 1e-10:
            centered = np.clip(y16.astype(np.float64) - (low + high) / 2, -32, 32)
            value = (centered / 64 + 0.5) * 255
        else:
            value = (y16.astype(np.float32) - np.float32(low)) * np.float32(255 / span)
        return np.clip(value, 0, 255).astype(np.uint8)

    t = (y16.astype(np.float64) - low) / span
    slope = 1 - 2 * margin
    # Use a symmetric rational tail outside the linear core, before quantization.
    excess = np.maximum(np.maximum(-t, t - 1), 0)
    tail = margin**2 / (margin + slope * excess)
    value = np.where(t < 0, tail, np.where(t > 1, 1 - tail, margin + slope * t))
    return np.floor(np.clip(value * 255 + 0.5, 0, 255)).astype(np.uint8)


def measure_levels(y16: np.ndarray, levels: np.ndarray) -> dict[str, float | int]:
    p1, p99 = np.percentile(y16, (1, 99))
    return {
        "pct_at_or_below_2": 100 * float(np.mean(levels <= 2)),
        "pct_at_or_above_253": 100 * float(np.mean(levels >= 253)),
        "distinct_shadow_levels": np.unique(levels[y16 <= p1]).size,
        "distinct_highlight_levels": np.unique(levels[y16 >= p99]).size,
    }


def focusir_luma_samples(
    cv2: ModuleType, y16: np.ndarray, image: np.ndarray, metadata: dict
) -> tuple[np.ndarray, np.ndarray]:
    height, width = y16.shape
    rows = ((np.arange(height) + 0.5) * image.shape[0] / height).astype(int)
    cols = ((np.arange(width) + 0.5) * image.shape[1] / width).astype(int)
    samples = image[np.ix_(rows, cols)]
    mask = np.zeros((height, width), dtype=bool)
    # Exclude the top HUD, right-hand scale, and visible marker neighborhoods.
    mask[45:-8, 5:160] = True
    for point in (
        {"x": width // 2, "y": height // 2},
        metadata.get("measure_param", {}).get("minPoint"),
        metadata.get("measure_param", {}).get("maxPoint"),
    ):
        if point is not None:
            x, y = point["x"], point["y"]
            mask[max(0, y - 7) : y + 8, max(0, x - 8) : x + 24] = False
    mask &= np.ptp(samples, axis=2) <= 4

    raw = y16.astype(np.float32)
    gradient = cv2.magnitude(cv2.Sobel(raw, -1, 1, 0), cv2.Sobel(raw, -1, 0, 1))
    if not np.any(mask):
        raise ValueError("No overlay-free grayscale samples for the FocusIR luma plot")
    mask &= gradient <= np.percentile(gradient[mask], 70)
    return y16[mask], cv2.cvtColor(samples, cv2.COLOR_BGR2GRAY)[mask]


def write_png(cv2: ModuleType, path: Path, image: np.ndarray) -> None:
    if not cv2.imwrite(str(path), image):
        raise OSError(f"Could not write {path}")


def label(cv2: ModuleType, image: np.ndarray, text: str, x: int, y: int) -> None:
    cv2.putText(image, text, (x, y), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (245, 245, 245), 1, cv2.LINE_AA)


def tile(cv2: ModuleType, image: np.ndarray, title: str) -> np.ndarray:
    header = np.full((29, image.shape[1], 3), 24, dtype=np.uint8)
    label(cv2, header, title, 8, 19)
    return np.vstack((header, image))


def luma_plot(cv2: ModuleType, y16: np.ndarray, image: np.ndarray, metadata: dict) -> np.ndarray:
    raw, luma = focusir_luma_samples(cv2, y16, image, metadata)
    low, high = int(y16.min()), int(y16.max())
    span = max(1, high - low)
    canvas = np.full((320, 650, 3), 24, dtype=np.uint8)

    def position(x: float, y: float) -> tuple[int, int]:
        return round(55 + (float(x) - low) / span * 560), round(265 - float(y) / 255 * 210)

    label(cv2, canvas, "FocusIR grayscale vs. CalorIR display levels", 55, 25)
    for level in (0, 64, 128, 192, 255):
        cv2.line(canvas, position(low, level), position(high, level), (60, 60, 60), 1)
        label(cv2, canvas, str(level), 14, position(low, level)[1] + 5)
    label(cv2, canvas, str(low), 55, 287)
    label(cv2, canvas, "Signed Y16", 290, 287)
    label(cv2, canvas, str(high), 580, 287)

    samples = np.unique(np.linspace(low, high, 560).round().astype(np.int16))
    colors = ((180, 180, 180), (230, 180, 80), (100, 210, 110), (100, 120, 250))
    for index, ((name, margin, percentile), color) in enumerate(zip(CURVES, colors, strict=True)):
        levels = display_levels(samples, *display_window(y16, percentile), margin)
        points = np.array(
            [position(x, y) for x, y in zip(samples, levels, strict=True)], dtype=np.int32
        )
        cv2.polylines(canvas, [points], False, color, 1, cv2.LINE_AA)
        x = 55 + index * 148
        cv2.line(canvas, (x, 307), (x + 10, 307), color, 2)
        label(cv2, canvas, name, x + 15, 312)

    # Plot measured bin medians without imposing a model or bridging empty bins.
    bins = np.minimum(((raw.astype(float) - low) / span * 64).astype(int), 63)
    for index in np.unique(bins):
        selected = bins == index
        if np.count_nonzero(selected) >= 10:
            point = position(np.median(raw[selected]), np.median(luma[selected]))
            cv2.circle(canvas, point, 3, (255, 255, 255), -1, cv2.LINE_AA)
    label(cv2, canvas, "White dots: FocusIR bin medians (lower-gradient pixels)", 55, 45)
    return canvas


def still_sheet(
    cv2: ModuleType, y16: np.ndarray, palette: int | None, reference: np.ndarray | None
) -> tuple[np.ndarray, list[dict]]:
    size = (y16.shape[1] * 2, y16.shape[0] * 2)
    tiles = []
    metrics = []
    for name, margin, percentile in CURVES:
        low, high = display_window(y16, percentile)
        levels = display_levels(y16, low, high, margin)
        color = (
            cv2.cvtColor(levels, cv2.COLOR_GRAY2BGR)
            if palette is None
            else cv2.applyColorMap(levels, palette)
        )
        tiles.append(tile(cv2, cv2.resize(color, size, interpolation=cv2.INTER_LINEAR), name))
        metrics.append(
            {
                "curve": name,
                "low": low,
                "high": high,
                "core_slope": 1 - 2 * margin,
                **measure_levels(y16, levels),
            }
        )
    if reference is not None:
        title = "FocusIR White-Hot" if palette is None else "FocusIR (different palette)"
        tiles.append(tile(cv2, cv2.resize(reference, size, interpolation=cv2.INTER_AREA), title))
    return np.hstack(tiles), metrics


def scaling_sheet(cv2: ModuleType, y16: np.ndarray) -> np.ndarray:
    levels = display_levels(y16, *display_window(y16, 1))
    size = (y16.shape[1] * 3, y16.shape[0] * 3)
    rows = []
    for name, palette in (("Jet", cv2.COLORMAP_JET), ("Turbo", cv2.COLORMAP_TURBO)):
        color = cv2.applyColorMap(levels, palette)
        rows.append(
            np.hstack(
                [
                    tile(
                        cv2,
                        cv2.resize(color, size, interpolation=cv2.INTER_LINEAR),
                        f"{name}: bilinear",
                    ),
                    tile(
                        cv2,
                        cv2.resize(color, size, interpolation=cv2.INTER_CUBIC),
                        f"{name}: bicubic after palette",
                    ),
                    tile(
                        cv2,
                        cv2.applyColorMap(
                            cv2.resize(levels, size, interpolation=cv2.INTER_CUBIC), palette
                        ),
                        f"{name}: bicubic before palette",
                    ),
                ]
            )
        )
    return np.vstack(rows)


def compare_stills(cv2: ModuleType, source: Path) -> Path:
    focusir = sorted((source / "focusir-jpg").glob("*.jpg"))
    calorir = sorted((source / "calorir-npy").glob("*.npy"))
    if not (focusir or calorir):
        raise ValueError(f"No stills in {source / 'focusir-jpg'} or {source / 'calorir-npy'}")
    output = source / "image-quality"
    if output.resolve().parent != source:
        raise ValueError("The image-quality output directory must be inside the capture set")
    output.mkdir(exist_ok=True)
    metrics = []
    widest_span = -1.0
    scaling_input = None
    for path in [*focusir, *calorir]:
        focus = path.suffix == ".jpg"
        reference = None
        palette = cv2.COLORMAP_INFERNO
        if focus:
            data = path.read_bytes()
            y16, metadata = focusir_y16(data)
            reference = cv2.imdecode(np.frombuffer(data, dtype=np.uint8), cv2.IMREAD_COLOR)
            if reference is None or reference.shape[0] * 192 != reference.shape[1] * 256:
                raise ValueError(f"Expected a portrait ES2 JPEG: {path.name}")
            if metadata.get("palette_param", {}).get("palette_index") == 0:
                palette = None
                write_png(
                    cv2, output / f"{path.stem}-luma.png", luma_plot(cv2, y16, reference, metadata)
                )
        else:
            raw = np.load(path, allow_pickle=False)
            if raw.shape != (192, 256) or raw.dtype != np.dtype("<i2"):
                raise ValueError(f"Expected a (192, 256) little-endian int16 array: {path.name}")
            y16 = np.rot90(raw)  # Match the Galaxy S10+ direct-mount orientation.
        sheet, rows = still_sheet(cv2, y16, palette, reference)
        write_png(cv2, output / f"{path.stem}-ab.png", sheet)
        metrics.extend({"still": path.name, **row} for row in rows)
        span = rows[0]["high"] - rows[0]["low"]
        if span > widest_span:
            widest_span, scaling_input = span, y16

    write_png(cv2, output / "scaling.png", scaling_sheet(cv2, scaling_input))
    with (output / "metrics.csv").open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(metrics[0]))
        writer.writeheader()
        writer.writerows(metrics)
    return output


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture_set", help="Local capture directory name under captures/")
    args = parser.parse_args()
    source = (CAPTURES / args.capture_set).resolve()
    if source.parent != CAPTURES.resolve():
        parser.error("choose a capture directory directly under captures/")
    try:
        import cv2
    except ImportError as error:
        parser.exit(1, f"OpenCV is required: run uv sync --locked --extra viewer ({error})\n")
    try:
        output = compare_stills(cv2, source)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Comparison failed: {error}\n")
    print(f"Wrote A/B sheets, luma plots, scaling comparison and metrics to {output}")


if __name__ == "__main__":
    main()
