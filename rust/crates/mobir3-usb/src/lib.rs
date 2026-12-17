//! Blocking MobIR 3.0 USB capture and controls.

mod error;
mod transport;

use std::{
    iter::FusedIterator,
    thread,
    time::{Duration, Instant},
};

use mobir3_core::{Frame, FrameStreamParser, MeasureRange, Model, ModelConfig, command};

pub use error::Error;
pub use transport::{BulkTransport, NusbTransport};

#[derive(Debug, Clone, Copy)]
pub struct OpenOptions {
    pub interface: u8,
    pub alt_setting: u8,
    pub ep_out: u8,
    pub ep_in: u8,
    pub model_override: Option<Model>,
    pub write_timeout: Duration,
}

impl Default for OpenOptions {
    fn default() -> Self {
        Self {
            interface: command::DEFAULT_INTERFACE,
            alt_setting: command::DEFAULT_ALT_SETTING,
            ep_out: command::EP_OUT,
            ep_in: command::EP_IN,
            model_override: None,
            write_timeout: Duration::from_secs(1),
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct StreamConfig {
    pub discard_initial: bool,
    pub read_timeout: Duration,
    pub max_consecutive_timeouts: Option<usize>,
}

impl Default for StreamConfig {
    fn default() -> Self {
        Self {
            discard_initial: true,
            read_timeout: Duration::from_secs(2),
            max_consecutive_timeouts: Some(5),
        }
    }
}

pub type Mobir3Device = Device<NusbTransport>;

pub struct Device<T: BulkTransport = NusbTransport> {
    transport: T,
    model: Model,
    serial: Option<String>,
    write_timeout: Duration,
    streaming: bool,
    needs_stop: bool,
    startup_chunks: usize,
}

impl Device<NusbTransport> {
    #[cfg(not(target_os = "android"))]
    pub fn open(options: OpenOptions) -> Result<Self, Error> {
        validate_write_timeout(options.write_timeout)?;
        let (transport, model, serial) = NusbTransport::open(options)?;
        let mut device = Self::from_transport(transport, model, options.write_timeout)?;
        device.serial = serial;
        Ok(device)
    }

    #[cfg(target_os = "android")]
    pub fn open(_options: OpenOptions) -> Result<Self, Error> {
        Err(Error::InvalidConfig(
            "Android USB access requires a file descriptor from UsbManager",
        ))
    }

    /// Open a MobIR camera using an already authorized USB device descriptor.
    #[cfg(any(target_os = "linux", target_os = "android"))]
    pub fn open_fd(
        fd: std::os::fd::OwnedFd,
        serial: Option<String>,
        options: OpenOptions,
    ) -> Result<Self, Error> {
        use nusb::MaybeFuture;

        validate_write_timeout(options.write_timeout)?;
        let usb = nusb::Device::from_fd(fd)
            .wait()
            .map_err(|error| Error::usb("open MobIR 3.0 from file descriptor", error))?;
        let descriptor = usb.device_descriptor();
        if (descriptor.vendor_id(), descriptor.product_id()) != (command::USB_VID, command::USB_PID)
        {
            return Err(Error::InvalidConfig("file descriptor is not a MobIR 3.0"));
        }
        let model = options
            .model_override
            .unwrap_or_else(|| mobir3_core::detect_model_from_serial(serial.as_deref()));
        let transport = NusbTransport::from_device(usb, model, options)?;
        let mut device = Self::from_transport(transport, model, options.write_timeout)?;
        device.serial = serial;
        Ok(device)
    }
}

fn validate_write_timeout(timeout: Duration) -> Result<(), Error> {
    if timeout.is_zero() {
        return Err(Error::InvalidConfig("write timeout must be positive"));
    }
    Ok(())
}

impl<T: BulkTransport> Device<T> {
    pub fn from_transport(
        transport: T,
        model: Model,
        write_timeout: Duration,
    ) -> Result<Self, Error> {
        validate_write_timeout(write_timeout)?;
        Ok(Self {
            transport,
            model,
            serial: None,
            write_timeout,
            streaming: false,
            needs_stop: false,
            startup_chunks: 0,
        })
    }

    pub fn serial(&self) -> Option<&str> {
        self.serial.as_deref()
    }

    pub fn model(&self) -> Model {
        self.model
    }

    pub fn config(&self) -> ModelConfig {
        self.model.config()
    }

    pub fn is_streaming(&self) -> bool {
        self.streaming
    }

    fn send(&mut self, data: &[u8]) -> Result<(), Error> {
        let actual = self.transport.write(data, self.write_timeout)?;
        if actual != data.len() {
            return Err(Error::ShortWrite {
                expected: data.len(),
                actual,
            });
        }
        Ok(())
    }

    pub fn stop_stream(&mut self) -> Result<(), Error> {
        self.streaming = false;
        self.send(&command::stop_stream())?;
        self.needs_stop = false;
        Ok(())
    }

    pub fn probe_device_type(&mut self) -> Result<(), Error> {
        self.send(&command::RAW_CMD_DEVICE_TYPE)
    }

    pub fn start_stream(&mut self, send_probe: bool) -> Result<(), Error> {
        self.stop_stream()?;
        thread::sleep(Duration::from_millis(10));
        if send_probe {
            self.probe_device_type()?;
            thread::sleep(Duration::from_millis(10));
        }
        // A failed start write can still have reached the camera.
        self.needs_stop = true;
        self.send(&command::start_stream())?;
        self.startup_chunks = self.config().clean_chunks;
        self.streaming = true;
        Ok(())
    }

    pub fn trigger_shutter(&mut self) -> Result<(), Error> {
        self.send(&command::shutter())
    }

    pub fn trigger_nuc(&mut self) -> Result<(), Error> {
        self.send(&command::nuc())
    }

    pub fn reset_camera(&mut self) -> Result<(), Error> {
        self.streaming = false;
        self.send(&command::reset())?;
        self.needs_stop = false;
        Ok(())
    }

    pub fn set_measure_range(&mut self, range: MeasureRange) -> Result<(), Error> {
        self.send(&command::set_measure_range(range))
    }

    pub fn stream(&mut self, config: StreamConfig) -> Result<FrameStream<'_, T>, Error> {
        self.stream_with_parser(config, FrameStreamParser::new(self.model))
    }

    /// Use a fresh parser for a new stream. A reused parser retains buffered bytes.
    pub fn stream_with_parser(
        &mut self,
        config: StreamConfig,
        parser: FrameStreamParser,
    ) -> Result<FrameStream<'_, T>, Error> {
        if config.read_timeout.is_zero() || config.max_consecutive_timeouts == Some(0) {
            return Err(Error::InvalidConfig(
                "read timeout and any consecutive timeout limit must be positive",
            ));
        }
        if parser.model() != self.model {
            return Err(Error::InvalidConfig(
                "parser model must match the camera model",
            ));
        }
        if !self.streaming {
            self.start_stream(true)?;
        }
        if !config.discard_initial {
            self.startup_chunks = 0;
        }
        Ok(FrameStream {
            device: self,
            config,
            parser,
            ended: false,
        })
    }

    /// Stop streaming if needed and release the device, reporting a stop failure.
    pub fn close(mut self) -> Result<(), Error> {
        if self.needs_stop {
            let result = self.stop_stream();
            self.needs_stop = false;
            return result;
        }
        Ok(())
    }
}

impl<T: BulkTransport> Drop for Device<T> {
    fn drop(&mut self) {
        if self.needs_stop {
            let _ = self.stop_stream();
        }
    }
}

/// A reader for the active stream. Dropping it returns control to the device;
/// call `stop_stream` or `close` on the device to stop capture.
pub struct FrameStream<'a, T: BulkTransport> {
    device: &'a mut Device<T>,
    config: StreamConfig,
    parser: FrameStreamParser,
    ended: bool,
}

