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

/// Lossless Audio Vivid MP4 decoder configuration (`Avs3AudioLLSpecificConfig`,
/// `T/UWA 009.2-2-2025` §5.2.2) carried inside `'dca3'` when `audio_codec_id == 1`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Avs3AudioLlConfig {
    pub sampling_frequency_index: u8,
    pub sampling_frequency: Option<u32>,
    pub anc_data_index: bool,
    pub coding_profile: u8,
    pub channel_number: u8,
    pub resolution: u8,
    pub addition_info_len: u16,
}

/// Parsed `'dca3'` (`CA3SpecificBox`, `T/UWA 009.2-2-2025` §5.3.1.2) header.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ca3SpecificConfig {
    Neural,
    Lossless(Avs3AudioLlConfig),
    UnsupportedCodec(u8),
}

struct BitCursor<'a> {
    bytes: &'a [u8],
    bit_pos: usize,
}

impl<'a> BitCursor<'a> {
    fn read_bits(&mut self, count: usize) -> Option<u32> {
        if count > 32 || self.bit_pos + count > self.bytes.len() * 8 {
            return None;
        }
        let mut val = 0u32;
        for _ in 0..count {
            let byte = self.bytes[self.bit_pos / 8];
            let bit = (byte >> (7 - (self.bit_pos % 8))) & 1;
            val = (val << 1) | u32::from(bit);
            self.bit_pos += 1;
        }
        Some(val)
    }
}

/// Parse a `'dca3'` (`CA3SpecificBox`) payload per `T/UWA 009.2-2-2025` §5.2.2 / §5.3.1.2.
/// Groundwork for lossless MP4 demuxing and stream identification; frame decoding
/// for `audio_codec_id != 2` remains gated.
pub fn parse_dca3_config(data: &[u8]) -> Option<Ca3SpecificConfig> {
    let mut cur = BitCursor {
        bytes: data,
        bit_pos: 0,
    };
    let audio_codec_id = cur.read_bits(4)? as u8;
    match audio_codec_id {
        2 => Some(Ca3SpecificConfig::Neural),
        1 => {
            let sampling_frequency_index = cur.read_bits(4)? as u8;
            let sampling_frequency = if sampling_frequency_index == 0xF {
                Some(cur.read_bits(24)?)
            } else {
                None
            };
            let anc_data_index = cur.read_bits(1)? != 0;
            if anc_data_index {
                return None;
            }
            let coding_profile = cur.read_bits(3)? as u8;
            let channel_number = cur.read_bits(8)? as u8;
            let resolution = cur.read_bits(2)? as u8;
            let addition_info_len = cur.read_bits(16)? as u16;
            let extra_bits = usize::from(addition_info_len) * 8 + 2; // +2 reserved bits
            if cur.bit_pos + extra_bits > data.len() * 8 {
                return None;
            }
            Some(Ca3SpecificConfig::Lossless(Avs3AudioLlConfig {
                sampling_frequency_index,
                sampling_frequency,
                anc_data_index,
                coding_profile,
                channel_number,
                resolution,
                addition_info_len,
            }))
        }
        other => Some(Ca3SpecificConfig::UnsupportedCodec(other)),
    }
}

/// Parsed entry from `anc_data_block()` per the SAMR `GB/T 33475.3` revision draft explanation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AncDataEntry {
    pub data_type: u8,
    pub payload_byte_len: usize,
}

/// Parse and advance past an `anc_data_block()` starting at `start_bit`, returning
/// the parsed entries and the next bit offset. Returns `None` if truncated.
pub fn parse_anc_data_block(data: &[u8], start_bit: usize) -> Option<(Vec<AncDataEntry>, usize)> {
    let mut cur = BitCursor {
        bytes: data,
        bit_pos: start_bit,
    };
    let count = cur.read_bits(8)? as usize + 1;
    let mut entries = Vec::with_capacity(count);
    for _ in 0..count {
        let data_type = cur.read_bits(8)? as u8;
        let data_len = cur.read_bits(16)? as usize + 1;
        if data_type == 1 {
            entries.push(AncDataEntry {
                data_type,
                payload_byte_len: 0,
            });
        } else {
            let skip_bits = data_len.checked_mul(8)?;
            if cur.bit_pos.checked_add(skip_bits)? > data.len() * 8 {
                return None;
            }
            cur.bit_pos += skip_bits;
            entries.push(AncDataEntry {
                data_type,
                payload_byte_len: data_len,
            });
        }
    }
    Some((entries, cur.bit_pos))
}

