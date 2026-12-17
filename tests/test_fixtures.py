"""Structural checks for the real shutter/range capture (no camera needed)."""

from pathlib import Path

import numpy as np

from mobir3.protocol import FRAME_END_MAGIC, FRAME_START_MAGIC, MODELS, FrameStreamParser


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


def test_zc23a_fixture_decodes_range_and_shutter_status():
    path = Path(__file__).with_name("fixtures") / "zc23a_shutter_range.npz"
    parser = FrameStreamParser(MODELS["ZC23A"])
    with np.load(path, allow_pickle=False) as fixture:
        frames = [
            next(parser.feed(header.tobytes() + y16.tobytes() + params.tobytes() + FRAME_END_MAGIC))
            for header, y16, params in zip(
                fixture["headers"], fixture["y16"], fixture["param_lines"], strict=True
            )
        ]

    flags = np.repeat(
        [0, 1, 5, 0, 1, 5, 1, 0, 1, 5, 1, 0], [10, 2, 6, 6, 2, 6, 1, 5, 2, 6, 1, 3]
    )
    ranges = np.repeat([1, 2, 1], [33, 14, 3])
    for frame, expected_range, expected_flags in zip(frames, ranges, flags, strict=True):
        assert frame.telemetry is not None
        assert frame.telemetry.measure_range == expected_range
        assert frame.telemetry.shutter_flags == expected_flags
        assert frame.telemetry.is_live is bool(expected_flags == 0)
        assert frame.param_line[79] == frame.y16[95, 127]
