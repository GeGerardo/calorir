"""Unit tests for the MobIR 3.0 protocol layer."""

import struct

import numpy as np
import pytest

from mobir3.protocol import (
    CMD_EXPORT,
    CMD_EXPORT_STATE,
    CMD_GUOGAI,
    CMD_NUC,
    CMD_RESET,
    CMD_SET_MEASURE_RANGE,
    CMD_SHUTTER,
    CMD_STOP_USB,
    FRAME_END_MAGIC,
    FRAME_START_MAGIC,
    MODELS,
    RANGE_INDUSTRY_HIGH,
    RANGE_INDUSTRY_LOW,
    RAW_CMD_DEVICE_TYPE,
    FrameStreamParser,
    build_command,
    build_int_command,
    decode_telemetry,
    detect_model_from_serial,
    guide_crc32,
)


def test_guide_crc32_zeros_is_zero():
    # Protocol CRC-32: init=0, xorout=0, poly=0xEDB88320
    assert guide_crc32(b"\x00\x00\x00\x00") == 0


def test_guide_crc32_known_vectors():
    # With init=0, xorout=0, single byte 0x01 yields table[1] = 0x77073096
    assert guide_crc32(b"\x01") == 0x77073096
    assert guide_crc32(b"123456789") == 0x2DFD2D88


@pytest.mark.parametrize(
    ("cmd_id", "value", "expected"),
    [
        (CMD_STOP_USB, 0, "02 02 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03"),
        (CMD_EXPORT_STATE, 0, "02 3e 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03"),
        (CMD_RESET, 0, "02 13 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03"),
        (CMD_SHUTTER, 2, "02 15 00 00 04 00 00 00 8b c8 09 aa 02 00 00 00 03"),
        (CMD_NUC, 3, "02 15 00 00 04 00 00 00 ee af b5 12 03 00 00 00 03"),
        (
            CMD_SET_MEASURE_RANGE,
            RANGE_INDUSTRY_LOW,
            "02 20 01 00 04 00 00 00 65 67 bc b8 01 00 00 00 03",
        ),
        (
            CMD_SET_MEASURE_RANGE,
            RANGE_INDUSTRY_HIGH,
            "02 20 01 00 04 00 00 00 8b c8 09 aa 02 00 00 00 03",
        ),
        (CMD_EXPORT, RANGE_INDUSTRY_LOW, "02 3b 00 00 04 00 00 00 65 67 bc b8 01 00 00 00 03"),
        (CMD_EXPORT, RANGE_INDUSTRY_HIGH, "02 3b 00 00 04 00 00 00 8b c8 09 aa 02 00 00 00 03"),
        (CMD_GUOGAI, 0, "02 5a 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03"),
    ],
)
def test_exact_int_commands(cmd_id: bytes, value: int, expected: str):
    assert build_int_command(cmd_id, value) == bytes.fromhex(expected)


def test_exact_raw_probe_and_custom_command():
    assert RAW_CMD_DEVICE_TYPE == bytes.fromhex("ff 55 02 00 ee 20")
    assert build_command(b"\x11\x22", b"\xf1\x00\x80") == bytes.fromhex(
        "02 11 22 00 03 00 00 00 c7 9a be 59 f1 00 80 03"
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
