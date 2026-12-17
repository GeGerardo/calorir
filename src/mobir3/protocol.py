"""Pure-Python protocol definitions, framing, CRC, and stream parser for MobIR 3.0."""

from __future__ import annotations

import struct
from collections.abc import Iterator
from dataclasses import dataclass

import numpy as np

USB_VID = 0x0525
USB_PID = 0xA4A0

# Interface 0, Alt Setting 0 (default transport for ZC23A/B/C)
DEFAULT_INTERFACE = 0
DEFAULT_ALT_SETTING = 0
EP_OUT = 0x02
EP_IN = 0x82

STX = 0x02
ETX = 0x03

FRAME_START_MAGIC = b"\x66\xbb\xff\xff"  # 0xBB66, 0xFFFF little-endian
FRAME_END_MAGIC = b"\x77\xcc"  # 0xCC77 little-endian

# Raw 6-byte device-type probe sent before reading calibration packages
RAW_CMD_DEVICE_TYPE = bytes.fromhex("ff550200ee20")

# 2-byte command IDs
CMD_STOP_USB = b"\x02\x00"
CMD_RESET = b"\x13\x00"
CMD_SHUTTER = b"\x15\x00"
CMD_NUC = b"\x15\x00"
CMD_EXPORT = b"\x3b\x00"
CMD_EXPORT_STATE = b"\x3e\x00"  # Starts live video stream
CMD_GUOGAI = b"\x5a\x00"
CMD_SET_MEASURE_RANGE = b"\x20\x01"

# EnumITARange ordinals
RANGE_INDUSTRY_LOW = 1
RANGE_INDUSTRY_HIGH = 2

# Reflected IEEE 802.3 CRC-32 lookup table (poly 0xEDB88320)
def _build_crc32_table() -> tuple[int, ...]:
    table: list[int] = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = ((c >> 1) ^ 0xEDB88320) if (c & 1) else (c >> 1)
        table.append(c)
    return tuple(table)


_CRC32_TABLE = _build_crc32_table()


def guide_crc32(data: bytes) -> int:
    """Compute device command CRC-32 (IEEE poly 0xEDB88320, init=0, xorout=0)."""
    crc = 0
    for byte in data:
        crc = _CRC32_TABLE[(crc ^ byte) & 0xFF] ^ (crc >> 8)
    return crc & 0xFFFFFFFF


def build_command(cmd_id: bytes, payload: bytes = b"\x00\x00\x00\x00") -> bytes:
    """Wrap a 2-byte command ID and payload into Guide's 13+N byte USB envelope."""
    if len(cmd_id) != 2:
        raise ValueError(f"cmd_id must be 2 bytes, got {len(cmd_id)}")
    crc = guide_crc32(payload)
    header = struct.pack("<B2sBII", STX, cmd_id, 0x00, len(payload), crc)
    return header + payload + bytes([ETX])


def build_int_command(cmd_id: bytes, value: int = 0) -> bytes:
    """Build a command with a single little-endian int32 payload."""
    return build_command(cmd_id, struct.pack("<i", value))


@dataclass(frozen=True)
class ModelConfig:
    code: str
    product_name: str
    ir_width: int
    ir_height: int
    vis_width: int
    vis_height: int
    head_size: int
    param_size: int
    read_chunk_size: int
    clean_chunks: int
    package_low_size: int
    package_high_size: int

    @property
    def y16_size(self) -> int:
        return self.ir_width * self.ir_height * 2

    @property
    def vis_size(self) -> int:
        if self.vis_width and self.vis_height:
            return (self.vis_width * self.vis_height * 3) // 2
        return 0

    @property
    def frame_size(self) -> int:
        return self.head_size + self.y16_size + self.vis_size + self.param_size + 2


MODELS: dict[str, ModelConfig] = {
    "ZC23A": ModelConfig(
        code="ZC23A",
        product_name="MobIR 3.0 ES2",
        ir_width=256,
        ir_height=192,
        vis_width=0,
        vis_height=0,
        head_size=64,
        param_size=1470,
        read_chunk_size=7680,
        clean_chunks=52,
        package_low_size=748558,
        package_high_size=885758,
    ),
    "ZC23B": ModelConfig(
        code="ZC23B",
        product_name="MobIR 3.0 ES2+",
        ir_width=256,
        ir_height=192,
        vis_width=800,
        vis_height=600,
        head_size=64,
        param_size=1342,
        read_chunk_size=65536,
        clean_chunks=50,
        package_low_size=748558,
        package_high_size=885758,
    ),
    "ZC23C": ModelConfig(
        code="ZC23C",
        product_name="MobIR 3.0 ES1",
        ir_width=120,
        ir_height=90,
        vis_width=0,
        vis_height=0,
        head_size=64,
        param_size=1374,
        read_chunk_size=4608,
        clean_chunks=20,
        package_low_size=211630,
        package_high_size=326430,
    ),
}


