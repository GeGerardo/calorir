"""Regenerate the Flutter prototype's RGBA palettes from OpenCV."""

from pathlib import Path

import cv2
import numpy as np


def main() -> None:
    ramp = np.arange(256, dtype=np.uint8).reshape(-1, 1)
    palettes = (cv2.COLORMAP_INFERNO, cv2.COLORMAP_HOT, cv2.COLORMAP_JET, cv2.COLORMAP_TURBO)
    tables = [
        cv2.cvtColor(cv2.applyColorMap(ramp, palette), cv2.COLOR_BGR2RGBA).tobytes()
        for palette in palettes
    ]
    directory = Path(__file__).resolve().parents[1] / "rust/crates/mobir3-ffi/src"
    (directory / "palettes.rgba").write_bytes(b"".join(tables))


if __name__ == "__main__":
    main()
