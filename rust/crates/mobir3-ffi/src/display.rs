use std::time::{Duration, Instant};

use mobir3_core::Frame;

use crate::api::camera::{DisplayWindow, Palette, PreviewOptions};

// Generated from OpenCV color maps in RGBA byte order. See app/THIRD_PARTY_NOTICES.md.
const PALETTES: &[u8; 4 * 256 * 4] = include_bytes!("palettes.rgba");

impl Palette {
    pub(crate) fn rgba(self, value: u8) -> [u8; 4] {
        let table = match self {
            Self::Inferno => 0,
            Self::Hot => 1,
            Self::Jet => 2,
            Self::Turbo => 3,
            Self::Gray => return [value, value, value, 255],
            Self::BlackHot => return [255 - value, 255 - value, 255 - value, 255],
        };
        let offset = (table * 256 + usize::from(value)) * 4;
        PALETTES[offset..][..4].try_into().unwrap()
    }
}

#[derive(Default)]
pub(crate) struct Renderer {
    scratch: Vec<i16>,
}

impl Renderer {
    pub(crate) fn render(
        &mut self,
        frame: &Frame,
        options: PreviewOptions,
    ) -> (Vec<u8>, DisplayWindow) {
        let window = options
            .locked
            .unwrap_or_else(|| self.auto_window(frame, options));
        let gain = (255.0 / (window.high - window.low)) as f32;
        let rgba = frame
            .y16
            .iter()
            .flat_map(|&pixel| {
                let value = if (window.high - window.low - 64.0).abs() < 1e-10 {
                    let centered =
                        (f64::from(pixel) - (window.low + window.high) / 2.0).clamp(-32.0, 32.0);
                    (centered / 64.0 + 0.5) * 255.0
                } else {
                    f64::from((f32::from(pixel) - window.low as f32) * gain)
                };
                options.palette.rgba(value.clamp(0.0, 255.0) as u8)
            })
            .collect();
        (rgba, window)
    }

    fn auto_window(&mut self, frame: &Frame, options: PreviewOptions) -> DisplayWindow {
        self.scratch.clear();
        if let Some(crop) = options.crop.filter(|_| {
            frame.width > 0 && frame.height > 0 && frame.y16.len() == frame.width * frame.height
        }) {
            let left = (crop.left as usize).min(frame.width - 1);
            let right = (crop.right as usize).clamp(left + 1, frame.width);
            let top = (crop.top as usize).min(frame.height - 1);
            let bottom = (crop.bottom as usize).clamp(top + 1, frame.height);
            for row in frame.y16.chunks_exact(frame.width).take(bottom).skip(top) {
                self.scratch.extend_from_slice(&row[left..right]);
            }
        } else {
            self.scratch.extend_from_slice(&frame.y16);
        }
        if self.scratch.is_empty() {
            return DisplayWindow {
                low: 0.0,
                high: 1.0,
            };
        }
        let low = percentile(&mut self.scratch, 0.01);
        let high = percentile(&mut self.scratch, 0.99);
        if options.min_span && high - low < 64.0 {
            let midpoint = (low + high) / 2.0;
            return DisplayWindow {
                low: midpoint - 32.0,
                high: midpoint + 32.0,
            };
        }
        DisplayWindow {
            low,
            high: if high == low { low + 1.0 } else { high },
        }
    }
}

fn percentile(pixels: &mut [i16], quantile: f64) -> f64 {
    let rank = (pixels.len() - 1) as f64 * quantile;
    let index = rank.floor() as usize;
    let (_, value, higher) = pixels.select_nth_unstable(index);
    let value = f64::from(*value);
    let fraction = rank.fract();
    if fraction == 0.0 {
        return value;
    }
    let next = f64::from(*higher.iter().min().unwrap());
    value + (next - value) * fraction
}

#[derive(Default)]
pub(crate) struct FreezeMask {
    last_normal: Option<Frame>,
    started: Option<Instant>,
    incoming: Option<Frame>,
}

impl FreezeMask {
    pub(crate) fn select(&mut self, frame: Frame, now: Instant) -> (&Frame, u16, bool) {
        match frame.telemetry {
            Some(status) if status.is_live() => {
                self.started = None;
                self.incoming = None;
                (self.last_normal.insert(frame), 0, false)
            }
            Some(status) => {
                let started = *self.started.get_or_insert(now);
                let stuck = now.duration_since(started) >= Duration::from_secs(5);
                let image = match (&self.last_normal, stuck) {
                    (Some(last_normal), false) => last_normal,
                    _ => self.incoming.insert(frame),
                };
                (image, status.shutter_flags, stuck)
            }
            None => (self.incoming.insert(frame), 0, false),
        }
    }
}

#[cfg(test)]
mod tests {
    use mobir3_core::{MeasureRange, Telemetry};