def detect_model_from_serial(serial: str | None) -> ModelConfig:
    """Resolve a ModelConfig from the USB serial number (defaults to ZC23A)."""
    if serial:
        upper = serial.upper()
        for code, cfg in MODELS.items():
            if upper.startswith(code):
                return cfg
    return MODELS["ZC23A"]


@dataclass(frozen=True)
class Telemetry:
    """Range and shutter status reported for a ZC23A frame."""

    measure_range: int | None  # Low (1), High (2), or an unrecognized range
    shutter_flags: int  # Raw status word; see docs/protocol.md

    @property
    def is_live(self) -> bool:
        """Whether the status word is zero; does not guarantee fresh Y16 or a settled range."""
        return self.shutter_flags == 0


def decode_telemetry(param_line: np.ndarray, model_code: str) -> Telemetry | None:
    """Decode the verified ZC23A layout from a one-dimensional array of wire words."""
    if model_code != "ZC23A" or param_line.ndim != 1 or param_line.size <= 171:
        return None
    if (int(param_line[0]) & 0xFFFF) != 0xAA55:
        return None

    range_id = int(param_line[76])
    return Telemetry(
        measure_range=range_id if range_id in (RANGE_INDUSTRY_LOW, RANGE_INDUSTRY_HIGH) else None,
        shutter_flags=int(param_line[171]) & 0xFFFF,
    )


@dataclass
class Frame:
    header: bytes
    y16: np.ndarray  # shape (ir_height, ir_width), dtype int16 (signed shutter-referenced Y16)
    vis: bytes
    param_line: np.ndarray  # shape (param_size // 2,), dtype int16
    telemetry: Telemetry | None = None


class FrameStreamParser:
    """Synchronizes on 66 BB FF FF ... 77 CC boundaries and yields decoded Frame objects."""

    def __init__(self, config: ModelConfig, max_buffer_frames: int = 8) -> None:
        self.config = config
        self._buf = bytearray()
        self._max_buf = config.frame_size * max_buffer_frames
        self.dropped_bytes = 0
        self.bad_end_markers = 0

    def feed(self, chunk: bytes) -> Iterator[Frame]:
        """Append raw bytes from EP 0x82 and yield any complete frames."""
        if not chunk:
            return
        self._buf.extend(chunk)
        frame_size = self.config.frame_size

        while len(self._buf) >= frame_size:
            idx = self._buf.find(FRAME_START_MAGIC)
            if idx < 0:
                # Keep last 3 bytes in case the 4-byte sync magic spans the next chunk
                drop = max(0, len(self._buf) - 3)
                if drop:
                    del self._buf[:drop]
                    self.dropped_bytes += drop
                return
            if idx > 0:
                del self._buf[:idx]
                self.dropped_bytes += idx
            if len(self._buf) < frame_size:
                return

            if self._buf[frame_size - 2 : frame_size] != FRAME_END_MAGIC:
                # False sync match inside payload; advance past this 4-byte pattern
                del self._buf[:2]
                self.dropped_bytes += 2
                self.bad_end_markers += 1
                continue

            raw = bytes(self._buf[:frame_size])
            del self._buf[:frame_size]
            yield self._decode_frame(raw)

        if len(self._buf) > self._max_buf:
            overflow = len(self._buf) - self._max_buf
            del self._buf[:overflow]
            self.dropped_bytes += overflow

    def _decode_frame(self, raw: bytes) -> Frame:
        c = self.config
        off = 0
        header = raw[off : off + c.head_size]
        off += c.head_size

        y16_bytes = raw[off : off + c.y16_size]
        off += c.y16_size
        y16 = np.frombuffer(y16_bytes, dtype="<i2").reshape((c.ir_height, c.ir_width)).copy()

        vis = raw[off : off + c.vis_size]
        off += c.vis_size

        param_bytes = raw[off : off + c.param_size]
        param_line = np.frombuffer(param_bytes, dtype="<i2").copy()

        return Frame(
            header=header,
            y16=y16,
            vis=vis,
            param_line=param_line,
            telemetry=decode_telemetry(param_line, c.code),
        )
