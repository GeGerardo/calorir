use std::{error, fmt, io};

#[derive(Debug)]
pub enum Error {
    DeviceNotFound,
    MultipleDevices,
    InvalidConfig(&'static str),
    Usb {
        operation: &'static str,
        source: io::Error,
    },
    ShortWrite {
        expected: usize,
        actual: usize,
    },
    StreamTimeout {
        consecutive: usize,
    },
    StreamEnded,
}

impl Error {
    pub(crate) fn usb(operation: &'static str, source: impl Into<io::Error>) -> Self {
        Self::Usb {
            operation,
            source: source.into(),
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::DeviceNotFound => {
                f.write_str("MobIR 3.0 (0525:A4A0) not found; check the USB data connection")
            }
            Self::MultipleDevices => {
                f.write_str("multiple MobIR 3.0 cameras found; connect only the camera to probe")
            }
            Self::InvalidConfig(message) => f.write_str(message),
            Self::Usb { operation, source } => write!(f, "{operation}: {source}"),
            Self::ShortWrite { expected, actual } => {
                write!(f, "short USB command write: {actual} of {expected} bytes")
            }
            Self::StreamTimeout { consecutive } => write!(
                f,
                "camera stream stalled after {consecutive} consecutive USB timeouts or empty reads"
            ),
            Self::StreamEnded => f.write_str("frame stream ended after an error"),
        }
    }
}

impl error::Error for Error {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Usb { source, .. } => Some(source),
            _ => None,
        }
    }
}
