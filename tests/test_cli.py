import subprocess
import sys
from contextlib import nullcontext
from types import SimpleNamespace
from unittest.mock import Mock

import numpy as np
import pytest

from mobir3 import cli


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
