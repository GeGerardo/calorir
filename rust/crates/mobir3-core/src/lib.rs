//! USB-independent command framing, frame parsing, and telemetry for MobIR 3.0.

pub mod command;
mod crc;
mod model;
mod parser;
mod telemetry;

pub use crc::guide_crc32;
pub use model::{Model, ModelConfig, detect_model_from_serial};
pub use parser::{FRAME_END_MAGIC, FRAME_START_MAGIC, Frame, FrameStreamParser};
pub use telemetry::{MeasureRange, Telemetry, decode_telemetry};
