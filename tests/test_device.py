"""Driver tests using a simulated USB endpoint."""

from collections import deque
from unittest.mock import Mock

import pytest
from usb.core import USBError, USBTimeoutError

from mobir3 import MobIR3Device
from mobir3.protocol import (
    CMD_EXPORT,
    CMD_EXPORT_STATE,
    CMD_GUOGAI,
    CMD_STOP_USB,
    FRAME_END_MAGIC,
    FRAME_START_MAGIC,
    MODELS,
    RAW_CMD_DEVICE_TYPE,
    FrameStreamParser,
    build_int_command,
)


@pytest.fixture
def cam(monkeypatch):
    monkeypatch.setattr("mobir3.device.time.sleep", Mock())
    device = MobIR3Device()
    device.read = Mock()
    device.write = Mock(side_effect=len)
    return device


@pytest.mark.parametrize("kind", ["low", "high", "flat_field"])
@pytest.mark.parametrize("restart", [False, True])
def test_export_drains_shared_endpoint(cam, kind, restart):
    if kind == "flat_field":
        command = build_int_command(CMD_GUOGAI, 0)
        size, tag = cam.config.y16_size, 0x5B
    else:
        is_low = kind == "low"
        command = build_int_command(CMD_EXPORT, 1 if is_low else 2)
        size = cam.config.package_low_size if is_low else cam.config.package_high_size
        tag = 0x3C if is_low else 0x3D
    payload = b"\x9a" * size
    response = bytes((0x02, tag, 0, 0)) + size.to_bytes(4, "little") + bytes(4)
    response += payload + b"\x03"
    stop = build_int_command(CMD_STOP_USB, 0)
    start = build_int_command(CMD_EXPORT_STATE, 0)
    pending = deque([b"stale frame data", b"more stale frame data"])
    cam._streaming = True

    def write(data):
        if data == RAW_CMD_DEVICE_TYPE:
            assert not pending
        if data == command:
            pending.extend(response[i : i + 16384] for i in range(0, len(response), 16384))
        return len(data)

    def read(size, timeout_ms):
        if not pending:
            assert timeout_ms == 50
            raise USBTimeoutError("quiet endpoint")
        chunk = pending.popleft()
        assert len(chunk) <= size
        return chunk

    cam.write.side_effect = write
    cam.read.side_effect = read
    if kind == "flat_field":
        result = cam.export_flat_field(restart_stream=restart)
    else:
        result = cam.export_calibration_package(1 if is_low else 2, restart_stream=restart)

    assert result == payload
    assert cam._streaming is restart
    writes = [call.args[0] for call in cam.write.call_args_list]
    assert writes == [stop, RAW_CMD_DEVICE_TYPE, command] + (
        [stop, RAW_CMD_DEVICE_TYPE, start] if restart else []
    )


def test_invalid_range_does_not_touch_usb(cam):
    with pytest.raises(ValueError, match="range_id"):
        cam.export_calibration_package(0)
    cam.write.assert_not_called()
    cam.read.assert_not_called()


def test_export_aborts_if_drain_never_quiets(cam):
    cam.read.return_value = b"frame data"
    with pytest.raises(RuntimeError, match="Bulk IN did not become quiet"):
        cam.export_calibration_package()
    cam.write.assert_called_once_with(build_int_command(CMD_STOP_USB, 0))


@pytest.mark.parametrize("chunks", [[b""], [b"\x02", b""], [USBTimeoutError("no response")]])
def test_export_rejects_short_response_without_restarting(cam, chunks):
    cam._streaming = True
    cam.read.side_effect = [b"", *chunks]
    with pytest.raises(RuntimeError, match="USB export .* mismatch"):
        cam.export_calibration_package(restart_stream=True)
    assert not cam._streaming
    assert cam.write.call_count == 3


@pytest.mark.parametrize("offset", [0, 1, 2, 4, -1])
def test_export_rejects_corrupt_envelope(cam, offset):
    size = cam.config.y16_size
    response = bytearray(b"\x02\x5b\x00\x00" + size.to_bytes(4, "little") + bytes(4 + size))
    response.append(0x03)
    response[offset] ^= 0x01
    cam.read.side_effect = [b""] + [
        response[i : i + 16384] for i in range(0, len(response), 16384)
    ]
    with pytest.raises(RuntimeError, match="USB export .* mismatch"):
        cam.export_flat_field()


def test_stream_recovers_and_resets_stall_count_after_data(cam):
    cfg = cam.config
    contents = bytes(cfg.frame_size - len(FRAME_START_MAGIC) - len(FRAME_END_MAGIC))
    raw = FRAME_START_MAGIC + contents + FRAME_END_MAGIC
    cam.read.side_effect = [USBTimeoutError("timeout"), raw[:7680], b"", raw[7680:]]
    frames = cam.iter_frames(discard_initial=False, max_consecutive_timeouts=2)
    assert next(frames).header.startswith(FRAME_START_MAGIC)
    frames.close()


@pytest.mark.parametrize("last_read", [b"", USBTimeoutError("timeout")])
def test_stream_raises_at_stall_limit(cam, last_read):
    cam.read.side_effect = [USBTimeoutError("timeout"), b"", last_read]
    with pytest.raises(TimeoutError, match="3 consecutive") as caught:
        next(cam.iter_frames(max_consecutive_timeouts=3))
    assert caught.value.__cause__ is (last_read if isinstance(last_read, USBTimeoutError) else None)
    assert cam.read.call_count == 3


def test_stream_propagates_disconnect_even_without_timeout_limit(cam):
    cam.read.side_effect = [USBTimeoutError("timeout")] * 6 + [USBError("disconnected")]
    with pytest.raises(USBError, match="disconnected"):
        next(cam.iter_frames(max_consecutive_timeouts=None))


@pytest.mark.parametrize("options", [{"max_consecutive_timeouts": 0}, {"timeout_ms": 0}])
def test_stream_rejects_invalid_limits_before_starting_usb(cam, options):
    with pytest.raises(ValueError, match="must be positive"):
        next(cam.iter_frames(**options))
    cam.write.assert_not_called()
    cam.read.assert_not_called()


def test_stream_updates_caller_parser(cam):
    parser = FrameStreamParser(cam.config)
    body = FRAME_START_MAGIC + bytes(cam.config.frame_size - 6)
    data = body + b"\x00\x00" + body + FRAME_END_MAGIC
    size = cam.config.read_chunk_size
    cam.read.side_effect = [data[i : i + size] for i in range(0, len(data), size)]

    assert next(cam.iter_frames(discard_initial=False, parser=parser)).header.startswith(
        FRAME_START_MAGIC
    )
    assert parser.dropped_bytes == cam.config.frame_size
    assert parser.bad_end_markers == 1


def test_stream_rejects_mismatched_parser(cam):
    with pytest.raises(ValueError, match="parser configuration"):
        next(cam.iter_frames(parser=FrameStreamParser(MODELS["ZC23B"])))
    cam.write.assert_not_called()
    cam.read.assert_not_called()
