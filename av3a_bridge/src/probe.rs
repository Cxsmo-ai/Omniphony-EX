use avs3a::header::{HeaderError, parse_header};
use bridge_api::{RInputTransport, RProbe};

const MAX_PROBE_BYTES: usize = 8192;

/// Probe raw bytes for an AVS3-P3 (AV3A) sync frame (`0x0FFF` + valid header).
pub fn probe_raw(data: &[u8]) -> RProbe {
    let limit = data.len().min(MAX_PROBE_BYTES);
    let window = &data[..limit];

    match parse_header(window) {
        Ok(info) => {
            let needed_end = info.offset.saturating_add(info.header.frame_len);
            if window.len() >= needed_end {
                RProbe::claim(info.offset as u32)
            } else {
                RProbe::pending(info.offset as u32, info.header.frame_len as u32)
            }
        }
        Err(HeaderError::NeedMoreData { needed, .. }) => RProbe::pending(0, needed as u32),
        Err(_) => RProbe::none(limit as u32),
    }
}

pub fn probe_input(data: &[u8], transport: RInputTransport, _data_type: u8) -> RProbe {
    match transport {
        RInputTransport::Raw => probe_raw(data),
        RInputTransport::Iec61937 => RProbe::none(data.len() as u32),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use avs3a::header::parse_header;
    use bridge_api::RProbeVerdict;

    #[test]
    fn legacy_and_lossless_codec_ids_are_cleanly_gated() {
        for codec_id in [0u8, 1u8] {
            let mut pkt = [0u8; 16];
            pkt[0] = 0xff;
            pkt[1] = 0xf0 | (codec_id & 0x0f);
            let err = parse_header(&pkt).unwrap_err();
            assert_eq!(err, HeaderError::UnsupportedCodec { offset: 0, value: codec_id });
            assert_eq!(probe_raw(&pkt).verdict, RProbeVerdict::None);
        }
    }
}
