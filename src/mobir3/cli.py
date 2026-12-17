"""Command-line tools: mobir3-probe and mobir3-view."""

from __future__ import annotations

import argparse
import math
import sys
import time
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from types import ModuleType

import numpy as np

from .device import MobIR3Device
from .protocol import (
    MODELS,
    RANGE_INDUSTRY_HIGH,
    RANGE_INDUSTRY_LOW,
    Frame,
    FrameStreamParser,
)

DEFAULT_MIN_SPAN = 64


def _require_cv2() -> ModuleType:
    try:
        import cv2
    except ImportError as exc:
        if isinstance(exc, ModuleNotFoundError) and exc.name == "cv2":
            raise SystemExit(
                'ERROR: OpenCV is required. Install it with `uv sync --extra viewer` '
                'or `pip install "mobir3-usb[viewer]"`.'
            ) from exc
        raise SystemExit(f"ERROR: Could not load OpenCV: {exc}") from exc
    return cv2


def _normalize_y16(y16: np.ndarray, *, min_span: float = 0) -> np.ndarray:
    """Stretch the 1st–99th percentiles, optionally limiting display gain."""
    lo, hi = np.percentile(y16, (1, 99))
    if hi - lo < min_span:
        midpoint = (lo + hi) / 2
        centered = np.clip(y16 - midpoint, -min_span / 2, min_span / 2)
        return ((centered / min_span + 0.5) * 255).astype(np.uint8)
    if hi <= lo:
        hi = lo + 1
    return np.clip((y16.astype(np.float32) - lo) * (255.0 / (hi - lo)), 0, 255).astype(np.uint8)


def _render_y16(
    cv2: ModuleType, y16: np.ndarray, colormap: int | None, scale: int = 3, *, min_span: float = 0
) -> np.ndarray:
    norm = _normalize_y16(y16, min_span=min_span)
    if colormap is None:
        img = cv2.cvtColor(norm, cv2.COLOR_GRAY2BGR)
    else:
        img = cv2.applyColorMap(norm, colormap)
    if scale > 1:
        img = cv2.resize(
            img,
            (y16.shape[1] * scale, y16.shape[0] * scale),
            interpolation=cv2.INTER_CUBIC,
        )
    return img


def _write_png(cv2: ModuleType, path: Path, image: np.ndarray) -> None:
    if not cv2.imwrite(str(path), image):
        raise OSError(f"Could not save PNG to {path}")


def probe_main(argv: Sequence[str] | None = None) -> None:
    parser = argparse.ArgumentParser(
        description="Probe MobIR 3.0 USB connection and capture 1 frame."
    )
    parser.add_argument("--model", choices=sorted(MODELS.keys()), help="Override detected model")
    parser.add_argument("--interface", type=int, default=0, help="USB interface (default: 0)")
    parser.add_argument("--alt", type=int, default=0, help="Alternate setting (default: 0)")
    parser.add_argument(
        "--ep-out", type=lambda x: int(x, 0), default=0x02, help="Bulk OUT endpoint"
    )
    parser.add_argument("--ep-in", type=lambda x: int(x, 0), default=0x82, help="Bulk IN endpoint")
    parser.add_argument("--save", type=Path, help="Optional PNG path to save the captured frame")
    args = parser.parse_args(argv)
    cv2 = _require_cv2() if args.save else None

    try:
        with MobIR3Device(
            interface=args.interface,
            alt_setting=args.alt,
            ep_out=args.ep_out,
            ep_in=args.ep_in,
            model_override=args.model,
        ) as cam:
            print(f"Connected: {cam.config.product_name} ({cam.config.code})")
            print(f"Serial:    {cam.serial or '(unavailable)'}")
            print(f"IR size:   {cam.config.ir_width}x{cam.config.ir_height}")
            print(f"Frame len: {cam.config.frame_size} bytes")
            print("Starting stream and waiting for first valid frame...")

            t0 = time.monotonic()
            frame: Frame = next(cam.iter_frames(discard_initial=False))
            dt = time.monotonic() - t0
            print(
                f"Captured frame in {dt:.2f}s | header={frame.header[:8].hex(' ')} | "
                f"Y16 min={int(frame.y16.min())} max={int(frame.y16.max())} "
                f"mean={float(frame.y16.mean()):.1f}"
            )
            if cv2 is not None:
                img = _render_y16(cv2, frame.y16, cv2.COLORMAP_INFERNO, scale=3)
                _write_png(cv2, args.save, img)
                print(f"Saved preview to {args.save}")
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)