    use super::*;

    #[test]
    fn signed_counts_and_minimum_span_match_python_viewer() {
        let mut renderer = Renderer::default();
        for (samples, min_span, expected) in [
            ([-55, -50, -45], true, [107, 127, 147]),
            ([-55, -50, -45], false, [0, 127, 255]),
            ([-50; 3], true, [127; 3]),
            ([-50; 3], false, [0; 3]),
        ] {
            let actual = renderer
                .render(
                    &sample_frame(&samples),
                    PreviewOptions::auto(Palette::Gray, min_span),
                )
                .0;
            let expected = expected.map(|value| [value, value, value, 255]).concat();
            assert_eq!(actual, expected);
        }
    }

    #[test]
    fn palette_bytes_match_python_viewer() {
        // Python _render_y16(scale=1) for [-55, -50, -45], converted to RGBA.
        let mut renderer = Renderer::default();
        let pixels = [-55, -50, -45];
        for (palette, auto, floor) in [
            (
                Palette::Inferno,
                [[0, 0, 4], [186, 54, 85], [252, 255, 164]],
                [[155, 41, 100], [186, 54, 85], [213, 74, 65]],
            ),
            (
                Palette::Hot,
                [[0, 0, 0], [255, 62, 0], [255, 255, 255]],
                [[255, 13, 0], [255, 62, 0], [255, 112, 0]],
            ),
            (
                Palette::Jet,
                [[0, 0, 128], [126, 255, 130], [128, 0, 0]],
                [[46, 255, 210], [126, 255, 130], [206, 255, 50]],
            ),
            (
                Palette::Turbo,
                [[48, 18, 59], [161, 253, 61], [122, 4, 3]],
                [[89, 251, 115], [161, 253, 61], [212, 231, 53]],
            ),
        ] {
            for (min_span, expected) in [(false, auto), (true, floor)] {
                assert_eq!(
                    renderer
                        .render(
                            &sample_frame(&pixels),
                            PreviewOptions::auto(palette, min_span)
                        )
                        .0,
                    expected.map(|[r, g, b]| [r, g, b, 255]).concat()
                );
            }
        }
    }

    fn sample_frame(samples: &[i16]) -> Frame {
        Frame {
            width: samples.len(),
            y16: samples.to_vec(),
            ..frame(0, MeasureRange::Low, 0)
        }
    }

    #[test]
    fn crop_excludes_outliers_and_lock_reuses_the_effective_window() {
        use crate::api::camera::SensorCrop;
        let mut renderer = Renderer::default();
        let frame = sample_frame(&[-1000, -55, -50, -45, 1000]);
        let mut options = PreviewOptions::auto(Palette::Gray, true);
        options.crop = Some(SensorCrop {
            left: 1,
            top: 0,
            right: 4,
            bottom: 1,
        });
        let (rgba, window) = renderer.render(&frame, options);
        assert_eq!((window.low, window.high), (-82.0, -18.0));
        options.locked = Some(window);
        options.min_span = false;
        options.crop = None;
        assert_eq!(renderer.render(&frame, options).0, rgba);
        options.palette = Palette::BlackHot;
        let inverted = renderer.render(&frame, options).0;
        assert_eq!(inverted[8], 255 - rgba[8]);
        options.locked = None;
        assert!(renderer.render(&sample_frame(&[]), options).0.is_empty());
    }

    fn frame(count: i16, range: MeasureRange, flags: u16) -> Frame {
        Frame {
            header: [0; 64],
            width: 1,
            height: 1,
            y16: vec![count],
            vis: Vec::new(),
            param_line: Vec::new(),
            telemetry: Some(Telemetry {
                measure_range: Some(range),
                shutter_flags: flags,
            }),
        }
    }

    #[test]
    fn shutter_hold_expires_and_recovers() {
        let mut mask = FreezeMask::default();
        let time = Instant::now();
        let (image, flags, stuck) = mask.select(frame(-50, MeasureRange::Low, 0), time);
        assert_eq!((image.y16[0], flags, stuck), (-50, 0, false));
        let (image, flags, stuck) = mask.select(frame(30, MeasureRange::High, 5), time);
        assert_eq!((image.y16[0], flags, stuck), (-50, 5, false));
        assert_eq!(
            image.telemetry.unwrap().measure_range,
            Some(MeasureRange::Low)
        );
        let (image, flags, stuck) = mask.select(
            frame(30, MeasureRange::High, 5),
            time + Duration::from_secs(5),
        );
        assert_eq!((image.y16[0], flags, stuck), (30, 5, true));
        let (image, flags, stuck) = mask.select(
            frame(28, MeasureRange::High, 0),
            time + Duration::from_secs(6),
        );
        assert_eq!((image.y16[0], flags, stuck), (28, 0, false));
    }
}
