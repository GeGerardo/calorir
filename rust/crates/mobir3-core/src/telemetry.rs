use crate::Model;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum MeasureRange {
    Low = 1,
    High = 2,
}

/// Range and raw shutter status reported for a ZC23A frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Telemetry {
    pub measure_range: Option<MeasureRange>,
    pub shutter_flags: u16,
}

impl Telemetry {
    /// The status word is zero; the image may still be repeated or unsettled.
    pub const fn is_live(self) -> bool {
        self.shutter_flags == 0
    }
}

/// Decode the verified ZC23A ParamLine layout from signed wire words.
pub fn decode_telemetry(param_line: &[i16], model: Model) -> Option<Telemetry> {
    if model != Model::Zc23a || param_line.len() <= 171 || param_line[0] as u16 != 0xAA55 {
        return None;
    }

    let measure_range = match param_line[76] {
        1 => Some(MeasureRange::Low),
        2 => Some(MeasureRange::High),
        _ => None,
    };
    Some(Telemetry {
        measure_range,
        shutter_flags: param_line[171] as u16,
    })
}