def _format_stream_stats(
    parser: FrameStreamParser,
    initial: tuple[int, int] | None,
    frames: int,
    duration: float,
    max_gap: float,
    failure_gap: float | None,
) -> str:
    fps = (frames - 1) / duration if frames >= 2 and duration > 0 else 0.0
    counters = []
    totals = (parser.dropped_bytes, parser.bad_end_markers)
    for index, name in enumerate(("dropped_bytes", "bad_end_markers")):
        total = totals[index]
        counter = f"{name}={total}"
        if initial is not None:
            counter += f" (init={initial[index]}, stream={total - initial[index]})"
        counters.append(counter)
    trailing = "" if failure_gap is None else f" | since_last_frame={failure_gap:.3f}s"
    return (
        f"Stream stats: {frames} frames | span={duration:.2f}s | {fps:.1f} FPS | "
        f"max_gap={max_gap:.3f}s{trailing} | {' | '.join(counters)}"
    )


@dataclass(frozen=True)
class _DisplayFrame:
    frame: Frame
    shutter_flags: int = 0
    stuck: bool = False


class _FreezeMask:
    def __init__(self, timeout_s: float = 5.0) -> None:
        self._timeout_s = timeout_s
        self._last_live: Frame | None = None
        self._started_at: float | None = None

    def select(self, frame: Frame, now: float) -> _DisplayFrame:
        telemetry = frame.telemetry
        if telemetry is None:
            return _DisplayFrame(frame)
        if telemetry.is_live:
            self._last_live = frame
            self._started_at = None
            return _DisplayFrame(frame)

        if self._started_at is None:
            self._started_at = now
        if now - self._started_at >= self._timeout_s:
            return _DisplayFrame(frame, telemetry.shutter_flags, stuck=True)
        return _DisplayFrame(self._last_live or frame, telemetry.shutter_flags)


def _draw_viewer_hud(cv2: ModuleType, img: np.ndarray, lines: tuple[str, str]) -> None:
    font = cv2.FONT_HERSHEY_SIMPLEX
    compact = img.shape[1] < 192
    scale, margin, step, outline = (0.4, 2, 16, 2) if compact else (0.6, 8, 21, 3)
    available = img.shape[1] - 2 * margin
    rows = []
    for line in lines:
        row = ""
        for field in line.split(" | "):
            candidate = f"{row} | {field}" if row else field
            (width, _), _ = cv2.getTextSize(candidate, font, scale, 1)
            if row and width > available:
                rows.append(row)
                candidate = field
            row = candidate
        rows.append(row)

    for index, row in enumerate(rows, start=1):
        origin = (margin, index * step)
        cv2.putText(img, row, origin, font, scale, (0, 0, 0), outline, cv2.LINE_AA)
        cv2.putText(img, row, origin, font, scale, (255, 255, 255), 1, cv2.LINE_AA)


