#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Model {
    Zc23a,
    Zc23b,
    Zc23c,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ModelConfig {
    pub ir_width: usize,
    pub ir_height: usize,
    pub vis_width: usize,
    pub vis_height: usize,
    pub param_size: usize,
    pub read_chunk_size: usize,
    pub clean_chunks: usize,
    pub package_low_size: usize,
    pub package_high_size: usize,
}

impl ModelConfig {
    pub const HEADER_SIZE: usize = 64;

    pub const fn y16_size(self) -> usize {
        self.ir_width * self.ir_height * 2
    }

    pub const fn vis_size(self) -> usize {
        self.vis_width * self.vis_height * 3 / 2
    }

    pub const fn frame_size(self) -> usize {
        Self::HEADER_SIZE + self.y16_size() + self.vis_size() + self.param_size + 2
    }
}

impl Model {
    pub const fn config(self) -> ModelConfig {
        match self {
            Self::Zc23a => ModelConfig {
                ir_width: 256,
                ir_height: 192,
                vis_width: 0,
                vis_height: 0,
                param_size: 1_470,
                read_chunk_size: 7_680,
                clean_chunks: 52,
                package_low_size: 748_558,
                package_high_size: 885_758,
            },
            Self::Zc23b => ModelConfig {
                ir_width: 256,
                ir_height: 192,
                vis_width: 800,
                vis_height: 600,
                param_size: 1_342,
                read_chunk_size: 65_536,
                clean_chunks: 50,
                package_low_size: 748_558,
                package_high_size: 885_758,
            },
            Self::Zc23c => ModelConfig {
                ir_width: 120,
                ir_height: 90,
                vis_width: 0,
                vis_height: 0,
                param_size: 1_374,
                read_chunk_size: 4_608,
                clean_chunks: 20,
                package_low_size: 211_630,
                package_high_size: 326_130,
            },
        }
    }
}

/// Detect the model by its ASCII serial prefix, defaulting to ZC23A.
pub fn detect_model_from_serial(serial: Option<&str>) -> Model {
    let prefix = serial.and_then(|serial| serial.as_bytes().first_chunk::<5>());
    match prefix.map(|prefix| prefix.to_ascii_uppercase()) {
        Some(prefix) if prefix == *b"ZC23B" => Model::Zc23b,
        Some(prefix) if prefix == *b"ZC23C" => Model::Zc23c,
        _ => Model::Zc23a,
    }
}