impl<T: BulkTransport> FrameStream<'_, T> {
    pub fn parser(&self) -> &FrameStreamParser {
        &self.parser
    }

    pub fn into_parser(self) -> FrameStreamParser {
        self.parser
    }

    pub fn trigger_shutter(&mut self) -> Result<(), Error> {
        self.device.trigger_shutter()
    }

    pub fn trigger_nuc(&mut self) -> Result<(), Error> {
        self.device.trigger_nuc()
    }

    pub fn set_measure_range(&mut self, range: MeasureRange) -> Result<(), Error> {
        self.device.set_measure_range(range)
    }

    pub fn next_frame(&mut self) -> Result<Frame, Error> {
        self.next().unwrap_or(Err(Error::StreamEnded))
    }

    /// Read a frame, or return `None` when the caller's deadline expires.
    pub fn next_frame_until(&mut self, deadline: Instant) -> Result<Option<Frame>, Error> {
        if self.ended {
            return Err(Error::StreamEnded);
        }
        self.read_frame(Some(deadline))
    }

    fn read_frame(&mut self, deadline: Option<Instant>) -> Result<Option<Frame>, Error> {
        let frame = self.read_frame_inner(deadline);
        if frame.is_err() {
            self.ended = true;
            // A new reader must restart the camera after an I/O failure.
            self.device.streaming = false;
        }
        frame
    }

    fn read_frame_inner(&mut self, deadline: Option<Instant>) -> Result<Option<Frame>, Error> {
        let mut consecutive = 0;
        loop {
            let timeout = match deadline {
                Some(deadline) => {
                    let remaining = deadline.saturating_duration_since(Instant::now());
                    if remaining.is_zero() {
                        return Ok(None);
                    }
                    self.config.read_timeout.min(remaining)
                }
                None => self.config.read_timeout,
            };
            if let Some(frame) = self.parser.next_frame() {
                return Ok(Some(frame));
            }
            let bytes = self.device.transport.read(timeout)?;
            if bytes.is_empty() {
                if deadline.is_some_and(|deadline| Instant::now() >= deadline) {
                    return Ok(None);
                }
                consecutive += 1;
                if self.config.max_consecutive_timeouts == Some(consecutive) {
                    return Err(Error::StreamTimeout { consecutive });
                }
                continue;
            }
            consecutive = 0;
            if self.device.startup_chunks > 0 {
                self.device.startup_chunks -= 1;
            } else {
                self.parser.push(bytes);
            }
        }
    }
}

impl<T: BulkTransport> Iterator for FrameStream<'_, T> {
    type Item = Result<Frame, Error>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.ended {
            return None;
        }
        self.read_frame(None).transpose()
    }
}

impl<T: BulkTransport> FusedIterator for FrameStream<'_, T> {}
