"""Exercise the reference-check script without a camera or physical targets."""

import runpy
from pathlib import Path
from unittest.mock import MagicMock, Mock

import pytest
from usb.core import USBError

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "spike_radiometry.py"


@pytest.fixture(scope="module")
def spike():
    return runpy.run_path(str(SCRIPT))["main"].__globals__


@pytest.mark.parametrize(
    ("calibration", "target", "expected"),
    [
        ([(0, 0), (100, 100)], (52, 50), True),
        ([(0, 0), (100, 100)], (53, 50), False),
        ([(0, 0), (100, 100)], (100, 99), False),
        ([(0, 200), (100, 100)], (53, 150), True),
    ],
)
def test_validate_holdout(spike, calibration, target, expected):
    assert spike["validate"](calibration, [target]) is expected


def test_collect_reprompts_before_capturing(spike, monkeypatch):
    answers = iter(["10", "20", "30"])
    monkeypatch.setattr("builtins.input", lambda prompt: next(answers))
    capture = Mock(return_value=(15, 3200))
    monkeypatch.setitem(spike, "capture_counts", capture)

    camera = Mock()
    assert spike["collect"](camera, 1, "Held-out target 2", bounds=(15, 35), exclude_c=20) == (
        15, 30
    )
    capture.assert_called_once_with(camera, 1)


def test_main_keeps_capture_error_if_restoring_low_fails(spike, monkeypatch):
    monkeypatch.setattr("sys.argv", [str(SCRIPT), "--range", "high"])
    with_camera = MagicMock()
    camera = with_camera.return_value.__enter__.return_value
    camera.config.code = "ZC23A"
    camera.set_measure_range.side_effect = [None, USBError("range restore failed")]
    monkeypatch.setitem(spike, "MobIR3Device", with_camera)
    monkeypatch.setitem(spike, "collect", Mock(side_effect=USBError("capture disconnected")))

    with pytest.raises(USBError, match="capture disconnected"):
        spike["main"]()
    assert camera.set_measure_range.call_count == 2