def view_main(argv: Sequence[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description="Live OpenCV viewer for Guide MobIR 3.0.")
    parser.add_argument("--model", choices=sorted(MODELS.keys()), help="Override detected model")
    parser.add_argument("--scale", type=int, default=3, help="Display scale factor (default: 3)")
    parser.add_argument(
        "--min-span",
        type=float,
        default=DEFAULT_MIN_SPAN,
        help=f"Minimum contrast span in raw counts (default: {DEFAULT_MIN_SPAN}; 0 disables)",
    )
    parser.add_argument("--interface", type=int, default=0, help="USB interface (default: 0)")
    parser.add_argument("--alt", type=int, default=0, help="Alternate setting (default: 0)")
    parser.add_argument(
        "--ep-out", type=lambda x: int(x, 0), default=0x02, help="Bulk OUT endpoint"
    )
    parser.add_argument("--ep-in", type=lambda x: int(x, 0), default=0x82, help="Bulk IN endpoint")
    args = parser.parse_args(argv)
    if not math.isfinite(args.min_span) or args.min_span < 0:
        parser.error("--min-span must be finite and non-negative")
    min_span = args.min_span
    enabled_span = min_span or DEFAULT_MIN_SPAN
    cv2 = _require_cv2()

    colormaps = [
        ("INFERNO", cv2.COLORMAP_INFERNO),
        ("HOT", cv2.COLORMAP_HOT),
        ("JET", cv2.COLORMAP_JET),
        ("TURBO", cv2.COLORMAP_TURBO),
        ("GRAY", None),
    ]
    cmap_idx = 0
    win_name = "MobIR 3.0 Live Thermal"
    stream_parser = None
    initial_sync = None
    total_frames = 0
    first_frame_at = last_frame_at = max_gap = 0.0
    failure_gap = None

    try:
        with MobIR3Device(
            interface=args.interface,
            alt_setting=args.alt,
            ep_out=args.ep_out,
            ep_in=args.ep_in,
            model_override=args.model,
        ) as cam:
            stream_parser = FrameStreamParser(cam.config)
            print(
                f"Streaming {cam.config.product_name} ({cam.config.code}, "
                f"{cam.config.ir_width}x{cam.config.ir_height}). "
                "Keys: [c] colormap, [s] shutter, [n] NUC, [l/h] low/high range, "
                "[m] min contrast span, [w] save, [q] quit."
            )
            frame_count = 0
            t_fps = time.monotonic()
            fps = 0.0
            freeze_mask = _FreezeMask()
            warned_stuck = False

            for frame in cam.iter_frames(discard_initial=True, parser=stream_parser):
                frame_count += 1
                now = time.monotonic()
                if total_frames == 0:
                    initial_sync = (stream_parser.dropped_bytes, stream_parser.bad_end_markers)
                    first_frame_at = now
                else:
                    max_gap = max(max_gap, now - last_frame_at)
                total_frames += 1
                last_frame_at = now
                if now - t_fps >= 1.0:
                    fps = frame_count / (now - t_fps)
                    frame_count = 0
                    t_fps = now

                display = freeze_mask.select(frame, now)
                if display.stuck and not warned_stuck:
                    print(
                        f"WARNING: shutter status stuck at 0x{display.shutter_flags:04x}; "
                        "showing incoming frames",
                        file=sys.stderr,
                    )
                    warned_stuck = True
                elif frame.telemetry is not None and frame.telemetry.is_live:
                    warned_stuck = False

                y16 = display.frame.y16
                telemetry = display.frame.telemetry
                range_name = {RANGE_INDUSTRY_LOW: "Low", RANGE_INDUSTRY_HIGH: "High"}.get(
                    telemetry.measure_range if telemetry else None
                )
                range_label = f" | {range_name}" if range_name else ""
                status = ""
                if display.stuck:
                    status = f" | [STUCK 0x{display.shutter_flags:04x}]"
                elif display.shutter_flags:
                    status = " | [SHUTTER]"
                span_label = f"Span>={min_span:.4g}" if min_span else "Span=auto"

                cmap_name, cmap_val = colormaps[cmap_idx]
                img = _render_y16(cv2, y16, cmap_val, scale=args.scale, min_span=min_span)
                _draw_viewer_hud(
                    cv2,
                    img,
                    (
                        f"{cam.config.code}{range_label} | {fps:.1f} FPS | {cmap_name}{status}",
                        f"Y16 [{int(y16.min())}..{int(y16.max())}] | {span_label}",
                    ),
                )
                cv2.imshow(win_name, img)

                key = cv2.waitKey(1) & 0xFF
                if key in (ord("q"), 27):
                    break
                elif key == ord("c"):
                    cmap_idx = (cmap_idx + 1) % len(colormaps)
                elif key == ord("m"):
                    min_span = 0 if min_span else enabled_span
                    span_label = f"{min_span:g} counts" if min_span else "off"
                    print(f"Minimum contrast span: {span_label}")
                elif key == ord("s"):
                    cam.trigger_shutter()
                    print("Triggered shutter")
                elif key == ord("n"):
                    cam.trigger_nuc()
                    print("Triggered NUC")
                elif key == ord("l"):
                    cam.set_measure_range(RANGE_INDUSTRY_LOW)
                    print("Switched to Low range")
                elif key == ord("h"):
                    cam.set_measure_range(RANGE_INDUSTRY_HIGH)
                    print("Switched to High range")
                elif key == ord("w"):
                    ts = time.strftime("%Y%m%d_%H%M%S")
                    np.save(f"mobir3_{ts}.npy", y16)
                    _write_png(cv2, Path(f"mobir3_{ts}.png"), img)
                    print(f"Saved mobir3_{ts}.npy and mobir3_{ts}.png")
    except KeyboardInterrupt:
        pass
    except Exception as exc:
        if total_frames:
            failure_gap = time.monotonic() - last_frame_at
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
    finally:
        if stream_parser is not None:
            print(
                _format_stream_stats(
                    stream_parser,
                    initial_sync,
                    total_frames,
                    last_frame_at - first_frame_at,
                    max_gap,
                    failure_gap,
                )
            )
        cv2.destroyAllWindows()
