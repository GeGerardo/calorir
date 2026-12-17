"""PyUSB / libusb transport for Guide Sensmart MobIR 3.0."""

from __future__ import annotations

import sys
import time
from collections.abc import Iterator
from pathlib import Path

import usb.backend.libusb1
import usb.core
import usb.util

from .protocol import (
    CMD_EXPORT,
    CMD_EXPORT_STATE,
    CMD_GUOGAI,
    CMD_NUC,
    CMD_RESET,
    CMD_SET_MEASURE_RANGE,
    CMD_SHUTTER,
    CMD_STOP_USB,
    DEFAULT_ALT_SETTING,
    DEFAULT_INTERFACE,
    EP_IN,
    EP_OUT,
    ETX,
    MODELS,
    RANGE_INDUSTRY_HIGH,
    RANGE_INDUSTRY_LOW,
    RAW_CMD_DEVICE_TYPE,
    STX,
    USB_PID,
    USB_VID,
    Frame,
    FrameStreamParser,
    ModelConfig,
    build_int_command,
    detect_model_from_serial,
)


def _get_usb_backend():
    """Prefer libusb_package backend, then Homebrew paths on macOS, then system default."""
    try:
        import libusb_package

        backend = libusb_package.get_libusb1_backend()
        if backend is not None:
            return backend
    except ImportError:
        pass

    if sys.platform == "darwin":
        for candidate in (
            Path("/opt/homebrew/lib/libusb-1.0.dylib"),
            Path("/usr/local/lib/libusb-1.0.dylib"),
        ):
            if candidate.exists():
                return usb.backend.libusb1.get_backend(
                    find_library=lambda _name, p=str(candidate): p
                )

    return None


