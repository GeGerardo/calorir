"""Cross-platform Python USB driver for Guide Sensmart MobIR 3.0 thermal cameras."""

from .device import MobIR3Device
from .protocol import (
    MODELS,
    USB_PID,
    USB_VID,
    Frame,
    FrameStreamParser,
    ModelConfig,
    Telemetry,
    build_command,
    decode_telemetry,
    detect_model_from_serial,
    guide_crc32,
)

__all__ = [
    "USB_VID",
    "USB_PID",
    "MODELS",
    "ModelConfig",
    "Frame",
    "Telemetry",
    "FrameStreamParser",
    "MobIR3Device",
    "build_command",
    "decode_telemetry",
    "detect_model_from_serial",
    "guide_crc32",
]
