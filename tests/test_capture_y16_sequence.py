import runpy
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import Mock

import numpy as np
import pytest

from mobir3 import MODELS, Frame, Telemetry
from mobir3.protocol import RANGE_INDUSTRY_HIGH, RANGE_INDUSTRY_LOW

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
    monkeypatch.setitem(main.__globals__, "time", Mock(perf_counter=lambda: next(clock)))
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


@pytest.fixture
def capture_cli(tmp_path, monkeypatch):
    main = runpy.run_path(str(SCRIPT))["main"]
    directory = tmp_path / "captures"
    monkeypatch.setitem(main.__globals__, "CAPTURES", directory)
    monkeypatch.setattr("sys.argv", [str(SCRIPT), "test.npz"])
    return main, directory


@pytest.mark.parametrize(
    "args",
    [
        ["NUL.npz"],
        ["test.npz", "--duration", "nan"],
        ["test.npz", "--shutter-at", "12"],
        ["test.npz", "--warmup-seconds", "-1"],
    ],
)
def test_cli_rejects_invalid_arguments_before_connecting(capture_cli, monkeypatch, args):
    main, directory = capture_cli
    camera = Mock()
    monkeypatch.setitem(main.__globals__, "MobIR3Device", camera)
    monkeypatch.setattr("sys.argv", [str(SCRIPT), *args])

    with pytest.raises(SystemExit) as error:
        main()

    assert error.value.code == 2
    assert not directory.exists()
    camera.assert_not_called()


def test_cli_checks_destination_before_connecting(capture_cli, monkeypatch):
    main, directory = capture_cli
    directory.touch()  # The directory name is already taken by a file.
    camera = Mock()
    monkeypatch.setitem(main.__globals__, "MobIR3Device", camera)

    with pytest.raises(SystemExit) as error:
        main()

    assert error.value.code == 1
    camera.assert_not_called()


@pytest.mark.parametrize(
    ("serial", "settled_range", "shutter_at", "times", "message"),
    [
        ("ZC23B_TEST", RANGE_INDUSTRY_LOW, None, [], "requires a MobIR 3.0 ES2"),
        ("ZC23A_TEST", RANGE_INDUSTRY_HIGH, None, [0.0, 2.5], "did not report live Low"),
        ("ZC23A_TEST", RANGE_INDUSTRY_LOW, None, [0.0, 2.5, 3.0, 4.0], "Fewer than two frames"),
        (
            "ZC23A_TEST",
            RANGE_INDUSTRY_LOW,
            0.5,
            [0.0, 2.5, 3.0, 3.5, 3.51, 4.0],
            "No frames arrived after the scheduled shutter command",
        ),
    ],
)
def test_capture_rejects_unusable_sequences(
    monkeypatch, serial, settled_range, shutter_at, times, message
):
    capture = runpy.run_path(str(SCRIPT))["capture"]
    frame = Frame(
        header=b"",
        y16=np.array([[-42]], dtype="<i2"),
        vis=b"",
        param_line=np.empty(0, dtype="<i2"),
        telemetry=Telemetry(settled_range, 0),
    )
    camera = Mock(config=MODELS["ZC23A"], serial=serial)
    camera.iter_frames.return_value = iter([frame] * 5)
    monkeypatch.setitem(capture.__globals__, "MobIR3Device", lambda: nullcontext(camera))
    monkeypatch.setitem(capture.__globals__, "time", Mock(perf_counter=Mock(side_effect=times)))

    with pytest.raises(RuntimeError, match=message):
        capture(1.0, shutter_at)


@pytest.mark.parametrize("failure", [TimeoutError("stream stalled"), KeyboardInterrupt()])
def test_cli_removes_output_on_interrupted_capture(capture_cli, monkeypatch, failure):
    main, directory = capture_cli
    monkeypatch.setitem(main.__globals__, "capture", Mock(side_effect=failure))

    with pytest.raises(KeyboardInterrupt if isinstance(failure, KeyboardInterrupt) else SystemExit):
        main()

    assert list(directory.iterdir()) == []


def test_cli_removes_partially_written_archive(capture_cli, monkeypatch):
    main, directory = capture_cli
    monkeypatch.setitem(main.__globals__, "capture", Mock(return_value={}))

    def fail_write(output, **_arrays):
        output.write(b"unfinished archive")
        raise OSError("disk full")

    monkeypatch.setattr(np, "savez_compressed", fail_write)
    with pytest.raises(SystemExit) as error:
        main()

    assert error.value.code == 1
    assert list(directory.iterdir()) == []