/// Parse the 3-byte DASH lossless Audio Vivid (`av3a.01`) channel configuration
/// (`0xF0`, `channel_number`, `0x00`) per `T/UWA 009.2-2-2025`.
pub fn parse_dash_ll_channel_config(bytes: &[u8]) -> Option<u8> {
    if bytes.len() == 3 && bytes[0] == 0xF0 && bytes[2] == 0x00 && bytes[1] > 0 {
        Some(bytes[1])
    } else {
        None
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

    #[test]
    fn parses_dca3_lossless_specific_config_per_tuwa_009_2_2() {
        // audio_codec_id = 1 (4b)
        // sampling_frequency_index = 3 (48 kHz, 4b)
        // anc_data_index = 0 (1b), coding_profile = 2 (3b), channel_number = 6 (8b),
        // resolution = 1 (24-bit, 2b), addition_info_length = 0 (16b), reserved = 0 (2b)
        // Total = 4 + 4 + 1 + 3 + 8 + 2 + 16 + 2 = 40 bits (5 bytes)
        let dca3 = [0x13, 0x20, 0x64, 0x00, 0x00];
        assert_eq!(
            parse_dca3_config(&dca3),
            Some(Ca3SpecificConfig::Lossless(Avs3AudioLlConfig {
                sampling_frequency_index: 3,
                sampling_frequency: None,
                anc_data_index: false,
                coding_profile: 2,
                channel_number: 6,
                resolution: 1,
                addition_info_len: 0,
            }))
        );
    }

    #[test]
    fn dca3_lossless_handles_custom_rate_addition_info_and_rejects_invalid() {
        // 1) Explicit 24-bit sampling_frequency (index = 0xF -> 96000 = 0x017700)
        //    and addition_info_length = 2 bytes ([0xAA, 0xBB]) + 2 reserved bits = 80 bits (10 bytes).
        // Bits:
        //   0..4:   0x1 (codec_id=1)
        //   4..8:   0xF (sf_index=0xF)
        //   8..32:  0x017700 (96000 Hz)
        //   32..33: 0 (anc_data_index=0)
        //   33..36: 2 (coding_profile=2)
        //   36..44: 2 (channel_number=2)
        //   44..46: 1 (resolution=1)
        //   46..62: 2 (addition_info_length=2)
        //   62..78: 0xAA, 0xBB
        //   78..80: 0 (reserved)
        let valid_ext = [0x1F, 0x01, 0x77, 0x00, 0x20, 0x24, 0x00, 0x0A, 0xAB, 0xB8];
        assert_eq!(
            parse_dca3_config(&valid_ext),
            Some(Ca3SpecificConfig::Lossless(Avs3AudioLlConfig {
                sampling_frequency_index: 0xF,
                sampling_frequency: Some(96_000),
                anc_data_index: false,
                coding_profile: 2,
                channel_number: 2,
                resolution: 1,
                addition_info_len: 2,
            }))
        );

        // 2) Truncated addition_info (1 byte short) must return None.
        assert_eq!(parse_dca3_config(&valid_ext[..9]), None);

        // 3) Invalid anc_data_index == 1 (bit 12 in standard config) must return None.
        let bad_anc = [0x13, 0xA0, 0x64, 0x00, 0x00];
        assert_eq!(parse_dca3_config(&bad_anc), None);

        // 4) Reserved/unsupported codec_ids (0 and 3) must map to UnsupportedCodec.
        assert_eq!(parse_dca3_config(&[0x03, 0x20]), Some(Ca3SpecificConfig::UnsupportedCodec(0)));
        assert_eq!(parse_dca3_config(&[0x33, 0x20]), Some(Ca3SpecificConfig::UnsupportedCodec(3)));
    }

    #[test]
    fn parses_anc_data_block_per_gbt_33475_3() {
        // anc_data_number = 1 (2 entries)
        // entry 0: type = 1, length = 5 (case 1 breaks without skipping payload bytes)
        // entry 1: type = 2, length = 2 (skips 3 payload bytes: 0xAA, 0xBB, 0xCC)
        let buf = [
            0x01, // anc_data_number = 1 -> 2 entries
            0x01, 0x00, 0x05, // type = 1, len = 5 (no payload skipped)
            0x02, 0x00, 0x02, // type = 2, len = 2 -> 3 bytes skipped
            0xAA, 0xBB, 0xCC,
        ];
        let (entries, next_bit) = parse_anc_data_block(&buf, 0).expect("valid anc_data_block");
        assert_eq!(
            entries,
            vec![
                AncDataEntry {
                    data_type: 1,
                    payload_byte_len: 0,
                },
                AncDataEntry {
                    data_type: 2,
                    payload_byte_len: 3,
                },
            ]
        );
        assert_eq!(next_bit, buf.len() * 8);
        assert_eq!(parse_anc_data_block(&buf[..buf.len() - 1], 0), None);
    }

    #[test]
    fn parses_dash_ll_channel_config_per_tuwa_009_2_2() {
        assert_eq!(parse_dash_ll_channel_config(&[0xF0, 6, 0x00]), Some(6));
        assert_eq!(parse_dash_ll_channel_config(&[0xF0, 0, 0x00]), None);
        assert_eq!(parse_dash_ll_channel_config(&[0xE0, 6, 0x00]), None);
        assert_eq!(parse_dash_ll_channel_config(&[0xF0, 6]), None);
    }
}
