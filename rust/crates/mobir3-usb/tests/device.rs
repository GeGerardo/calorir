use std::{
    cell::RefCell,
    collections::VecDeque,
    io,
    rc::Rc,
    time::{Duration, Instant},
};

use mobir3_core::{
    FRAME_END_MAGIC, FRAME_START_MAGIC, FrameStreamParser, MeasureRange, Model, command,
};
use mobir3_usb::{BulkTransport, Device, Error, StreamConfig};

type Writes = Rc<RefCell<Vec<Vec<u8>>>>;

#[derive(Default)]
struct FakeUsb {
    writes: Writes,
    reads: VecDeque<Result<Vec<u8>, Error>>,
    buffer: Vec<u8>,
    short_write_at: Option<usize>,
}

impl BulkTransport for FakeUsb {
    fn write(&mut self, data: &[u8], _: Duration) -> Result<usize, Error> {
        let mut writes = self.writes.borrow_mut();
        writes.push(data.to_vec());
        Ok(data.len() - usize::from(self.short_write_at == Some(writes.len())))
    }

    fn read(&mut self, _: Duration) -> Result<&[u8], Error> {
        self.buffer = self.reads.pop_front().expect("unexpected USB read")?;
        Ok(&self.buffer)
    }
}

fn device(usb: FakeUsb) -> (Device<FakeUsb>, Writes) {
    let writes = usb.writes.clone();
    (
        Device::from_transport(usb, Model::Zc23a, Duration::from_secs(1)).unwrap(),
        writes,
    )
}

fn raw_frame() -> Vec<u8> {
    let size = Model::Zc23a.config().frame_size();
    let mut raw = vec![0; size];
    raw[..4].copy_from_slice(&FRAME_START_MAGIC);
    raw[64..66].copy_from_slice(&(-123_i16).to_le_bytes());
    raw[size - 2..].copy_from_slice(&FRAME_END_MAGIC);
    raw
}

#[test]
fn streams_signed_pixels_across_reads_and_sends_commands() {
    let raw = raw_frame();
    let usb = FakeUsb {
        reads: [
            Ok(vec![]),
            Ok(raw[..7680].to_vec()),
            Ok(vec![]),
            Ok(raw[7680..].to_vec()),
        ]
        .into(),
        ..FakeUsb::default()
    };
    let (mut camera, writes) = device(usb);
    let mut stream = camera
        .stream(StreamConfig {
            discard_initial: false,
            max_consecutive_timeouts: Some(2),
            ..StreamConfig::default()
        })
        .unwrap();
    assert_eq!(stream.next_frame().unwrap().y16[0], -123);
    stream.trigger_shutter().unwrap();
    stream.trigger_nuc().unwrap();
    stream.set_measure_range(MeasureRange::High).unwrap();
    stream.set_measure_range(MeasureRange::Low).unwrap();
    assert_eq!(stream.into_parser().dropped_bytes(), 0);
    camera.close().unwrap();
    assert_eq!(
        *writes.borrow(),
        [
            command::stop_stream().to_vec(),
            command::RAW_CMD_DEVICE_TYPE.to_vec(),
            command::start_stream().to_vec(),
            command::shutter().to_vec(),
            command::nuc().to_vec(),
            command::set_measure_range(MeasureRange::High).to_vec(),
            command::set_measure_range(MeasureRange::Low).to_vec(),
            command::stop_stream().to_vec(),
        ]
    );
}

#[test]
fn discards_startup_chunks_once_after_an_explicit_start() {
    let mut startup = raw_frame();
    startup[64..66].copy_from_slice(&999_i16.to_le_bytes());
    let mut reads = VecDeque::from([Ok(startup), Ok(vec![])]);
    reads.extend((1..Model::Zc23a.config().clean_chunks).map(|_| Ok(vec![0])));
    reads.extend([Ok(raw_frame()), Ok(raw_frame())]);
    let (mut camera, _) = device(FakeUsb {
        reads,
        ..FakeUsb::default()
    });
    camera.start_stream(false).unwrap();
    for _ in 0..2 {
        let mut stream = camera.stream(StreamConfig::default()).unwrap();
        assert_eq!(stream.next_frame().unwrap().y16[0], -123);
        assert_eq!(stream.parser().dropped_bytes(), 0);
    }
}

#[test]
fn validates_before_writing_and_expired_deadline_does_not_read() {
    let (mut camera, writes) = device(FakeUsb::default());
    let config = StreamConfig::default();
    assert!(matches!(
        camera.stream_with_parser(config, FrameStreamParser::new(Model::Zc23c)),
        Err(Error::InvalidConfig(_))
    ));
    assert!(matches!(
        camera.stream(StreamConfig {
            max_consecutive_timeouts: Some(0),
            ..config
        }),
        Err(Error::InvalidConfig(_))
    ));
    assert!(matches!(
        camera.stream(StreamConfig {
            read_timeout: Duration::ZERO,
            ..config
        }),
        Err(Error::InvalidConfig(_))
    ));
    assert!(writes.borrow().is_empty());
    let mut stream = camera.stream(config).unwrap();
    assert!(stream.next_frame_until(Instant::now()).unwrap().is_none());
}

#[test]
fn ends_iteration_on_stall_and_stops_on_drop() {
    let (mut camera, writes) = device(FakeUsb {
        reads: [Ok(vec![]), Ok(vec![])].into(),
        ..FakeUsb::default()
    });
    let mut stream = camera
        .stream(StreamConfig {
            max_consecutive_timeouts: Some(2),
            ..StreamConfig::default()
        })
        .unwrap();
    assert!(matches!(
        stream.next_frame(),
        Err(Error::StreamTimeout { consecutive: 2 })
    ));
    assert!(stream.next().is_none());
    drop(stream);
    assert!(!camera.is_streaming());
    drop(camera);
    assert_eq!(
        writes.borrow().last().unwrap().as_slice(),
        command::stop_stream()
    );
}

#[test]
fn propagates_disconnect_even_without_a_stall_limit() {
    let disconnect = Error::Usb {
        operation: "Bulk IN",
        source: io::Error::from(io::ErrorKind::ConnectionAborted),
    };
    let (mut camera, _) = device(FakeUsb {
        reads: [Ok(vec![]), Err(disconnect)].into(),
        ..FakeUsb::default()
    });
    let mut stream = camera
        .stream(StreamConfig {
            max_consecutive_timeouts: None,
            ..StreamConfig::default()
        })
        .unwrap();
    assert!(
        matches!(stream.next_frame(), Err(Error::Usb { source, .. }) if source.kind() == io::ErrorKind::ConnectionAborted)
    );
}

#[test]
fn attempts_to_stop_after_a_short_start_write() {
    let (mut camera, writes) = device(FakeUsb {
        short_write_at: Some(2),
        ..FakeUsb::default()
    });
    assert!(matches!(
        camera.start_stream(false),
        Err(Error::ShortWrite {
            expected: 17,
            actual: 16
        })
    ));
    assert!(!camera.is_streaming());
    drop(camera);
    assert_eq!(
        *writes.borrow(),
        [
            command::stop_stream(),
            command::start_stream(),
            command::stop_stream()
        ]
    );
}

#[cfg(target_os = "linux")]
#[test]
fn rejects_a_non_usb_file_descriptor() {
    let fd = std::fs::File::open("/dev/null").unwrap().into();
    assert!(matches!(
        mobir3_usb::Mobir3Device::open_fd(fd, None, Default::default()),
        Err(Error::Usb { .. })
    ));
}
