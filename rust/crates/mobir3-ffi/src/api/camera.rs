use crate::session;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Palette {
    Inferno,
    Hot,
    Jet,
    Turbo,
    Gray,
}

pub enum CameraCommand {
    Shutter,
    Nuc,
    Low,
    High,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum CameraPhase {
    Connecting,
    Streaming,
    Disconnected,
}

pub struct PreviewFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
    pub min_y16: i16,
    pub max_y16: i16,
    pub reported_range: Option<String>,
    pub shutter_flags: Option<u16>,
    pub stuck: bool,
    pub telemetry_available: bool,
}

#[derive(Default, Clone)]
pub struct StreamStats {
    pub frames: u32,
    pub seconds: f64,
    pub camera_fps: f64,
    pub max_gap: f64,
    pub since_last_frame: Option<f64>,
    pub initial_dropped_bytes: u64,
    pub initial_bad_end_markers: u64,
    pub stream_dropped_bytes: u64,
    pub stream_bad_end_markers: u64,
    pub ui_dropped_frames: u32,
}

pub struct CameraSnapshot {
    pub phase: CameraPhase,
    pub model: Option<String>,
    pub error: Option<String>,
    pub preview: Option<PreviewFrame>,
    pub stats: StreamStats,
}

pub fn connect(palette: Palette, min_span: bool) -> Result<u32, String> {
    session::connect(palette, min_span)
}

pub fn disconnect(session_id: u32) -> Result<(), String> {
    session::disconnect(session_id)
}

pub fn poll_camera(session_id: u32) -> Result<CameraSnapshot, String> {
    session::poll(session_id)
}

pub fn send_command(session_id: u32, command: CameraCommand) -> Result<(), String> {
    session::command(session_id, command)
}

pub fn set_preview_options(
    session_id: u32,
    palette: Palette,
    min_span: bool,
) -> Result<(), String> {
    session::set_preview_options(session_id, palette, min_span)
}
