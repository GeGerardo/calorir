"""Cross-platform Python USB driver for Guide Sensmart MobIR 3.0 thermal cameras."""

from .protocol import (
    MODELS,
    USB_PID,
    USB_VID,
    Frame,
    FrameStreamParser,
    ModelConfig,
    build_command,
    detect_model_from_serial,
    guide_crc32,
)
from .device import MobIR3Device

__all__ = [
    "USB_VID",
    "USB_PID",
    "MODELS",
    "ModelConfig",
    "Frame",
    "FrameStreamParser",
    "MobIR3Device",
    "build_command",
    "detect_model_from_serial",
    "guide_crc32",
]
