"""Unit tests for the MobIR 3.0 protocol layer."""

import struct

import numpy as np
import pytest

from mobir3.protocol import (
    CMD_EXPORT_STATE,
    CMD_STOP_USB,
    FRAME_END_MAGIC,
    FRAME_START_MAGIC,
    MODELS,
    FrameStreamParser,
    build_int_command,
    decode_telemetry,
    detect_model_from_serial,
    guide_crc32,
)


def test_guide_crc32_zeros_is_zero():
    # Protocol CRC-32: init=0, xorout=0, poly=0xEDB88320
    assert guide_crc32(b"\x00\x00\x00\x00") == 0


def test_guide_crc32_known_vector():
    # With init=0, xorout=0, single byte 0x01 yields table[1] = 0x77073096
    assert guide_crc32(b"\x01") == 0x77073096


def test_exact_stop_and_start_commands():
    assert build_int_command(CMD_STOP_USB, 0) == bytes.fromhex(
        "02 02 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03"
    )
    assert build_int_command(CMD_EXPORT_STATE, 0) == bytes.fromhex(
        "02 3e 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03"
    )


def test_model_detection_from_serial():
    assert detect_model_from_serial("ZC23A0000000001").code == "ZC23A"
    assert detect_model_from_serial("ZC23B0000000002").code == "ZC23B"
    assert detect_model_from_serial("ZC23C0000000003").code == "ZC23C"
    assert detect_model_from_serial(None).code == "ZC23A"


@pytest.mark.parametrize(
    ("code", "expected_size"),
    [("ZC23A", 99840), ("ZC23B", 819712), ("ZC23C", 23040)],
)
def test_frame_geometry_and_stream_parser(code: str, expected_size: int):
    cfg = MODELS[code]
    assert cfg.frame_size == expected_size

    header = FRAME_START_MAGIC + bytes(cfg.head_size - 4)
    y16 = np.arange(cfg.ir_width * cfg.ir_height, dtype="<i2") - 1000
    vis = bytes(cfg.vis_size)
    params = struct.pack(f"<{cfg.param_size // 2}h", *range(cfg.param_size // 2))
    raw_frame = header + y16.tobytes() + vis + params + FRAME_END_MAGIC
    assert len(raw_frame) == expected_size

    # Prepend garbage + split across arbitrary chunk sizes
    stream = b"\xaa\xbb\xcc\xdd\xee" + raw_frame + raw_frame
    parser = FrameStreamParser(cfg)
    frames = []
    for i in range(0, len(stream), 7680):
        frames.extend(parser.feed(stream[i : i + 7680]))

    assert len(frames) == 2
    assert parser.dropped_bytes == 5
    assert frames[0].y16.shape == (cfg.ir_height, cfg.ir_width)
    assert np.array_equal(frames[0].y16.ravel(), y16)
    assert frames[0].param_line[0] == 0
    assert frames[0].param_line[10] == 10
    assert frames[0].telemetry is None


@pytest.mark.parametrize("code", ["ZC23B", "ZC23C"])
def test_telemetry_layout_is_not_assumed_for_other_models(code):
    params = np.zeros(MODELS[code].param_size // 2, dtype="<i2")
    params.view("<u2")[0] = 0xAA55
    params[76] = 1
    assert decode_telemetry(params, code) is None


def test_telemetry_handles_short_lines_and_unknown_fields():
    params = np.zeros(172, dtype="<i2")
    params.view("<u2")[[0, 171]] = [0xAA55, 0x8000]
    assert decode_telemetry(params[:-1], "ZC23A") is None
    assert decode_telemetry(params.reshape(1, -1), "ZC23A") is None

    telemetry = decode_telemetry(params, "ZC23A")
    assert telemetry is not None
    assert telemetry.measure_range is None
    assert type(telemetry.shutter_flags) is int
    assert telemetry.shutter_flags == 0x8000
    assert not telemetry.is_live
