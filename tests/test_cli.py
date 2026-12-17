import subprocess
import sys
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import numpy as np
import pytest

from mobir3 import Frame, Telemetry, cli, decode_telemetry


@pytest.fixture
def mock_camera(monkeypatch):
    frame = SimpleNamespace(header=b"\x66\xbb\xff\xff", y16=np.array([[-10, 10]], dtype=np.int16))
    camera = SimpleNamespace(
        config=cli.MODELS["ZC23A"],
        serial=None,
        iter_frames=Mock(return_value=iter([frame])),
    )
    monkeypatch.setattr(cli, "MobIR3Device", Mock(return_value=nullcontext(camera)))
    return camera


def test_cli_imports_without_opencv():
    subprocess.run(
        [sys.executable, "-c", 'import sys; sys.modules["cv2"] = None; import mobir3, mobir3.cli'],
        check=True,
    )


def test_probe_without_opencv(monkeypatch, mock_camera, capsys):
    monkeypatch.setitem(sys.modules, "cv2", None)

    cli.probe_main([])

    mock_camera.iter_frames.assert_called_once_with(discard_initial=False)
    assert "Captured frame" in capsys.readouterr().out


@pytest.mark.parametrize(
    ("main", "args"),
    [(cli.probe_main, ["--save", "preview.png"]), (cli.view_main, [])],
)
def test_viewer_commands_require_opencv_before_opening_usb(monkeypatch, main, args):
    monkeypatch.setitem(sys.modules, "cv2", None)
    device = Mock()
    monkeypatch.setattr(cli, "MobIR3Device", device)

    with pytest.raises(SystemExit, match="mobir3-usb\\[viewer\\]"):
        main(args)

    device.assert_not_called()


def test_probe_saves_png(mock_camera, tmp_path):
    cv2 = pytest.importorskip("cv2", exc_type=ModuleNotFoundError)
    path = tmp_path / "preview.png"

    cli.probe_main(["--save", str(path)])

    mock_camera.iter_frames.assert_called_once_with(discard_initial=False)
    image = cv2.imread(str(path))
    assert image is not None
    assert image.shape == (3, 6, 3)
    assert image.dtype == np.uint8


@pytest.fixture
def viewer(monkeypatch, mock_camera):
    cv2 = Mock()
    cv2.getTextSize.return_value = ((200, 15), 0)
    cv2.waitKey.return_value = ord("q")
    monkeypatch.setattr(cli, "_require_cv2", lambda: cv2)
    monkeypatch.setattr(
        cli, "_render_y16", Mock(return_value=np.zeros((192, 256, 3), dtype=np.uint8))
    )
    return mock_camera, cv2


def _frame(y16=None, telemetry=None):
    if y16 is None:
        y16 = np.array([[-10, 10]], dtype=np.int16)
    return Frame(b"", y16, b"", np.zeros(0, dtype=np.int16), telemetry)


@pytest.mark.parametrize("error", [None, KeyboardInterrupt, TimeoutError])
def test_viewer_reports_stream_stats_on_exit(viewer, monkeypatch, capsys, error):
    camera, cv2 = viewer
    clock = iter([9.0, 10.0, 10.25, 20.25])
    monkeypatch.setattr(cli.time, "monotonic", lambda: next(clock))

    def frames(*, discard_initial, parser):
        assert discard_initial
        parser.dropped_bytes = 12
        yield _frame()
        parser.dropped_bytes += 7
        parser.bad_end_markers += 1
        yield _frame()
        if error:
            raise error("stream ended")

    camera.iter_frames.side_effect = frames
    cv2.waitKey.side_effect = [-1, -1 if error else ord("q")]
    if error is TimeoutError:
        with pytest.raises(SystemExit) as exc:
            cli.view_main([])
        assert exc.value.code == 1
    else:
        cli.view_main([])
    output, stderr = capsys.readouterr()
    if error is TimeoutError:
        assert "ERROR: stream ended" in stderr
        assert "since_last_frame=10.000s" in output
    else:
        assert "since_last_frame" not in output
    assert "2 frames | span=0.25s | 4.0 FPS | max_gap=0.250s" in output
    assert "dropped_bytes=19 (init=12, stream=7)" in output
    assert "bad_end_markers=1 (init=0, stream=1)" in output
    cv2.destroyAllWindows.assert_called_once()


def test_viewer_reports_timeout_before_first_frame(viewer, capsys):
    camera, _ = viewer

    def frames(*, discard_initial, parser):
        parser.dropped_bytes = 10
        raise TimeoutError("no frame")

    camera.iter_frames.side_effect = frames
    with pytest.raises(SystemExit):
        cli.view_main([])
    output = capsys.readouterr().out
    assert "0 frames | span=0.00s | 0.0 FPS" in output
    assert "dropped_bytes=10 | bad_end_markers=0" in output
    assert "since_last_frame" not in output


def test_normalize_y16_limits_gain_only_when_enabled():
    flat = np.full((2, 3), -50, dtype=np.int16)
    narrow = np.array([[-55, -50, -45]], dtype=np.int16)
    wide = narrow * 10
    np.testing.assert_array_equal(cli._normalize_y16(flat), 0)
    np.testing.assert_array_equal(cli._normalize_y16(flat, min_span=64), 127)
    np.testing.assert_array_equal(cli._normalize_y16(narrow, min_span=64), [[107, 127, 147]])
    np.testing.assert_array_equal(
        cli._normalize_y16(wide, min_span=64), cli._normalize_y16(wide)
    )


def test_render_y16_applies_floor_in_grayscale():
    cv2 = pytest.importorskip("cv2", exc_type=ModuleNotFoundError)
    image = cli._render_y16(cv2, _frame().y16, None, scale=1, min_span=64)
    np.testing.assert_array_equal(image, [[[87, 87, 87], [167, 167, 167]]])


