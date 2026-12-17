use std::{
    env,
    error::Error,
    fmt::Display,
    io,
    process::ExitCode,
    str::FromStr,
    time::{Duration, Instant},
};

use mobir3_core::{Frame, FrameStreamParser, MeasureRange, Model, Telemetry};
use mobir3_usb::{FrameStream, Mobir3Device, NusbTransport, OpenOptions, StreamConfig};

const USAGE: &str = "Usage: mobir3-probe [--frames N | --duration SECS] [options]

Capture one frame by default, or stream for the requested frame count or duration.
Options:
  --model ZC23A|ZC23B|ZC23C    Override serial-based model selection
  --interface N --alt N        Select USB interface and alternate setting
  --ep-in N --ep-out N         Select bulk addresses (decimal or 0x hex)
  --discard-initial            Discard model-specific startup chunks
  --no-discard-initial         Parse immediately (default)
  --timeout-ms N               USB read timeout (default: 2000)
  --max-timeouts N              Consecutive empty reads allowed before error (default: 5)
  --shutter-at N --nuc-at N     Send command after receiving frame N
  --high-at N --low-at N        Switch range after receiving frame N
  -h, --help                   Show this help";

struct Options {
    open: OpenOptions,
    stream: StreamConfig,
    frames: Option<usize>,
    duration: Option<Duration>,
    actions: Vec<(usize, Action)>,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Action {
    Shutter,
    Nuc,
    High,
    Low,
}

impl Action {
    fn send(self, stream: &mut FrameStream<'_, NusbTransport>) -> Result<(), mobir3_usb::Error> {
        match self {
            Self::Shutter => stream.trigger_shutter(),
            Self::Nuc => stream.trigger_nuc(),
            Self::High => stream.set_measure_range(MeasureRange::High),
            Self::Low => stream.set_measure_range(MeasureRange::Low),
        }
    }
}

fn positive<T: FromStr + Default + PartialEq>(value: &str, flag: &str) -> Result<T, String> {
    value
        .parse()
        .ok()
        .filter(|n| *n != T::default())
        .ok_or_else(|| format!("{flag} expects a positive integer"))
}

fn usb_number(value: &str, flag: &str) -> Result<u8, String> {
    value
        .strip_prefix("0x")
        .or_else(|| value.strip_prefix("0X"))
        .map_or_else(|| value.parse(), |hex| u8::from_str_radix(hex, 16))
        .map_err(|_| format!("{flag} expects a USB byte (0–255 or 0x00–0xff)"))
}

impl Options {
    fn parse(mut args: impl Iterator<Item = String>) -> Result<Option<Self>, String> {
        let mut options = Self {
            open: OpenOptions::default(),
            stream: StreamConfig {
                discard_initial: false,
                ..StreamConfig::default()
            },
            frames: None,
            duration: None,
            actions: Vec::new(),
        };
        while let Some(flag) = args.next() {
            match flag.as_str() {
                "-h" | "--help" => return Ok(None),
                "--discard-initial" => options.stream.discard_initial = true,
                "--no-discard-initial" => options.stream.discard_initial = false,
                _ => {
                    let value = args
                        .next()
                        .ok_or_else(|| format!("missing value or unknown option: {flag}"))?;
                    options.set(&flag, &value)?;
                }
            }
        }
        if options.frames.is_some() && options.duration.is_some() {
            return Err("choose either --frames or --duration".to_owned());
        }
        if options.duration.is_none() {
            let frames = options.frames.get_or_insert(1);
            if options.actions.iter().any(|(at, _)| at >= frames) {
                return Err("control commands must be scheduled before the final frame".to_owned());
            }
        }
        options.actions.sort_by_key(|(at, _)| *at);
        Ok(Some(options))
    }

    fn set(&mut self, flag: &str, value: &str) -> Result<(), String> {
        match flag {
            "--model" => {
                self.open.model_override = Some(match value.to_ascii_uppercase().as_str() {
                    "ZC23A" => Model::Zc23a,
                    "ZC23B" => Model::Zc23b,
                    "ZC23C" => Model::Zc23c,
                    _ => return Err("--model expects ZC23A, ZC23B, or ZC23C".to_owned()),
                })
            }
            "--interface" => self.open.interface = usb_number(value, flag)?,
            "--alt" => self.open.alt_setting = usb_number(value, flag)?,
            "--ep-in" => self.open.ep_in = usb_number(value, flag)?,
            "--ep-out" => self.open.ep_out = usb_number(value, flag)?,
            "--frames" => self.frames = Some(positive(value, flag)?),
            "--duration" => {
                let seconds = positive(value, flag)?;
                let duration = Duration::from_secs(seconds);
                Instant::now()
                    .checked_add(duration)
                    .ok_or("--duration is too large")?;
                self.duration = Some(duration);
            }
            "--timeout-ms" => {
                self.stream.read_timeout = Duration::from_millis(positive(value, flag)?)
            }
            "--max-timeouts" => self.stream.max_consecutive_timeouts = Some(positive(value, flag)?),
            "--shutter-at" => self.actions.push((positive(value, flag)?, Action::Shutter)),
            "--nuc-at" => self.actions.push((positive(value, flag)?, Action::Nuc)),
            "--high-at" => self.actions.push((positive(value, flag)?, Action::High)),
            "--low-at" => self.actions.push((positive(value, flag)?, Action::Low)),
            _ => return Err(format!("unknown option: {flag}")),
        }
        Ok(())
    }
}

#[derive(Default)]
struct Stats {
    frames: usize,
    first: Option<Instant>,
    last: Option<Instant>,
    max_gap: Duration,
    initial_sync: (u64, u64),
}

impl Stats {
    fn record(&mut self, now: Instant, parser: &FrameStreamParser) {
        if let Some(last) = self.last {
            self.max_gap = self.max_gap.max(now - last);
        } else {
            self.first = Some(now);
            self.initial_sync = (parser.dropped_bytes(), parser.bad_end_markers());
        }
        self.last = Some(now);
        self.frames += 1;
    }

