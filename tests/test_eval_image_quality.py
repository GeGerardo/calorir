import base64
import csv
import json
import runpy
from pathlib import Path

import numpy as np
import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "eval_image_quality.py"
module = runpy.run_path(str(SCRIPT))
compare_stills = module["compare_stills"]
display_levels = module["display_levels"]
display_window = module["display_window"]
focusir_y16 = module["focusir_y16"]


def focusir_metadata(pixels: bytes) -> bytes:
    return json.dumps(
        {
            "alarm_param": {},
            "y16Data": base64.b64encode(pixels).decode("ascii"),
            "palette_param": {"palette_index": 0},
        }
    ).encode("utf-8")


def test_focusir_reads_signed_portrait_data_with_trailing_bytes():
    pixels = np.zeros((256, 192), dtype="<i2")
    pixels[0, :3] = [-32768, -1, 32767]
    actual, _ = focusir_y16(b"\xff\xd9" + focusir_metadata(pixels.tobytes()) + b"\x00\xff")
    assert actual.dtype == np.dtype("<i2")
    np.testing.assert_array_equal(actual, pixels)


@pytest.mark.parametrize(
    "data, error",
    [
        (b"no metadata", "metadata marker"),
        (b'{"alarm_param":{},"y16Data":"!"}', "Invalid FocusIR y16Data"),
        (focusir_metadata(b"\x00\x00"), "98,304 bytes"),
    ],
)
def test_focusir_rejects_missing_or_invalid_payload(data, error):
    with pytest.raises(ValueError, match=error):
        focusir_y16(data)


def test_linear_baseline_matches_rust_floor_and_truncation():
    narrow = np.array([-55, -50, -45], dtype=np.int16)
    assert display_window(narrow, 1) == (-82, -18)
    np.testing.assert_array_equal(display_levels(narrow, -82, -18), [107, 127, 147])
    wide = np.array([-550, -500, -450], dtype=np.int16)
    assert display_window(wide, 1) == (-549, -451)
    assert display_window(wide, 0) == (-550, -450)
    np.testing.assert_array_equal(display_levels(wide, -549, -451), [0, 127, 255])


@pytest.mark.parametrize("margin, expected", [(0.06, [15, 128, 240]), (0.08, [20, 128, 235])])
def test_rolloff_anchors_and_rounding(margin, expected):
    samples = np.arange(-32768, 32768, dtype=np.int32).astype(np.int16)
    levels = display_levels(samples, -32, 32, margin)
    assert np.all(levels[1:] >= levels[:-1])
    np.testing.assert_array_equal(levels[[0, -1]], [0, 255])
    np.testing.assert_array_equal(levels[32768 + np.array([-32, 0, 32])], expected)
    assert 0 < levels[32768 - 33] < expected[0] + 1
    assert expected[-1] <= levels[32768 + 33] < 255


def test_compare_stills_renders_jpeg_and_npy_without_local_captures(tmp_path):
    cv2 = pytest.importorskip("cv2", exc_type=ModuleNotFoundError)
    focusir = tmp_path / "focusir-jpg"
    calorir = tmp_path / "calorir-npy"
    focusir.mkdir()
    calorir.mkdir()
    pixels = np.tile(np.linspace(-300, 400, 192, dtype="<i2"), (256, 1))
    gray = display_levels(pixels, *display_window(pixels, 0))
    ok, jpeg = cv2.imencode(".jpg", gray)
    assert ok
    (focusir / "focus.jpg").write_bytes(jpeg.tobytes() + focusir_metadata(pixels.tobytes()))
    np.save(calorir / "calor.npy", np.rot90(pixels, -1))

    output = compare_stills(cv2, tmp_path)
    assert cv2.imread(str(output / "focus-ab.png")).shape == (541, 1920, 3)
    assert cv2.imread(str(output / "calor-ab.png")).shape == (541, 1536, 3)
    assert cv2.imread(str(output / "focus-luma.png")).shape == (320, 650, 3)
    assert cv2.imread(str(output / "scaling.png")).shape == (1594, 1728, 3)
    with (output / "metrics.csv").open(newline="", encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle))
    assert len(rows) == 8
    assert rows[0]["curve"] == "Linear p1-p99"
    assert rows[0]["low"] == rows[4]["low"]
    assert float(rows[0]["pct_at_or_below_2"]) > float(rows[2]["pct_at_or_below_2"])