@pytest.mark.parametrize(
    ("width", "height", "headline"),
    [
        (120, 90, "ZC23C | 30.0 FPS | INFERNO"),
        (256, 192, "ZC23A | High | 30.0 FPS | TURBO | [STUCK 0x0005]"),
    ],
)
def test_viewer_hud_wraps_at_native_resolution(width, height, headline):
    cv2 = pytest.importorskip("cv2", exc_type=ModuleNotFoundError)
    painter = Mock(wraps=cv2, FONT_HERSHEY_SIMPLEX=cv2.FONT_HERSHEY_SIMPLEX, LINE_AA=cv2.LINE_AA)
    img = np.zeros((height, width, 3), dtype=np.uint8)
    details = "Y16 [-32768..32767] | Span>=1.235e-308"

    cli._draw_viewer_hud(painter, img, (headline, details))

    foreground = painter.putText.call_args_list[1::2]
    assert len(foreground) > 2
    assert " | ".join(call.args[1] for call in foreground) == f"{headline} | {details}"
    for call in foreground:
        _, text, (x, y), font, scale, _, thickness, _ = call.args
        (text_width, text_height), baseline = cv2.getTextSize(text, font, scale, thickness)
        assert scale >= 0.4
        assert x + text_width <= width
        assert 0 < y - text_height < y + baseline < height
    assert img.max() > 0


@pytest.mark.parametrize(
    ("args", "spans"),
    [([], [64, 0, 64]), (["--min-span", "32"], [32, 0, 32]), (["--min-span", "0"], [0, 64, 0])],
)
def test_viewer_toggles_min_span(viewer, args, spans):
    camera, cv2 = viewer
    camera.iter_frames.return_value = iter([_frame()] * 3)
    cv2.waitKey.side_effect = [ord("m"), ord("m"), ord("q")]

    cli.view_main(args)

    assert [call.kwargs["min_span"] for call in cli._render_y16.call_args_list] == spans


@pytest.mark.parametrize("span", ["-1", "inf", "nan"])
def test_viewer_rejects_invalid_min_span_before_opencv(monkeypatch, span):
    require_cv2 = Mock()
    monkeypatch.setattr(cli, "_require_cv2", require_cv2)
    with pytest.raises(SystemExit) as exc:
        cli.view_main(["--min-span", span])
    assert exc.value.code == 2
    require_cv2.assert_not_called()


def test_freeze_mask_replays_zc23a_fixture():
    path = Path(__file__).with_name("fixtures") / "zc23a_shutter_range.npz"
    mask = cli._FreezeMask()
    with np.load(path, allow_pickle=False) as fixture:
        frames = [
            _frame(y16, decode_telemetry(params, "ZC23A"))
            for y16, params in zip(fixture["y16"], fixture["param_lines"], strict=True)
        ]
        displays = [
            mask.select(frame, now)
            for frame, now in zip(frames, fixture["timestamps"], strict=True)
        ]

    for start, resume in [(10, 18), (24, 33), (38, 47)]:
        assert not np.array_equal(frames[start].y16, frames[start - 1].y16)
        for display in displays[start:resume]:
            assert display.frame is frames[start - 1]
            assert display.shutter_flags and not display.stuck
        assert displays[resume].frame is frames[resume]
        assert displays[resume].shutter_flags == 0


def test_freeze_mask_startup_timeout_and_recovery():
    mask = cli._FreezeMask()
    transition = _frame(telemetry=Telemetry(1, 5))
    startup = mask.select(transition, 0.0)
    assert startup.frame is transition and startup.shutter_flags == 5 and not startup.stuck

    missing = _frame()
    no_status = mask.select(missing, 4.5)
    assert no_status.frame is missing and no_status.shutter_flags == 0
    expired = mask.select(transition, 5.0)
    assert expired.frame is transition and expired.stuck

    live = _frame(telemetry=Telemetry(2, 0))
    assert not mask.select(live, 6.0).stuck
    held = mask.select(transition, 7.0)
    assert held.frame is live and not held.stuck


def test_viewer_saves_held_frame_and_labels_its_range(viewer, monkeypatch):
    camera, cv2 = viewer
    live = _frame(telemetry=Telemetry(1, 0))
    transition = _frame(np.array([[50, 60]], dtype=np.int16), Telemetry(2, 1))
    camera.iter_frames.return_value = iter([live, transition, live])
    cv2.waitKey.side_effect = [-1, ord("w"), ord("q")]
    save = Mock()
    monkeypatch.setattr(cli.np, "save", save)

    cli.view_main([])

    assert save.call_args.args[1] is live.y16
    cv2.imwrite.assert_called_once()
    labels = [call.args[1] for call in cv2.putText.call_args_list if "[SHUTTER]" in call.args[1]]
    assert labels and all("| Low |" in label for label in labels)


def test_viewer_warns_once_per_stuck_transition(viewer, monkeypatch, capsys):
    camera, cv2 = viewer
    live = _frame(telemetry=Telemetry(1, 0))
    transition = _frame(telemetry=Telemetry(1, 5))
    camera.iter_frames.return_value = iter(
        [transition, transition, transition, live, transition, transition]
    )
    clock = iter([0.0, 0.0, 5.0, 6.0, 7.0, 8.0, 13.0])
    monkeypatch.setattr(cli.time, "monotonic", lambda: next(clock))
    cv2.waitKey.side_effect = [-1] * 5 + [ord("q")]

    cli.view_main([])

    assert capsys.readouterr().err.count("WARNING: shutter status stuck") == 2