    fn report(&self, parser: &FrameStreamParser, failed: bool) {
        let span = self
            .last
            .zip(self.first)
            .map_or(0.0, |(last, first)| (last - first).as_secs_f64());
        let fps = if span > 0.0 {
            (self.frames - 1) as f64 / span
        } else {
            0.0
        };
        print!(
            "Stream stats: {} frames | span={span:.2}s | {fps:.2} FPS | max_gap={:.3}s",
            self.frames,
            self.max_gap.as_secs_f64()
        );
        if failed && let Some(last) = self.last {
            print!(" | since_last_frame={:.3}s", last.elapsed().as_secs_f64());
        }
        for (name, total, initial) in [
            ("dropped_bytes", parser.dropped_bytes(), self.initial_sync.0),
            (
                "bad_end_markers",
                parser.bad_end_markers(),
                self.initial_sync.1,
            ),
        ] {
            print!(" | {name}={total}");
            if self.frames > 0 {
                print!(" (init={initial}, stream={})", total - initial);
            }
        }
        println!();
    }
}

fn summarize_frame(frame: &Frame, elapsed: Duration) {
    let min = frame.y16.iter().min().unwrap_or(&0);
    let max = frame.y16.iter().max().unwrap_or(&0);
    let mean =
        frame.y16.iter().map(|&pixel| f64::from(pixel)).sum::<f64>() / frame.y16.len() as f64;
    println!(
        "First frame in {:.3}s | header={:02x?} | Y16 min={min} max={max} mean={mean:.1}",
        elapsed.as_secs_f64(),
        &frame.header[..8]
    );
}

fn capture(
    options: &Options,
    stream: &mut FrameStream<'_, NusbTransport>,
    stats: &mut Stats,
    started: Instant,
) -> Result<(), Box<dyn Error>> {
    let mut previous: Option<Option<Telemetry>> = None;
    let mut actions = options.actions.iter().peekable();
    let mut end = None;
    while options.frames != Some(stats.frames) {
        let frame_deadline = Instant::now() + Duration::from_secs(15);
        let deadline = end.map_or(frame_deadline, |end: Instant| end.min(frame_deadline));
        let Some(frame) = stream.next_frame_until(deadline)? else {
            if end == Some(deadline) {
                break;
            }
            return Err(io::Error::new(
                io::ErrorKind::TimedOut,
                "no valid frame received within 15 seconds",
            )
            .into());
        };
        let now = Instant::now();
        stats.record(now, stream.parser());
        if stats.frames == 1 {
            summarize_frame(&frame, now - started);
            end = options
                .duration
                .map(|duration| now.checked_add(duration).ok_or("--duration is too large"))
                .transpose()?;
        }
        if previous != Some(frame.telemetry) {
            println!("Frame {} telemetry: {:?}", stats.frames, frame.telemetry);
            previous = Some(frame.telemetry);
        }
        while let Some(&(at, action)) = actions.next_if(|(at, _)| *at == stats.frames) {
            action.send(stream)?;
            println!("Sent {action:?} after frame {at}");
        }
    }
    if let Some((at, action)) = actions.next() {
        return Err(format!("stream ended before {action:?} scheduled after frame {at}").into());
    }
    Ok(())
}

fn run(options: Options) -> Result<(), Box<dyn Error>> {
    let mut camera = Mobir3Device::open(options.open)?;
    let geometry = camera.config();
    let model = match camera.model() {
        Model::Zc23a => "ZC23A",
        Model::Zc23b => "ZC23B",
        Model::Zc23c => "ZC23C",
    };
    let serial = if camera.serial().is_some() {
        "available"
    } else {
        "unavailable"
    };
    println!(
        "Connected 0525:A4A0 | {model} | {}×{} | {} bytes/frame | USB serial {serial}",
        geometry.ir_width,
        geometry.ir_height,
        geometry.frame_size()
    );
    let started = Instant::now();
    let mut stats = Stats::default();
    let mut stream = camera.stream(options.stream)?;
    let result = capture(&options, &mut stream, &mut stats, started);
    stats.report(&stream.into_parser(), result.is_err());
    let close = camera.close();
    result?;
    close?;
    Ok(())
}

fn fail(error: impl Display, code: u8) -> ExitCode {
    eprintln!("ERROR: {error}");
    ExitCode::from(code)
}

fn main() -> ExitCode {
    match Options::parse(env::args().skip(1)) {
        Ok(Some(options)) => match run(options) {
            Ok(()) => ExitCode::SUCCESS,
            Err(error) => fail(error, 1),
        },
        Ok(None) => {
            println!("{USAGE}");
            ExitCode::SUCCESS
        }
        Err(error) => fail(format_args!("{error}\n{USAGE}"), 2),
    }
}