class MobIR3Device:
    """High-level USB interface to a connected Guide MobIR 3.0 camera."""

    def __init__(
        self,
        interface: int = DEFAULT_INTERFACE,
        alt_setting: int = DEFAULT_ALT_SETTING,
        ep_out: int = EP_OUT,
        ep_in: int = EP_IN,
        model_override: str | None = None,
    ) -> None:
        self.interface = interface
        self.alt_setting = alt_setting
        self.ep_out = ep_out
        self.ep_in = ep_in
        self._model_override = model_override
        self.dev: usb.core.Device | None = None
        self.serial: str | None = None
        self.config: ModelConfig = MODELS[model_override] if model_override else MODELS["ZC23A"]
        self._streaming = False

    def open(self) -> None:
        backend = _get_usb_backend()
        dev = usb.core.find(idVendor=USB_VID, idProduct=USB_PID, backend=backend)
        if dev is None:
            raise RuntimeError(
                f"MobIR 3.0 (VID=0x{USB_VID:04X}, PID=0x{USB_PID:04X}) not found. "
                "Check cable connection and WinUSB driver (Zadig on Interface 0) "
                "/ Linux udev rules."
            )
        self.dev = dev

        try:
            self.serial = usb.util.get_string(dev, dev.iSerialNumber)
        except Exception:
            self.serial = None

        if not self._model_override:
            self.config = detect_model_from_serial(self.serial)

        # Detach kernel driver on Linux if attached
        try:
            if dev.is_kernel_driver_active(self.interface):
                dev.detach_kernel_driver(self.interface)
        except (NotImplementedError, usb.core.USBError):
            pass

        try:
            dev.set_configuration()
        except usb.core.USBError:
            pass

        usb.util.claim_interface(dev, self.interface)
        if self.alt_setting != 0:
            dev.set_interface_altsetting(
                interface=self.interface, alternate_setting=self.alt_setting
            )

    def close(self) -> None:
        if self.dev is None:
            return
        if self._streaming:
            try:
                self.stop_stream()
            except usb.core.USBError:
                pass
        try:
            usb.util.release_interface(self.dev, self.interface)
        except usb.core.USBError:
            pass
        usb.util.dispose_resources(self.dev)
        self.dev = None

    def __enter__(self) -> MobIR3Device:
        self.open()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def _require_dev(self) -> usb.core.Device:
        if self.dev is None:
            raise RuntimeError("Device is not open")
        return self.dev

    def write(self, data: bytes, timeout_ms: int = 1000) -> int:
        return int(self._require_dev().write(self.ep_out, data, timeout=timeout_ms))

    def read(self, size: int, timeout_ms: int = 1000) -> bytes:
        return bytes(self._require_dev().read(self.ep_in, size, timeout=timeout_ms))

    def stop_stream(self) -> int:
        self._streaming = False
        return self.write(build_int_command(CMD_STOP_USB, 0))

    def probe_device_type(self) -> int:
        return self.write(RAW_CMD_DEVICE_TYPE)

    def start_stream(self, send_probe: bool = True) -> None:
        """Stop any stale stream, optionally send device probe, then start live streaming."""
        self.stop_stream()
        time.sleep(0.01)
        if send_probe:
            self.probe_device_type()
            time.sleep(0.01)
        self.write(build_int_command(CMD_EXPORT_STATE, 0))
        self._streaming = True

    def trigger_shutter(self) -> int:
        return self.write(build_int_command(CMD_SHUTTER, 2))

    def trigger_nuc(self) -> int:
        return self.write(build_int_command(CMD_NUC, 3))

    def reset_camera(self) -> int:
        return self.write(build_int_command(CMD_RESET, 0))

    def set_measure_range(self, range_id: int) -> int:
        if range_id not in (RANGE_INDUSTRY_LOW, RANGE_INDUSTRY_HIGH):
            raise ValueError("range_id must be RANGE_INDUSTRY_LOW (1) or RANGE_INDUSTRY_HIGH (2)")
        return self.write(build_int_command(CMD_SET_MEASURE_RANGE, range_id))

    def export_calibration_package(
        self, range_id: int = RANGE_INDUSTRY_LOW, *, restart_stream: bool = False
    ) -> bytes:
        """Export the Low (1) or High (2) factory calibration payload.

        Close any active frame iterator before exporting. Streaming stays stopped
        unless restart_stream is True and the export succeeds.
        """
        if range_id not in (RANGE_INDUSTRY_LOW, RANGE_INDUSTRY_HIGH):
            raise ValueError("range_id must be RANGE_INDUSTRY_LOW (1) or RANGE_INDUSTRY_HIGH (2)")
        expected_size = (
            self.config.package_low_size
            if range_id == RANGE_INDUSTRY_LOW
            else self.config.package_high_size
        )
        expected_tag = 0x3C if range_id == RANGE_INDUSTRY_LOW else 0x3D
        return self._export_package(
            CMD_EXPORT, range_id, expected_size, expected_tag, restart_stream
        )

    def export_flat_field(self, *, restart_stream: bool = False) -> bytes:
        """Export the guogai payload (one Y16 frame's worth of bytes on ZC23A).

        Close any active frame iterator before exporting. Streaming stays stopped
        unless restart_stream is True and the export succeeds. The expected
        payload size on ZC23B and ZC23C has not been verified on hardware.
        """
        return self._export_package(CMD_GUOGAI, 0, self.config.y16_size, 0x5B, restart_stream)

    def _drain_in(self) -> None:
        """Read queued bytes until Bulk IN is quiet, with a bounded read count."""
        for _ in range(64):
            try:
                if not self.read(16384, timeout_ms=50):
                    return
            except usb.core.USBTimeoutError:
                return
        raise RuntimeError("Bulk IN did not become quiet after stopping the stream")

    def _export_package(
        self,
        cmd_id: bytes,
        payload_value: int,
        expected_size: int,
        expected_tag: int,
        restart_stream: bool,
    ) -> bytes:
        total_len = expected_size + 13

        self.stop_stream()
        time.sleep(0.02)
        self._drain_in()
        self.probe_device_type()
        time.sleep(0.02)
        self.write(build_int_command(cmd_id, payload_value))

        buf = bytearray()
        while len(buf) < total_len:
            timeout = 10000 if not buf else 1000
            try:
                chunk = self.read(min(16384, total_len - len(buf)), timeout_ms=timeout)
            except usb.core.USBTimeoutError:
                break
            if not chunk:
                break
            buf.extend(chunk)

        if (
            len(buf) != total_len
            or buf[:3] != bytes((STX, expected_tag, 0))
            or int.from_bytes(buf[4:8], "little") != expected_size
            or buf[-1] != ETX
        ):
            raise RuntimeError(
                f"USB export {cmd_id.hex(' ')} mismatch: got {len(buf)} B (expected {total_len}), "
                f"header={buf[:12].hex(' ') or 'missing'} (expected tag 0x{expected_tag:02x}), "
                f"last byte={buf[-1:].hex() or 'missing'}"
            )
        if restart_stream:
            self.start_stream()
        return bytes(buf[12:-1])

    def iter_frames(
        self,
        discard_initial: bool = True,
        timeout_ms: int = 2000,
        *,
        max_consecutive_timeouts: int | None = 5,
        parser: FrameStreamParser | None = None,
    ) -> Iterator[Frame]:
        """Yield frames, raising TimeoutError after consecutive timeouts or empty reads.

        A non-empty read resets the count. Pass None for no limit. With a limit
        enabled, timeout_ms must be positive so each USB read can return in time.
        Non-timeout USB errors (such as a reported disconnect) propagate directly.

        Supply a parser for this camera's configuration to inspect its counters.
        Use a fresh parser for a new stream; a reused parser retains buffered
        bytes and counters.
        """
        if max_consecutive_timeouts is not None:
            if max_consecutive_timeouts < 1:
                raise ValueError("max_consecutive_timeouts must be positive or None")
            if timeout_ms < 1:
                raise ValueError("timeout_ms must be positive when the timeout limit is enabled")

        if parser is None:
            parser = FrameStreamParser(self.config)
        elif parser.config != self.config:
            raise ValueError("parser configuration must match the camera configuration")
        if not self._streaming:
            self.start_stream()

        discard_left = self.config.clean_chunks if discard_initial else 0
        chunk_size = self.config.read_chunk_size
        consecutive_timeouts = 0

        while True:
            timeout_error = None
            try:
                chunk = self.read(chunk_size, timeout_ms=timeout_ms)
            except usb.core.USBTimeoutError as exc:
                chunk = b""
                timeout_error = exc
            if not chunk:
                consecutive_timeouts += 1
                if (
                    max_consecutive_timeouts is not None
                    and consecutive_timeouts >= max_consecutive_timeouts
                ):
                    raise TimeoutError(
                        f"Camera stream stalled after {consecutive_timeouts} consecutive "
                        "USB timeouts or empty reads"
                    ) from timeout_error
                continue
            consecutive_timeouts = 0
            if discard_left > 0:
                discard_left -= 1
                continue
            yield from parser.feed(chunk)
