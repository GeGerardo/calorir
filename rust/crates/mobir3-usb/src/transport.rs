use std::{io, time::Duration};

use mobir3_core::Model;
#[cfg(not(target_os = "android"))]
use mobir3_core::{command, detect_model_from_serial};
use nusb::{
    Endpoint, MaybeFuture,
    transfer::{Buffer, Bulk, Completion, In, Out, TransferError},
};

use crate::{Error, OpenOptions};

/// Bulk I/O used by the camera. An empty read means no progress (timeout or ZLP).
pub trait BulkTransport {
    fn write(&mut self, data: &[u8], timeout: Duration) -> Result<usize, Error>;
    fn read(&mut self, timeout: Duration) -> Result<&[u8], Error>;
}

pub struct NusbTransport {
    input: Endpoint<Bulk, In>,
    output: Endpoint<Bulk, Out>,
    buffer: Option<Buffer>,
}

impl NusbTransport {
    #[cfg(not(target_os = "android"))]
    pub(crate) fn open(options: OpenOptions) -> Result<(Self, Model, Option<String>), Error> {
        let mut matches = nusb::list_devices()
            .wait()
            .map_err(|error| Error::usb("list USB devices", error))?
            .filter(|device| {
                device.vendor_id() == command::USB_VID && device.product_id() == command::USB_PID
            });
        let info = matches.next().ok_or(Error::DeviceNotFound)?;
        if matches.next().is_some() {
            return Err(Error::MultipleDevices);
        }
        let serial = info.serial_number().map(str::to_owned);
        let model = options
            .model_override
            .unwrap_or_else(|| detect_model_from_serial(serial.as_deref()));
        let device = info
            .open()
            .wait()
            .map_err(|error| Error::usb("open MobIR 3.0", error))?;
        Ok((Self::from_device(device, model, options)?, model, serial))
    }

    pub(crate) fn from_device(
        device: nusb::Device,
        model: Model,
        options: OpenOptions,
    ) -> Result<Self, Error> {
        let interface = device.claim_interface(options.interface).wait().map_err(|error| {
            Error::usb("claim USB interface (check WinUSB on Interface 0 on Windows, or USB permissions on Linux)", error)
        })?;
        if interface.get_alt_setting() != options.alt_setting {
            interface
                .set_alt_setting(options.alt_setting)
                .wait()
                .map_err(|error| Error::usb("set USB alternate setting", error))?;
        }
        let input = interface
            .endpoint::<Bulk, In>(options.ep_in)
            .map_err(|error| Error::usb("open Bulk IN", error))?;
        let output = interface
            .endpoint::<Bulk, Out>(options.ep_out)
            .map_err(|error| Error::usb("open Bulk OUT", error))?;
        let size = aligned_read_size(model.config().read_chunk_size, input.max_packet_size())?;
        Ok(Self {
            input,
            output,
            buffer: Some(Buffer::new(size)),
        })
    }
}

fn aligned_read_size(size: usize, packet: usize) -> Result<usize, Error> {
    if packet == 0 {
        return Err(Error::InvalidConfig(
            "Bulk IN has a zero maximum packet size",
        ));
    }
    Ok(size.div_ceil(packet) * packet)
}

fn transfer<Direction: nusb::transfer::EndpointDirection>(
    endpoint: &mut Endpoint<Bulk, Direction>,
    buffer: Buffer,
    timeout: Duration,
) -> io::Result<Completion> {
    if endpoint.pending() != 0 {
        return Err(io::Error::other(
            "USB transfer did not complete after cancellation; reopen the device",
        ));
    }
    endpoint.submit(buffer);
    if let Some(completion) = endpoint.wait_next_complete(timeout) {
        return Ok(completion);
    }
    // transfer_blocking waits indefinitely for cancellation to finish. Bound that
    // wait as well; dropping the endpoint will release the outstanding transfer.
    endpoint.cancel_all();
    endpoint
        .wait_next_complete(Duration::from_secs(1))
        .ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::TimedOut,
                "USB transfer did not complete after cancellation",
            )
        })
}

impl BulkTransport for NusbTransport {
    fn write(&mut self, data: &[u8], timeout: Duration) -> Result<usize, Error> {
        let completion = transfer(&mut self.output, data.to_vec().into(), timeout)
            .map_err(|error| Error::usb("Bulk OUT", error))?;
        completion
            .status
            .map_err(|error| Error::usb("Bulk OUT", error))?;
        Ok(completion.actual_len)
    }

    fn read(&mut self, timeout: Duration) -> Result<&[u8], Error> {
        let buffer = self.buffer.take().ok_or_else(|| {
            Error::usb(
                "Bulk IN",
                io::Error::other("USB read did not return its buffer; reopen the device"),
            )
        })?;
        let completion = transfer(&mut self.input, buffer, timeout)
            .map_err(|error| Error::usb("Bulk IN", error))?;
        let bytes = self.buffer.insert(completion.buffer);
        match completion.status {
            // A cancelled read can include bytes already consumed from the endpoint.
            Ok(()) | Err(TransferError::Cancelled) => Ok(bytes),
            Err(error) => Err(Error::usb("Bulk IN", error)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn read_size_is_aligned_to_endpoint_packets() {
        assert_eq!(aligned_read_size(7680, 512).unwrap(), 7680);
        assert_eq!(aligned_read_size(7680, 1024).unwrap(), 8192);
        assert!(aligned_read_size(7680, 0).is_err());
    }
}
