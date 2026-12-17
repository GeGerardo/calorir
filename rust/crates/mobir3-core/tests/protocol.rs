use mobir3_core::{
    FRAME_END_MAGIC, FRAME_START_MAGIC, FrameStreamParser, MeasureRange, Model, ModelConfig,
    Telemetry, command, decode_telemetry, detect_model_from_serial, guide_crc32,
};

#[test]
fn guide_crc_and_command_vectors_match_python() {
    assert_eq!(guide_crc32(&[0; 4]), 0);
    assert_eq!(guide_crc32(&[1]), 0x7707_3096);
    assert_eq!(guide_crc32(b"123456789"), 0x2dfd_2d88);
    assert_eq!(command::RAW_CMD_DEVICE_TYPE, [0xff, 0x55, 2, 0, 0xee, 0x20]);

    use MeasureRange::{High, Low};
    let vectors = [
        (
            command::stop_stream(),
            "02 02 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03",
        ),
        (
            command::start_stream(),
            "02 3e 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03",
        ),
        (
            command::reset(),
            "02 13 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03",
        ),
        (
            command::shutter(),
            "02 15 00 00 04 00 00 00 8b c8 09 aa 02 00 00 00 03",
        ),
        (
            command::nuc(),
            "02 15 00 00 04 00 00 00 ee af b5 12 03 00 00 00 03",
        ),
        (
            command::set_measure_range(Low),
            "02 20 01 00 04 00 00 00 65 67 bc b8 01 00 00 00 03",
        ),
        (
            command::set_measure_range(High),
            "02 20 01 00 04 00 00 00 8b c8 09 aa 02 00 00 00 03",
        ),
        (
            command::export_calibration(Low),
            "02 3b 00 00 04 00 00 00 65 67 bc b8 01 00 00 00 03",
        ),
        (
            command::export_calibration(High),
            "02 3b 00 00 04 00 00 00 8b c8 09 aa 02 00 00 00 03",
        ),
        (
            command::export_flat_field(),
            "02 5a 00 00 04 00 00 00 00 00 00 00 00 00 00 00 03",
        ),
    ];
    for (actual, expected) in vectors {
        assert_eq!(actual.as_slice(), hex_bytes(expected));
    }
    assert_eq!(
        command::build_command([0x11, 0x22], &[0xf1, 0, 0x80]).unwrap(),
        hex_bytes("02 11 22 00 03 00 00 00 c7 9a be 59 f1 00 80 03")
    );
}

fn hex_bytes(vector: &str) -> Vec<u8> {
    vector
        .split_whitespace()
        .map(|byte| u8::from_str_radix(byte, 16).unwrap())
        .collect()
}

#[test]
fn detects_model_from_ascii_prefix() {
    for (serial, expected) in [
        (Some("ZC23A0000000001"), Model::Zc23a),
        (Some("ZC23B0000000002"), Model::Zc23b),
        (Some("zc23c0000000003"), Model::Zc23c),
        (Some("ZC23B🌡"), Model::Zc23b),
        (Some("ZC23🌡"), Model::Zc23a),
        (Some("ZC23"), Model::Zc23a),
        (Some(""), Model::Zc23a),
        (None, Model::Zc23a),
    ] {
        assert_eq!(detect_model_from_serial(serial), expected);
    }
}

