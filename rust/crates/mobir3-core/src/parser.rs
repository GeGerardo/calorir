use crate::{Model, ModelConfig, Telemetry, decode_telemetry};

pub const FRAME_START_MAGIC: [u8; 4] = [0x66, 0xbb, 0xff, 0xff];
pub const FRAME_END_MAGIC: [u8; 2] = [0x77, 0xcc];

#[derive(Debug, PartialEq, Eq)]
pub struct Frame {
    pub header: [u8; ModelConfig::HEADER_SIZE],
    pub width: usize,
    pub height: usize,
    /// Row-major signed shutter-referenced counts.
    pub y16: Vec<i16>,
    pub vis: Vec<u8>,
    pub param_line: Vec<i16>,
    pub telemetry: Option<Telemetry>,
}

/// Parses an arbitrarily chunked stream. Use a fresh parser for a new stream.
pub struct FrameStreamParser {
    model: Model,
    buffer: Vec<u8>,
    cursor: usize,
    dropped_bytes: u64,
    bad_end_markers: u64,
}

impl FrameStreamParser {
    pub fn new(model: Model) -> Self {
        Self {
            model,
            buffer: Vec::new(),
            cursor: 0,
            dropped_bytes: 0,
            bad_end_markers: 0,
        }
    }

    pub fn dropped_bytes(&self) -> u64 {
        self.dropped_bytes
    }

    pub fn model(&self) -> Model {
        self.model
    }

    pub fn bad_end_markers(&self) -> u64 {
        self.bad_end_markers
    }

    /// Append without scanning or dropping unread bytes. Drain regularly to bound memory use.
    pub fn push(&mut self, chunk: &[u8]) {
        self.buffer.drain(..self.cursor);
        self.cursor = 0;
        self.buffer.extend_from_slice(chunk);
    }

    pub fn next_frame(&mut self) -> Option<Frame> {
        let config = self.model.config();
        let size = config.frame_size();
        while self.buffer.len() - self.cursor >= size {
            let unread = &self.buffer[self.cursor..];
            let Some(start) = unread
                .windows(FRAME_START_MAGIC.len())
                .position(|window| window == FRAME_START_MAGIC)
            else {
                // A prefix of the sync marker may cross the next chunk boundary.
                self.skip(unread.len() - (FRAME_START_MAGIC.len() - 1));
                return None;
            };
            self.skip(start);
            let raw = self.buffer[self.cursor..].get(..size)?;
            if !raw.ends_with(&FRAME_END_MAGIC) {
                // Resume the search after the first word of the false marker.
                self.skip(2);
                self.bad_end_markers += 1;
                continue;
            }
            self.cursor += size;
            return Some(self.decode_frame(config, raw));
        }
        None
    }

    /// Append a chunk and iterate over all complete frames, including queued frames.
    pub fn feed(&mut self, chunk: &[u8]) -> impl Iterator<Item = Frame> + '_ {
        self.push(chunk);
        std::iter::from_fn(|| self.next_frame())
    }

    fn skip(&mut self, count: usize) {
        self.cursor += count;
        self.dropped_bytes += count as u64;
    }

    fn decode_frame(&self, config: ModelConfig, raw: &[u8]) -> Frame {
        let (header, payload) = raw.split_first_chunk().expect("frame has a full header");
        let (y16, payload) = payload.split_at(config.y16_size());
        let (vis, payload) = payload.split_at(config.vis_size());
        let param_line = signed_words(&payload[..config.param_size]);
        Frame {
            header: *header,
            width: config.ir_width,
            height: config.ir_height,
            y16: signed_words(y16),
            vis: vis.to_vec(),
            telemetry: decode_telemetry(&param_line, self.model),
            param_line,
        }
    }
}

fn signed_words(bytes: &[u8]) -> Vec<i16> {
    bytes
        .as_chunks::<2>()
        .0
        .iter()
        .copied()
        .map(i16::from_le_bytes)
        .collect()
}
