use std::{
    panic::{self, AssertUnwindSafe},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU32, Ordering},
        mpsc::{self, Receiver, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use mobir3_core::{MeasureRange, Model};
use mobir3_usb::{BulkTransport, Device, Mobir3Device, OpenOptions, StreamConfig};

use crate::{
    api::camera::{
        CameraCommand, CameraPhase, CameraSnapshot, Palette, PreviewFrame, PreviewOptions,
        StreamStats,
    },
    display::{FreezeMask, Renderer},
};

const READ_SLICE: Duration = Duration::from_millis(250);
const STARTUP_TIMEOUT: Duration = Duration::from_secs(15);
const STALL_TIMEOUT: Duration = Duration::from_secs(10);
const CLIENT_TIMEOUT: Duration = Duration::from_secs(60);
const STOP_TIMEOUT: Duration = Duration::from_secs(5);

static SESSION: Mutex<Option<Worker>> = Mutex::new(None);
static NEXT_ID: AtomicU32 = AtomicU32::new(1);

struct Worker {
    id: u32,
    thread: JoinHandle<()>,
    shared: Arc<Shared>,
    commands: SyncSender<CameraCommand>,
}

struct Shared {
    stop: AtomicBool,
    state: Mutex<State>,
}

struct State {
    status: CameraSnapshot,
    last_poll: Instant,
    options: PreviewOptions,
}

pub(crate) fn connect(palette: Palette, min_span: bool) -> Result<u32, String> {
    spawn_session(palette, min_span, || {
        Mobir3Device::open(OpenOptions::default())
    })
}

#[cfg(target_os = "android")]
pub(crate) fn connect_fd(
    fd: std::os::fd::OwnedFd,
    serial: Option<String>,
    palette: Palette,
    min_span: bool,
) -> Result<u32, String> {
    spawn_session(palette, min_span, move || {
        Mobir3Device::open_fd(fd, serial, OpenOptions::default())
    })
}

fn spawn_session(
    palette: Palette,
    min_span: bool,
    open: impl FnOnce() -> Result<Mobir3Device, mobir3_usb::Error> + Send + 'static,
) -> Result<u32, String> {
    let mut slot = SESSION.lock().unwrap();
    if let Some(worker) = slot.as_ref() {
        stop(worker)?;
        // The worker has already released USB when its thread finishes.
        let _ = slot.take().unwrap().thread.join();
    }
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let (commands, receiver) = mpsc::sync_channel(8);
    let shared = Arc::new(Shared {
        stop: AtomicBool::new(false),
        state: Mutex::new(State {
            status: CameraSnapshot {
                phase: CameraPhase::Connecting,
                model: None,
                error: None,
                preview: None,
                stats: StreamStats::default(),
            },
            last_poll: Instant::now(),
            options: PreviewOptions::auto(palette, min_span),
        }),
    });
    let worker_shared = Arc::clone(&shared);
    let thread = thread::Builder::new()
        .name("mobir3-camera".to_owned())
        .spawn(move || {
            let run = panic::catch_unwind(AssertUnwindSafe(|| {
                let camera = open()?;
                run_camera(camera, &receiver, &worker_shared)
            }));
            let error = match run {
                Ok(result) => result.err().map(|error| error.to_string()),
                Err(_) => Some("Camera worker stopped unexpectedly".to_owned()),
            };
            let mut state = worker_shared
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            state.status.phase = CameraPhase::Disconnected;
            state.status.error = error;
            state.status.preview = None;
        })
        .map_err(|error| error.to_string())?;
    *slot = Some(Worker {
        id,
        thread,
        shared,
        commands,
    });
    Ok(id)
}

fn stop(worker: &Worker) -> Result<(), String> {
    worker.shared.stop.store(true, Ordering::Relaxed);
    let deadline = Instant::now() + STOP_TIMEOUT;
    while !worker.thread.is_finished() {
        if Instant::now() >= deadline {
            return Err("The camera is still shutting down; try again shortly".to_owned());
        }
        thread::sleep(Duration::from_millis(10));
    }
    Ok(())
}

fn with_worker<T>(
    id: u32,
    operation: impl FnOnce(&Worker) -> Result<T, String>,
) -> Result<T, String> {
    let slot = SESSION.lock().unwrap();
    let worker = slot
        .as_ref()
        .filter(|worker| worker.id == id)
        .ok_or_else(|| "Camera session ended".to_owned())?;
    operation(worker)
}

pub(crate) fn disconnect(id: u32) -> Result<(), String> {
    with_worker(id, stop)
}

pub(crate) fn command(id: u32, command: CameraCommand) -> Result<(), String> {
    with_worker(id, |worker| {
        worker
            .commands
            .try_send(command)
            .map_err(|error| match error {
                mpsc::TrySendError::Full(_) => "Camera is busy; try again shortly".to_owned(),
                mpsc::TrySendError::Disconnected(_) => "Camera session ended".to_owned(),
            })
    })
}

pub(crate) fn set_preview_options(id: u32, options: PreviewOptions) -> Result<(), String> {
    with_worker(id, |worker| {
        let mut state = worker.shared.state.lock().unwrap();
        state.options = options;
        Ok(())
    })
}

pub(crate) fn poll(id: u32) -> Result<CameraSnapshot, String> {
    with_worker(id, |worker| {
        let mut state = worker.shared.state.lock().unwrap();
        state.last_poll = Instant::now();
        let status = &mut state.status;
        Ok(CameraSnapshot {
            phase: status.phase,
            model: status.model.clone(),
            error: status.error.clone(),
            preview: status.preview.take(),
            stats: status.stats.clone(),
        })
    })
}

fn run_camera<T: BulkTransport>(
    mut camera: Device<T>,
    commands: &Receiver<CameraCommand>,
    shared: &Shared,
) -> Result<(), Box<dyn std::error::Error>> {
    if shared.stop.load(Ordering::Relaxed) {
        return Ok(());
    }
    let model = match camera.model() {
        Model::Zc23a => "ZC23A",
        Model::Zc23b => "ZC23B",
        Model::Zc23c => "ZC23C",
    };
    shared.state.lock().unwrap().status.model = Some(model.to_owned());
    let mut stream = camera.stream(StreamConfig {
        max_consecutive_timeouts: None,
        ..StreamConfig::default()
    })?;
    let started = Instant::now();
    let mut first: Option<Instant> = None;
    let mut last: Option<Instant> = None;
    let mut mask = FreezeMask::default();
    let mut renderer = Renderer::default();
    let mut stats = StreamStats::default();
    let result = (|| -> Result<(), Box<dyn std::error::Error>> {
        while !shared.stop.load(Ordering::Relaxed) {
            let (last_poll, options) = {
                let state = shared.state.lock().unwrap();
                (state.last_poll, state.options)
            };
            if last_poll.elapsed() >= CLIENT_TIMEOUT {
                return Err("Preview client stopped responding".into());
            }
            if let Ok(command) = commands.try_recv() {
                match command {
                    CameraCommand::Shutter => stream.trigger_shutter()?,
                    CameraCommand::Nuc => stream.trigger_nuc()?,
                    CameraCommand::Low => stream.set_measure_range(MeasureRange::Low)?,
                    CameraCommand::High => stream.set_measure_range(MeasureRange::High)?,
                }
            }
            let frame = stream.next_frame_until(Instant::now() + READ_SLICE)?;
            let now = Instant::now();
            let Some(frame) = frame else {
                let (since, limit) =
                    last.map_or((started, STARTUP_TIMEOUT), |last| (last, STALL_TIMEOUT));
                if now.duration_since(since) >= limit {
                    return Err(format!(
                        "No valid frame received within {} seconds",
                        limit.as_secs()
                    )
                    .into());
                }
                continue;
            };
            let parser = stream.parser();
            if let Some(last) = last.replace(now) {
                stats.max_gap = stats.max_gap.max(now.duration_since(last).as_secs_f64());
            } else {
                stats.initial_dropped_bytes = parser.dropped_bytes();
                stats.initial_bad_end_markers = parser.bad_end_markers();
            }
            stats.frames = stats.frames.saturating_add(1);
            stats.seconds = now.duration_since(*first.get_or_insert(now)).as_secs_f64();
            if stats.seconds > 0.0 {
                stats.camera_fps = f64::from(stats.frames - 1) / stats.seconds;
            }
            let telemetry_available = frame.telemetry.is_some();
            let (image, flags, stuck) = mask.select(frame, now);
            let (min, max) = image
                .y16
                .iter()
                .fold((i16::MAX, i16::MIN), |(min, max), &value| {
                    (min.min(value), max.max(value))
                });
            let (rgba, display_window) = renderer.render(image, options);
            let preview = PreviewFrame {
                width: image.width as u32,
                height: image.height as u32,
                rgba,
                y16: image.y16.clone(),
                display_window,
                palette: options.palette,
                contrast_locked: options.locked.is_some(),
                min_y16: min,
                max_y16: max,
                reported_range: image
                    .telemetry
                    .and_then(|data| data.measure_range)
                    .map(|range| match range {
                        MeasureRange::Low => "Low".to_owned(),
                        MeasureRange::High => "High".to_owned(),
                    }),
                shutter_flags: telemetry_available.then_some(flags),
                stuck,
                telemetry_available,
            };
            update_parser_stats(&mut stats, parser);
            let mut state = shared.state.lock().unwrap();
            state.status.phase = CameraPhase::Streaming;
            if state.status.preview.replace(preview).is_some() {
                stats.ui_dropped_frames = stats.ui_dropped_frames.saturating_add(1);
            }
            state.status.stats = stats.clone();
        }
        Ok(())
    })();
    let parser = stream.into_parser();
    update_parser_stats(&mut stats, &parser);
    let close = camera.close();
    if result.is_err() || close.is_err() {
        stats.since_last_frame = last.map(|last| last.elapsed().as_secs_f64());
    }
    shared.state.lock().unwrap().status.stats = stats;
    result?;
    close?;
    Ok(())
}

fn update_parser_stats(stats: &mut StreamStats, parser: &mobir3_core::FrameStreamParser) {
    stats.stream_dropped_bytes = parser.dropped_bytes() - stats.initial_dropped_bytes;
    stats.stream_bad_end_markers = parser.bad_end_markers() - stats.initial_bad_end_markers;
}

#[cfg(test)]
mod tests {
    use std::{collections::VecDeque, io};

    use mobir3_core::{FRAME_END_MAGIC, FRAME_START_MAGIC, command};
    use mobir3_usb::Error;

    use super::*;

    struct FakeUsb<'a> {
        reads: VecDeque<Vec<u8>>,
        buffer: Vec<u8>,
        writes: &'a mut Vec<Vec<u8>>,
        fail_shutter: bool,
        stop_on_start: Option<&'a AtomicBool>,
    }

    impl BulkTransport for FakeUsb<'_> {
        fn write(&mut self, data: &[u8], _: Duration) -> Result<usize, Error> {
            self.writes.push(data.to_vec());
            if let Some(stop) = self.stop_on_start
                && data == command::start_stream()
            {
                stop.store(true, Ordering::Relaxed);
            }
            if self.fail_shutter && data == command::shutter() {
                return Ok(data.len() - 1);
            }
            Ok(data.len())
        }

        fn read(&mut self, _: Duration) -> Result<&[u8], Error> {
            self.buffer = self.reads.pop_front().ok_or_else(|| Error::Usb {
                operation: "Bulk IN",
                source: io::Error::from(io::ErrorKind::NotConnected),
            })?;
            Ok(&self.buffer)
        }
    }

    fn shared() -> Shared {
        Shared {
            stop: AtomicBool::new(false),
            state: Mutex::new(State {
                status: CameraSnapshot {
                    phase: CameraPhase::Connecting,
                    model: None,
                    error: None,
                    preview: None,
                    stats: StreamStats::default(),
                },
                last_poll: Instant::now(),
                options: PreviewOptions::auto(Palette::Gray, true),
            }),
        }
    }

    #[test]
    fn a_failed_control_write_ends_capture_and_stops_the_camera() {
        let mut writes = Vec::new();
        let fake = FakeUsb {
            reads: VecDeque::new(),
            buffer: Vec::new(),
            writes: &mut writes,
            fail_shutter: true,
            stop_on_start: None,
        };
        let camera = Device::from_transport(fake, Model::Zc23a, Duration::from_secs(1)).unwrap();
        let (sender, receiver) = mpsc::sync_channel(1);
        sender.send(CameraCommand::Shutter).unwrap();

        let error = run_camera(camera, &receiver, &shared()).unwrap_err();
        assert!(matches!(
            error.downcast_ref::<Error>(),
            Some(Error::ShortWrite { .. })
        ));
        assert_eq!(writes.last().unwrap().as_slice(), command::stop_stream());
    }

    #[test]
    fn a_stop_requested_during_startup_stops_the_stream_without_reading() {
        let mut writes = Vec::new();
        let shared = shared();
        let fake = FakeUsb {
            reads: VecDeque::new(),
            buffer: Vec::new(),
            writes: &mut writes,
            fail_shutter: false,
            stop_on_start: Some(&shared.stop),
        };
        let camera = Device::from_transport(fake, Model::Zc23a, Duration::from_secs(1)).unwrap();
        let (_sender, receiver) = mpsc::sync_channel(1);

        run_camera(camera, &receiver, &shared).unwrap();
        assert_eq!(writes[writes.len() - 2].as_slice(), command::start_stream());
        assert_eq!(writes.last().unwrap().as_slice(), command::stop_stream());
    }

    #[test]
    fn unread_previews_are_replaced_and_read_errors_keep_stats() {
        let model = Model::Zc23a;
        let mut frame = vec![0; model.config().frame_size()];
        frame[..4].copy_from_slice(&FRAME_START_MAGIC);
        frame[64..66].copy_from_slice(&(-42_i16).to_le_bytes());
        frame
            .last_chunk_mut::<2>()
            .unwrap()
            .copy_from_slice(&FRAME_END_MAGIC);
        let mut reads = VecDeque::from(vec![vec![0]; model.config().clean_chunks]);
        reads.extend([frame.clone(), frame]);
        let mut writes = Vec::new();
        let fake = FakeUsb {
            reads,
            buffer: Vec::new(),
            writes: &mut writes,
            fail_shutter: false,
            stop_on_start: None,
        };
        let camera = Device::from_transport(fake, model, Duration::from_secs(1)).unwrap();
        let (_sender, receiver) = mpsc::sync_channel(1);
        let shared = shared();

        assert!(
            run_camera(camera, &receiver, &shared)
                .unwrap_err()
                .to_string()
                .starts_with("Bulk IN:")
        );
        let state = shared.state.lock().unwrap();
        assert_eq!(state.status.stats.frames, 2);
        assert_eq!(state.status.stats.ui_dropped_frames, 1);
        assert!(state.status.stats.since_last_frame.is_some());
        assert_eq!(state.status.preview.as_ref().unwrap().min_y16, -42);
        assert_eq!(writes.last().unwrap().as_slice(), command::stop_stream());
    }
}