#[test]
fn model_configs_match_python() {
    // See src/mobir3/protocol.py and the frame geometry table in docs/protocol.md.
    for (model, expected) in [
        (
            Model::Zc23a,
            ModelConfig {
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
        ),
        (
            Model::Zc23b,
            ModelConfig {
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
        ),
        (
            Model::Zc23c,
            ModelConfig {
                ir_width: 120,
                ir_height: 90,
                vis_width: 0,
                vis_height: 0,
                param_size: 1_374,
                read_chunk_size: 4_608,
                clean_chunks: 20,
                package_low_size: 211_630,
                package_high_size: 326_430,
            },
        ),
    ] {
        assert_eq!(model.config(), expected, "{model:?}");
    }
}

fn synthetic_frame(model: Model) -> Vec<u8> {
    let cfg = model.config();
    let mut raw = vec![0; cfg.frame_size()];
    raw[..4].copy_from_slice(&FRAME_START_MAGIC);
    let y16_start = ModelConfig::HEADER_SIZE;
    raw[y16_start..y16_start + 6].copy_from_slice(&[0, 0x80, 0xff, 0xff, 0xff, 0x7f]);
    let vis_start = y16_start + cfg.y16_size();
    let params_start = vis_start + cfg.vis_size();
    raw[vis_start..params_start].fill(0x9a);
    raw[params_start..params_start + 2].copy_from_slice(&[0, 0xff]);
    raw[cfg.frame_size() - 2..].copy_from_slice(&FRAME_END_MAGIC);
    raw
}

#[test]
fn parses_model_geometries_across_chunks() {
    for (model, expected) in [
        (Model::Zc23a, (99_840, 256, 192, 0, 735)),
        (Model::Zc23b, (819_712, 256, 192, 720_000, 671)),
        (Model::Zc23c, (23_040, 120, 90, 0, 687)),
    ] {
        let raw = synthetic_frame(model);
        assert_eq!(raw.len(), expected.0);
        let noise = [0xaa, 0xbb, 0xcc, 0xdd, 0xee];
        let stream = [noise.as_slice(), &raw, &raw].concat();
        for chunk_size in [1, 7, 512, 7_680] {
            let mut parser = FrameStreamParser::new(model);
            assert_eq!(parser.model(), model);
            let mut count = 0;
            for chunk in stream.chunks(chunk_size) {
                for frame in parser.feed(chunk) {
                    count += 1;
                    assert_eq!((frame.width, frame.height), (expected.1, expected.2));
                    assert_eq!(frame.header, raw[..64]);
                    assert_eq!(frame.y16.len(), expected.1 * expected.2);
                    assert_eq!(frame.y16[..3], [i16::MIN, -1, i16::MAX]);
                    assert_eq!(frame.vis.len(), expected.3);
                    assert!(frame.vis.iter().all(|&byte| byte == 0x9a));
                    assert_eq!(frame.param_line.len(), expected.4);
                    assert_eq!(frame.param_line[0], -256);
                    assert_eq!(frame.telemetry, None);
                }
            }
            assert_eq!(count, 2);
            assert_eq!(parser.dropped_bytes(), noise.len() as u64);
            assert_eq!(parser.bad_end_markers(), 0);
        }
    }
}

#[test]
fn retains_partial_marker_after_scanning_noise() {
    let model = Model::Zc23a;
    let raw = synthetic_frame(model);
    let mut parser = FrameStreamParser::new(model);
    let mut noise = vec![0x11; raw.len()];
    noise.extend_from_slice(&raw[..2]);
    parser.push(&noise[..raw.len() - 1]);
    assert!(parser.next_frame().is_none());
    assert_eq!(parser.dropped_bytes(), 0);
    assert_eq!(parser.feed(&noise[raw.len() - 1..]).count(), 0);
    assert_eq!(parser.dropped_bytes(), raw.len() as u64 - 1);
    assert_eq!(parser.feed(&raw[2..]).count(), 1);
    assert_eq!(parser.dropped_bytes(), raw.len() as u64);
    assert_eq!(parser.bad_end_markers(), 0);
}

#[test]
fn rejects_false_markers_inside_a_corrupt_frame_and_recovers() {
    let model = Model::Zc23a;
    let raw = synthetic_frame(model);
    let mut corrupt = raw.clone();
    corrupt[128..132].copy_from_slice(&FRAME_START_MAGIC);
    corrupt[raw.len() - 2..].fill(0);
    let mut parser = FrameStreamParser::new(model);
    parser.push(&corrupt);
    parser.push(&raw);
    assert_eq!(parser.dropped_bytes(), 0);
    let frame = parser
        .next_frame()
        .expect("valid frame after corrupt frame");
    assert_eq!(frame.y16[..3], [i16::MIN, -1, i16::MAX]);
    assert_eq!(parser.bad_end_markers(), 2);
    assert_eq!(parser.dropped_bytes(), raw.len() as u64);
    assert!(parser.next_frame().is_none());
}

#[test]
fn keeps_all_frames_in_a_large_push() {
    let model = Model::Zc23a;
    let mut parser = FrameStreamParser::new(model);
    let raw = synthetic_frame(model);
    parser.push(&raw.repeat(10));
    assert_eq!(parser.feed(&[]).count(), 10);
    assert_eq!(parser.dropped_bytes(), 0);
}

#[test]
fn decodes_only_the_verified_telemetry_layout() {
    let mut words = [0; 172];
    assert_eq!(decode_telemetry(&words, Model::Zc23a), None);
    words[0] = 0xaa55u16 as i16;
    words[76] = 17;
    words[171] = i16::MIN;
    for model in [Model::Zc23b, Model::Zc23c] {
        assert_eq!(decode_telemetry(&words, model), None);
    }
    assert_eq!(decode_telemetry(&words[..171], Model::Zc23a), None);
    let telemetry = decode_telemetry(&words, Model::Zc23a).unwrap();
    assert_eq!(
        telemetry,
        Telemetry {
            measure_range: None,
            shutter_flags: 0x8000
        }
    );
    assert!(!telemetry.is_live());
}
