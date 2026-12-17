use std::{fs::File, io::Read, path::Path};

use mobir3_core::{FRAME_END_MAGIC, FrameStreamParser, MeasureRange, Model, ModelConfig};
use zip::ZipArchive;

const COUNT: usize = 50;

#[test]
fn zc23a_capture_matches_python() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../tests/fixtures/zc23a_shutter_range.npz");
    let mut archive = ZipArchive::new(File::open(&path).expect("open recorded ZC23A fixture"))
        .expect("read fixture ZIP directory");

    let model = Model::Zc23a;
    let config = model.config();
    let headers = read_array(&mut archive, "headers.npy", "|u1", "50, 64", COUNT * 64);
    let y16 = read_array(
        &mut archive,
        "y16.npy",
        "<i2",
        "50, 192, 256",
        COUNT * config.y16_size(),
    );
    let params = read_array(
        &mut archive,
        "param_lines.npy",
        "<i2",
        "50, 735",
        COUNT * config.param_size,
    );

    let noise = [0x11; 11];
    let mut wire = Vec::from(noise);
    let source_frames = headers
        .chunks_exact(ModelConfig::HEADER_SIZE)
        .zip(y16.chunks_exact(config.y16_size()))
        .zip(params.chunks_exact(config.param_size));
    for ((header, pixels), words) in source_frames.clone() {
        wire.extend_from_slice(header);
        wire.extend_from_slice(pixels);
        wire.extend_from_slice(words);
        wire.extend_from_slice(&FRAME_END_MAGIC);
    }

    // Recorded order, also checked by tests/test_fixtures.py.
    let expected_flags = [
        (0, 10),
        (1, 2),
        (5, 6),
        (0, 6),
        (1, 2),
        (5, 6),
        (1, 1),
        (0, 5),
        (1, 2),
        (5, 6),
        (1, 1),
        (0, 3),
    ]
    .into_iter()
    .flat_map(|(flag, count)| std::iter::repeat_n(flag, count))
    .collect::<Vec<_>>();
    assert_eq!(expected_flags.len(), COUNT);

    for chunk_size in [137, 512, 7_680] {
        let mut parser = FrameStreamParser::new(model);
        let mut expected = source_frames.clone();
        let mut index = 0;
        for chunk in wire.chunks(chunk_size) {
            for frame in parser.feed(chunk) {
                let ((header, pixels), words) = expected.next().expect("unexpected extra frame");
                assert_eq!(frame.header, header, "frame {index}");
                assert_eq!((frame.width, frame.height), (256, 192));
                assert!(
                    frame
                        .y16
                        .into_iter()
                        .flat_map(i16::to_le_bytes)
                        .eq(pixels.iter().copied()),
                    "Y16 frame {index}"
                );
                assert!(
                    frame
                        .param_line
                        .into_iter()
                        .flat_map(i16::to_le_bytes)
                        .eq(words.iter().copied()),
                    "ParamLine frame {index}"
                );
                assert!(frame.vis.is_empty());

                let telemetry = frame.telemetry.expect("ZC23A telemetry");
                let range = if (33..47).contains(&index) {
                    MeasureRange::High
                } else {
                    MeasureRange::Low
                };
                assert_eq!(telemetry.measure_range, Some(range), "frame {index}");
                assert_eq!(
                    telemetry.shutter_flags, expected_flags[index],
                    "frame {index}"
                );
                assert_eq!(
                    telemetry.is_live(),
                    expected_flags[index] == 0,
                    "frame {index}"
                );
                index += 1;
            }
        }
        assert_eq!(index, COUNT, "chunk size {chunk_size}");
        assert_eq!(parser.dropped_bytes(), noise.len() as u64);
        assert_eq!(parser.bad_end_markers(), 0);
    }
}

// Read the NumPy layout used by this fixture. A different dtype, order, or
// shape should fail here before the bytes are used to reconstruct wire frames.
fn read_array(
    archive: &mut ZipArchive<File>,
    name: &str,
    dtype: &str,
    shape: &str,
    size: usize,
) -> Vec<u8> {
    let mut file = archive
        .by_name(name)
        .unwrap_or_else(|error| panic!("{name}: {error}"));
    let mut prefix = [0; 8];
    file.read_exact(&mut prefix).expect("NumPy header prefix");
    assert_eq!(&prefix[..6], b"\x93NUMPY", "{name}");
    let mut length_bytes = [0; 4];
    let length_field = match prefix[6..] {
        [1, 0] => &mut length_bytes[..2],
        [2 | 3, 0] => &mut length_bytes[..],
        _ => panic!("{name}: unsupported NumPy version {:?}", &prefix[6..]),
    };
    file.read_exact(length_field).expect("NumPy header length");
    let length = u32::from_le_bytes(length_bytes) as usize;
    assert!(length <= 4096, "{name}: unexpected header length {length}");
    let mut header = vec![0; length];
    file.read_exact(&mut header).expect("NumPy header");
    let header = std::str::from_utf8(&header).expect("NumPy header encoding");
    assert_eq!(
        header.trim_end(),
        format!("{{'descr': '{dtype}', 'fortran_order': False, 'shape': ({shape}), }}"),
        "{name}"
    );

    let mut data = vec![0; size];
    file.read_exact(&mut data).expect("NumPy array payload");
    assert_eq!(
        file.read(&mut [0]).expect("array EOF"),
        0,
        "{name}: trailing bytes"
    );
    data
}
