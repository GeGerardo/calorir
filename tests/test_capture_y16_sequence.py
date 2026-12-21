import runpy
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import Mock

import numpy as np
import pytest

from mobir3 import MODELS, Frame, Telemetry
from mobir3.protocol import RANGE_INDUSTRY_LOW

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "capture_y16_sequence.py"


def test_cli_records_all_frames_and_only_decoded_telemetry(tmp_path, monkeypatch):
    main = runpy.run_path(str(SCRIPT))["main"]

    def sample(count, shutter_flags):
        return Frame(
            header=b"private header",
            y16=np.array([[count]], dtype="<i2"),
            vis=b"",
            param_line=np.frombuffer(b"private serial", dtype="<i2"),
            telemetry=Telemetry(RANGE_INDUSTRY_LOW, shutter_flags),
        )

    baseline = sample(-400, 0)
    camera = Mock(config=MODELS["ZC23A"], serial="ZC23A_TEST")
    camera.iter_frames.return_value = iter(
        [baseline, baseline, sample(-42, 0), sample(-41, 0), sample(-40, 5), baseline]
    )
    clock = iter([0.0, 2.5, 3.0, 3.5, 3.51, 3.6, 4.0])
    monkeypatch.setitem(main.__globals__, "CAPTURES", tmp_path / "captures")
    monkeypatch.setitem(main.__globals__, "MobIR3Device", lambda: nullcontext(camera))
    monkeypatch.setitem(main.__globals__, "time", Mock(monotonic=lambda: next(clock)))
    monkeypatch.setattr(
        "sys.argv",
        [
            str(SCRIPT),
            "test.npz",
            "--duration",
            "1",
            "--shutter-at",
            "0.5",
            "--warmup-seconds",
            "60",
        ],
    )

    main()

    camera.set_measure_range.assert_called_once_with(RANGE_INDUSTRY_LOW)
    camera.trigger_shutter.assert_called_once_with()
    output = tmp_path / "captures" / "test.npz"
    with np.load(output, allow_pickle=False) as run:
        assert set(run.files) == {
            "model_code",
            "y16",
            "timestamps",
            "measure_range",
            "shutter_flags",
            "shutter_command",
            "dropped_bytes",
            "bad_end_markers",
            "warmup_seconds",
            "seconds_since_shutter",
        }
        assert run["y16"].dtype == np.dtype("<i2")
        np.testing.assert_array_equal(run["y16"][:, 0, 0], [-42, -41, -40])
        np.testing.assert_array_equal(run["shutter_flags"], [0, 0, 5])
        np.testing.assert_allclose(run["timestamps"], [0, 0.5, 0.6])
        assert run["timestamps"][1] < run["shutter_command"] < run["timestamps"][2]
        assert run["warmup_seconds"] == 60

    original = output.read_bytes()
    with pytest.raises(SystemExit) as error:
        main()
    assert error.value.code == 2
    camera.iter_frames.assert_called_once()
    assert output.read_bytes() == original
