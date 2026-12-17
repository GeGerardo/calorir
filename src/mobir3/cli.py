"""Command-line tools: mobir3-probe and mobir3-view."""

from __future__ import annotations

import argparse
import sys
import time
from collections.abc import Sequence
from pathlib import Path
from types import ModuleType

import numpy as np

from .device import MobIR3Device
from .protocol import (
    MODELS,
    RANGE_INDUSTRY_HIGH,
    RANGE_INDUSTRY_LOW,
    Frame,
)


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


def _render_y16(
    cv2: ModuleType, y16: np.ndarray, colormap: int | None, scale: int = 3
) -> np.ndarray:
    """Normalize 16-bit raw thermal data to an 8-bit BGR image using 1st-99th percentile stretch."""
    lo, hi = np.percentile(y16, (1, 99))
    if hi <= lo:
        hi = lo + 1
    norm = np.clip((y16.astype(np.float32) - lo) * (255.0 / (hi - lo)), 0, 255).astype(np.uint8)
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


def view_main(argv: Sequence[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description="Live OpenCV viewer for Guide MobIR 3.0.")
    parser.add_argument("--model", choices=sorted(MODELS.keys()), help="Override detected model")
    parser.add_argument("--scale", type=int, default=3, help="Display scale factor (default: 3)")
    parser.add_argument("--interface", type=int, default=0, help="USB interface (default: 0)")
    parser.add_argument("--alt", type=int, default=0, help="Alternate setting (default: 0)")
    parser.add_argument(
        "--ep-out", type=lambda x: int(x, 0), default=0x02, help="Bulk OUT endpoint"
    )
    parser.add_argument("--ep-in", type=lambda x: int(x, 0), default=0x82, help="Bulk IN endpoint")
    args = parser.parse_args(argv)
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

    try:
        with MobIR3Device(
            interface=args.interface,
            alt_setting=args.alt,
            ep_out=args.ep_out,
            ep_in=args.ep_in,
            model_override=args.model,
        ) as cam:
            print(
                f"Streaming {cam.config.product_name} ({cam.config.code}, "
                f"{cam.config.ir_width}x{cam.config.ir_height}). "
                "Keys: [c] colormap, [s] shutter, [n] NUC, [l/h] low/high range, "
                "[w] save, [q] quit."
            )
            frame_count = 0
            t_fps = time.monotonic()
            fps = 0.0

            for frame in cam.iter_frames(discard_initial=True):
                frame_count += 1
                now = time.monotonic()
                if now - t_fps >= 1.0:
                    fps = frame_count / (now - t_fps)
                    frame_count = 0
                    t_fps = now

                cmap_name, cmap_val = colormaps[cmap_idx]
                img = _render_y16(cv2, frame.y16, cmap_val, scale=args.scale)
                cv2.putText(
                    img,
                    f"{cam.config.code} | {fps:.1f} FPS | {cmap_name} | "
                    f"Y16 [{int(frame.y16.min())}..{int(frame.y16.max())}]",
                    (10, 24),
                    cv2.FONT_HERSHEY_SIMPLEX,
                    0.6,
                    (255, 255, 255),
                    2,
                    cv2.LINE_AA,
                )
                cv2.imshow(win_name, img)

                key = cv2.waitKey(1) & 0xFF
                if key in (ord("q"), 27):
                    break
                elif key == ord("c"):
                    cmap_idx = (cmap_idx + 1) % len(colormaps)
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
                    np.save(f"mobir3_{ts}.npy", frame.y16)
                    _write_png(cv2, Path(f"mobir3_{ts}.png"), img)
                    print(f"Saved mobir3_{ts}.npy and mobir3_{ts}.png")
    except KeyboardInterrupt:
        pass
    except Exception as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
    finally:
        cv2.destroyAllWindows()
