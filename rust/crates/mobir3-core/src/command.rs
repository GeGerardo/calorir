//! Command IDs and builders for the Guide USB wire format.

use std::num::TryFromIntError;

use crate::{MeasureRange, guide_crc32};

pub const USB_VID: u16 = 0x0525;
pub const USB_PID: u16 = 0xA4A0;
pub const DEFAULT_INTERFACE: u8 = 0;
pub const DEFAULT_ALT_SETTING: u8 = 0;
pub const EP_OUT: u8 = 0x02;
pub const EP_IN: u8 = 0x82;

pub const STX: u8 = 0x02;
pub const ETX: u8 = 0x03;
pub const RAW_CMD_DEVICE_TYPE: [u8; 6] = [0xff, 0x55, 0x02, 0x00, 0xee, 0x20];

pub const CMD_STOP_USB: [u8; 2] = [0x02, 0x00];
pub const CMD_RESET: [u8; 2] = [0x13, 0x00];
pub const CMD_SHUTTER: [u8; 2] = [0x15, 0x00];
pub const CMD_NUC: [u8; 2] = CMD_SHUTTER;
pub const CMD_EXPORT: [u8; 2] = [0x3b, 0x00];
pub const CMD_EXPORT_STATE: [u8; 2] = [0x3e, 0x00];
pub const CMD_GUOGAI: [u8; 2] = [0x5a, 0x00];
pub const CMD_SET_MEASURE_RANGE: [u8; 2] = [0x20, 0x01];

const HEADER_SIZE: usize = 12;

fn command_header(id: [u8; 2], length: u32, crc: u32) -> [u8; HEADER_SIZE] {
    let mut header = [STX, id[0], id[1], 0, 0, 0, 0, 0, 0, 0, 0, 0];
    header[4..8].copy_from_slice(&length.to_le_bytes());
    header[8..].copy_from_slice(&crc.to_le_bytes());
    header
}

/// Wrap a payload in the Guide command envelope. The length must fit in a `u32`.
pub fn build_command(id: [u8; 2], payload: &[u8]) -> Result<Vec<u8>, TryFromIntError> {
    let length = u32::try_from(payload.len())?;
    let mut command = Vec::with_capacity(payload.len().saturating_add(HEADER_SIZE + 1));
    command.extend_from_slice(&command_header(id, length, guide_crc32(payload)));
    command.extend_from_slice(payload);
    command.push(ETX);
    Ok(command)
}

/// Build a command with a single little-endian `i32` payload.
pub fn build_int_command(id: [u8; 2], value: i32) -> [u8; 17] {
    let payload = value.to_le_bytes();
    let mut command = [0; 17];
    command[..HEADER_SIZE].copy_from_slice(&command_header(id, 4, guide_crc32(&payload)));
    command[HEADER_SIZE..16].copy_from_slice(&payload);
    command[16] = ETX;
    command
}

pub fn stop_stream() -> [u8; 17] {
    build_int_command(CMD_STOP_USB, 0)
}

pub fn start_stream() -> [u8; 17] {
    build_int_command(CMD_EXPORT_STATE, 0)
}

pub fn reset() -> [u8; 17] {
    build_int_command(CMD_RESET, 0)
}

pub fn shutter() -> [u8; 17] {
    build_int_command(CMD_SHUTTER, 2)
}

pub fn nuc() -> [u8; 17] {
    build_int_command(CMD_NUC, 3)
}

pub fn set_measure_range(range: MeasureRange) -> [u8; 17] {
    build_int_command(CMD_SET_MEASURE_RANGE, range as i32)
}

pub fn export_calibration(range: MeasureRange) -> [u8; 17] {
    build_int_command(CMD_EXPORT, range as i32)
}

pub fn export_flat_field() -> [u8; 17] {
    build_int_command(CMD_GUOGAI, 0)
}
