"""Structural checks for the real shutter/range capture (no camera needed)."""

from pathlib import Path

import numpy as np

from mobir3.protocol import FRAME_START_MAGIC, MODELS


def test_zc23a_shutter_range_fixture():
    path = Path(__file__).with_name("fixtures") / "zc23a_shutter_range.npz"
    config = MODELS["ZC23A"]
    with np.load(path, allow_pickle=False) as fixture:
        assert set(fixture.files) == {
            "model_code", "headers", "y16", "param_lines", "timestamps", "events", "phase_starts"
        }
        assert fixture["model_code"].item() == config.code
        headers = fixture["headers"]
        count = len(headers)
        assert 20 <= count <= 50
        assert headers.shape == (count, config.head_size)
        assert headers.dtype == np.uint8
        assert (headers[:, :4] == np.frombuffer(FRAME_START_MAGIC, dtype=np.uint8)).all()
        y16 = fixture["y16"]
        assert y16.shape == (count, config.ir_height, config.ir_width)
        assert y16.dtype == np.dtype("<i2")
        param_lines = fixture["param_lines"]
        assert param_lines.shape == (count, config.param_size // 2)
        assert param_lines.dtype == np.dtype("<i2")
        assert not param_lines.view(np.uint8)[:, 382:397].any()

        timestamps = fixture["timestamps"]
        phase_starts = fixture["phase_starts"]
        for times in (timestamps, phase_starts):
            assert times.shape == (count,)
            assert times.dtype == np.float64
            assert np.isfinite(times).all()
        assert (np.diff(timestamps) > 0).all()
        assert (timestamps >= phase_starts).all()

        events = fixture["events"]
        assert events.shape == (count,)
        phase_changes = np.r_[True, events[1:] != events[:-1]]
        assert events[phase_changes].tolist() == [
            "low_baseline", "shutter_command", "high_command", "low_command"
        ]
        np.testing.assert_array_equal(phase_changes, np.r_[True, np.diff(phase_starts) > 0])
