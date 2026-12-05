// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Cxsmo-ai (https://github.com/Cxsmo-ai/Omniphony-EX)
// Subject to GPL-3.0-only and the GPLv3 Section 7(b)-(e) attribution and
// origin-preservation terms in the root `NOTICE` file.

//! Omniphony `bridge_api` 0.8.0 plugin for AVS3-P3 / Audio Vivid (`AV3A`).

use std::panic::{AssertUnwindSafe, catch_unwind};

use abi_stable::{
    export_root_module,
    prefix_type::PrefixTypeTrait,
    sabi_trait::prelude::TD_Opaque,
    std_types::{ROption, RSlice, RStr, RString, RVec},
};
use avs3a::decode::{BuiltinDecoder, FLOAT_FULL_SCALE};
use avs3a::header::{CodecProfile, FrameHeader};
use avs3a::mp4::parse_sample;
use avs3a::stream::{EncodedFrame, FrameStream, StreamEvent};
use bridge_api::{
    BridgeLib, BridgeLibRef, CAP_RAW_HOA, FormatBridge, FormatBridge_TO, I32_PCM_FULL_SCALE,
    RChannelLabel, RChannelPose, RChannelTag, RCoordinateFormat, RDecodedFrame,
    RHoaStreamDescriptor, RInputTransport, RProbe, RPushResult, RSourceFamily,
    RVbapCartesianDefaults, RVbapTableMode,
};

mod hoa_bed;
mod metadata;
mod probe;
mod vr_effects;

use hoa_bed::HoaBedProjector;
use vr_effects::VrAudioEffectProcessor;

pub struct Av3aBridge {
    strict: bool,
    stream: FrameStream,
    decoder: Option<BuiltinDecoder>,
    hoa_projector: Option<HoaBedProjector>,
    vr_effects: VrAudioEffectProcessor,
    float_buf: Vec<f32>,
    hoa_bed_buf: Vec<f32>,
    decoded_samples: u64,
    ready: bool,
    has_objects: bool,
    last_labels: Vec<RChannelLabel>,
    channel_tags: Vec<RChannelTag>,
    fixed_poses: Vec<RChannelPose>,
    source_label: String,
    declarations_pending: bool,
    input_codec: String,
    presentation: metadata::PresentationSelection,
    host_caps: u64,
    max_hoa_order: u8,
    hoa_desc: RHoaStreamDescriptor,
    diffuse_mask: u64,
    l2_planes: u32,
}

impl Av3aBridge {
    pub fn new(strict: bool) -> Self {
        Self {
            strict,
            stream: FrameStream::new(),
            decoder: None,
            hoa_projector: None,
            vr_effects: VrAudioEffectProcessor::new(),
            float_buf: Vec::new(),
            hoa_bed_buf: Vec::new(),
            decoded_samples: 0,
            ready: false,
            has_objects: false,
            last_labels: Vec::new(),
            channel_tags: Vec::new(),
            fixed_poses: Vec::new(),
            source_label: "Audio Vivid".to_owned(),
            declarations_pending: true,
            input_codec: String::new(),
            presentation: metadata::PresentationSelection::Default,
            host_caps: 0,
            max_hoa_order: 3,
            hoa_desc: RHoaStreamDescriptor::default(),
            diffuse_mask: 0,
            l2_planes: 0,
        }
    }

    fn reset_internal(&mut self) {
        self.stream = FrameStream::new();
        if let Some(dec) = self.decoder.as_mut() {
            let _ = dec.reset();
        }
        self.vr_effects.reset();
        self.channel_tags.clear();
        self.fixed_poses.clear();
        self.hoa_desc = RHoaStreamDescriptor::default();
        self.diffuse_mask = 0;
        self.l2_planes = 0;
        self.declarations_pending = true;
    }

    fn ensure_decoder(&mut self, header: &FrameHeader) -> Result<bool, String> {
        let needs_recreate = match self.decoder.as_ref() {
            None => true,
            Some(dec) => {
                let cfg = dec.config();
                cfg.sample_rate != header.sample_rate
                    || cfg.profile != header.profile
                    || cfg.channel_config != header.channel_config
                    || cfg.objects != header.objects
                    || cfg.bed_channels != header.bed_channels
                    || cfg.hoa_order != header.hoa_order
            }
        };

        if !needs_recreate {
            return Ok(false);
        }

        let dec = BuiltinDecoder::configure(header).map_err(|e| format!("av3a configure: {e}"))?;
        let raw_hoa = header.profile == CodecProfile::Hoa
            && (self.host_caps & CAP_RAW_HOA) != 0
            && header.hoa_order.unwrap_or(1) <= self.max_hoa_order;
        self.hoa_projector = if header.profile == CodecProfile::Hoa && !raw_hoa {
            Some(HoaBedProjector::new(header.hoa_order.unwrap_or(1)))
        } else {
            None
        };
        self.decoder = Some(dec);
        self.declarations_pending = true;
        Ok(true)
    }

    fn decode_one_frame(&mut self, frame: &EncodedFrame) -> Result<RDecodedFrame, String> {
        let header = *frame.header();
        let new_segment = self.ensure_decoder(&header)?;
        let dec = self
            .decoder
            .as_mut()
            .ok_or_else(|| "av3a decoder missing".to_owned())?;

        let sample_count = dec
            .sample_count()
            .map_err(|e| format!("av3a sample_count: {e}"))?;
        self.float_buf.resize(sample_count, 0.0);
        dec.decode_into_f32(frame, &mut self.float_buf)
            .map_err(|e| format!("av3a decode: {e}"))?;

        let samples_per_ch = usize::try_from(header.samples_per_channel).unwrap_or(1024);
        let (pcm_f32, effect_channels): (&mut [f32], usize) =
            if let Some(proj) = self.hoa_projector.as_ref() {
                proj.project(&self.float_buf, samples_per_ch, &mut self.hoa_bed_buf);
                (&mut self.hoa_bed_buf, hoa_bed::HOA_BED_LABELS.len())
            } else {
                (&mut self.float_buf, usize::from(header.channels))
            };

        if let Some(effect) = dec
            .last_metadata_values()
            .and_then(|m| m.static_metadata())
            .and_then(|s| s.vr_extension_l1.as_ref())
            .and_then(|vr| vr.render_info.as_ref())
            .map(|ri| &ri.audio_effect)
        {
            self.vr_effects.apply_interleaved(
                effect,
                header.sample_rate,
                effect_channels,
                samples_per_ch,
                pcm_f32,
            );
        }

        let scale = (I32_PCM_FULL_SCALE as f32) / FLOAT_FULL_SCALE;
        let mut pcm = RVec::with_capacity(pcm_f32.len());
        for &s in pcm_f32.iter() {
            let scaled = (s * scale).round();
            let clamped = scaled.clamp(-(I32_PCM_FULL_SCALE as f32), (I32_PCM_FULL_SCALE - 1) as f32);
            pcm.push(clamped as i32);
        }

        let raw_hoa_active = header.profile == CodecProfile::Hoa && self.hoa_projector.is_none();
        self.hoa_desc = if raw_hoa_active {
            RHoaStreamDescriptor {
                order: header.hoa_order.unwrap_or(1),
                acn_channels: u32::from(header.channels),
                channel_offset: 0,
            }
        } else {
            RHoaStreamDescriptor::default()
        };

        let labels = if raw_hoa_active {
            vec![RChannelLabel::Unknown; usize::from(header.channels)]
        } else {
            metadata::build_channel_labels(&header)
        };
        let channel_count = labels.len() as u32;
        if labels != self.last_labels {
            self.last_labels = labels.clone();
            self.declarations_pending = true;
        }

        self.has_objects = header.profile == CodecProfile::Mixed && header.objects > 0;
        self.source_label = metadata::source_label_for_header(&header);
        self.ready = true;

        let sample_pos = self.decoded_samples;
        self.decoded_samples = self.decoded_samples.saturating_add(samples_per_ch as u64);

        let mut r_labels = RVec::with_capacity(labels.len());
        r_labels.extend(labels);

        let mut r_metadata = RVec::new();
        let meta_values = dec.last_metadata_values();
        self.diffuse_mask = meta_values
            .and_then(|m| m.dynamic_metadata())
            .map(|d| {
                d.objects
                    .iter()
                    .enumerate()
                    .filter(|(_, o)| o.level1.and_then(|l| l.diffuse).is_some_and(|v| v > 0.0))
                    .fold(0u64, |acc, (i, _)| if i < 64 { acc | (1u64 << i) } else { acc })
            })
            .unwrap_or(0);
        self.l2_planes = meta_values
            .and_then(|m| m.dynamic_metadata())
            .map(|d| d.objects.iter().filter(|o| o.level2.is_some()).count() as u32)
            .unwrap_or(0);
        self.channel_tags = metadata::build_channel_tags(&header, meta_values, &self.presentation);
        self.fixed_poses = metadata::build_fixed_channel_poses(&header, meta_values);

        if let Some(meta_frame) = metadata::build_metadata_frame(
            &header,
            meta_values,
            sample_pos,
            self.declarations_pending,
            &self.presentation,
        ) {
            r_metadata.push(meta_frame);
            self.declarations_pending = false;
        }

        let dialogue_level = meta_values
            .and_then(|m| m.static_metadata())
            .and_then(|s| {
                s.basic
                    .programme
                    .loudness
                    .and_then(|l| l.dialogue_loudness)
                    .or_else(|| {
                        s.basic
                            .contents
                            .iter()
                            .find_map(|c| c.loudness.and_then(|l| l.dialogue_loudness))
                    })
            })
            .map(|d| d.round().clamp(-128.0, 127.0) as i8);

        Ok(RDecodedFrame {
            sampling_frequency: header.sample_rate,
            sample_count: samples_per_ch as u32,
            channel_count,
            pcm,
            channel_labels: r_labels,
            metadata: r_metadata,
            drc_gain: 1.0,
            drc_ramp_duration: 0,
            dialogue_level: match dialogue_level {
                Some(v) => ROption::RSome(v),
                None => ROption::RNone,
            },
            is_new_segment: new_segment,
        })
    }

    fn push_packet_inner(&mut self, data: &[u8], transport: RInputTransport) -> RPushResult {
        if transport != RInputTransport::Raw || data.is_empty() {
            return RPushResult {
                frames: RVec::new(),
                error_message: RString::new(),
                did_reset: false,
            };
        }

        let mut out_frames = RVec::new();

        // Fast path: container-framed single AV3A access unit (e.g. MP4 av3a sample).
        if self.stream.buffered_len() == 0 {
            if let Ok(frame) = parse_sample(data, 0) {
                match self.decode_one_frame(&frame) {
                    Ok(decoded) => {
                        out_frames.push(decoded);
                        return RPushResult {
                            frames: out_frames,
                            error_message: RString::new(),
                            did_reset: false,
                        };
                    }
                    Err(err) => {
                        self.reset_internal();
                        return RPushResult {
                            frames: RVec::new(),
                            error_message: if self.strict {
                                RString::from(err)
                            } else {
                                RString::new()
                            },
                            did_reset: true,
                        };
                    }
                }
            }
        }

        // Elementary-stream path: frame arbitrary byte chunks with FrameStream.
        let events = match self.stream.push(data) {
            Ok(ev) => ev,
            Err(err) => {
                self.reset_internal();
                return RPushResult {
                    frames: RVec::new(),
                    error_message: if self.strict {
                        RString::from(format!("av3a stream: {err}"))
                    } else {
                        RString::new()
                    },
                    did_reset: true,
                };
            }
        };

        for event in events {
            if let StreamEvent::Frame(frame) = event {
                match self.decode_one_frame(&frame) {
                    Ok(decoded) => out_frames.push(decoded),
                    Err(err) => {
                        self.reset_internal();
                        return RPushResult {
                            frames: out_frames,
                            error_message: if self.strict {
                                RString::from(err)
                            } else {
                                RString::new()
                            },
                            did_reset: true,
                        };
                    }
                }
            }
        }

        RPushResult {
            frames: out_frames,
            error_message: RString::new(),
            did_reset: false,
        }
    }
}

impl FormatBridge for Av3aBridge {
    fn push_packet(
        &mut self,
        data: RSlice<'_, u8>,
        transport: RInputTransport,
        _data_type: u8,
    ) -> RPushResult {
        match catch_unwind(AssertUnwindSafe(|| {
            self.push_packet_inner(data.as_slice(), transport)
        })) {
            Ok(res) => res,
            Err(_) => {
                self.reset_internal();
                RPushResult {
                    frames: RVec::new(),
                    error_message: if self.strict {
                        RString::from("panic inside av3a bridge")
                    } else {
                        RString::new()
                    },
                    did_reset: true,
                }
            }
        }
    }

    fn reset(&mut self) {
        let _ = catch_unwind(AssertUnwindSafe(|| self.reset_internal()));
    }

    fn is_ready(&self) -> bool {
        self.ready
    }

    fn has_objects(&self) -> bool {
        self.has_objects
    }

    fn configure(&mut self, key: RStr<'_>, value: RStr<'_>) -> bool {
        match key.as_str() {
            "input_codec" => {
                self.input_codec = value.as_str().to_ascii_lowercase();
                true
            }
            "presentation" => {
                self.presentation = metadata::PresentationSelection::parse(value.as_str());
                true
            }
            "omniphony.input_pts_us" | "omniphony.input_keyframe" => true,
            _ => false,
        }
    }

    fn coordinate_format(&self) -> RCoordinateFormat {
        metadata::coordinate_format()
    }

    fn vbap_cartesian_defaults(&self) -> RVbapCartesianDefaults {
        RVbapCartesianDefaults::BALANCED
    }

    fn preferred_vbap_table_mode(&self) -> RVbapTableMode {
        RVbapTableMode::Cartesian
    }

    fn supported_drc_modes(&self) -> RVec<RString> {
        RVec::new()
    }

    fn set_drc_mode(&mut self, _mode: RStr<'_>) -> bool {
        false
    }

    fn fixed_channel_poses(&self) -> RVec<RChannelPose> {
        let mut out = RVec::new();
        if self.hoa_projector.is_some() {
            out.extend(hoa_bed::hoa_bed_poses());
        } else {
            out.extend(self.fixed_poses.iter().copied());
        }
        out
    }

    fn source_family(&self) -> RString {
        RString::from("av3a")
    }

    fn source_label(&self) -> RString {
        RString::from(self.source_label.as_str())
    }

    fn channel_tags(&self) -> RVec<RChannelTag> {
        let mut out = RVec::new();
        out.extend(self.channel_tags.iter().cloned());
        out
    }

    fn host_capabilities(&mut self, caps: u64, max_hoa_order: u8) {
        self.host_caps = caps;
        self.max_hoa_order = max_hoa_order;
    }

    fn hoa_descriptor(&self) -> RHoaStreamDescriptor {
        self.hoa_desc
    }

    fn diffuse_channel_mask(&self) -> u64 {
        self.diffuse_mask
    }

    fn l2_metadata_planes(&self) -> u32 {
        self.l2_planes
    }
}

extern "C" fn new_bridge(strict: bool) -> bridge_api::FormatBridgeBox {
    FormatBridge_TO::from_value(Av3aBridge::new(strict), TD_Opaque)
}

extern "C" fn set_host_log_sink(_sink: usize) {}

extern "C" fn source_families() -> RVec<RSourceFamily> {
    let mut families = RVec::new();
    families.push(RSourceFamily {
        name: RString::from("av3a"),
        label: RString::from("Audio Vivid (AV3A)"),
        default_mode: RString::from("sphere"),
    });
    families
}

extern "C" fn probe_fn(data: RSlice<'_, u8>, transport: RInputTransport, data_type: u8) -> RProbe {
    probe::probe_input(data.as_slice(), transport, data_type)
}

extern "C" fn input_codecs() -> RVec<RString> {
    let mut codecs = RVec::new();
    codecs.push(RString::from("av3a"));
    codecs.push(RString::from("avs3a"));
    codecs
}

#[export_root_module]
pub fn get_library() -> BridgeLibRef {
    BridgeLib {
        new_bridge,
        set_host_log_sink,
        source_families,
        probe: probe_fn,
        input_codecs,
    }
    .leak_into_prefix()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn decodes_real_av3a_fixture_through_bridge() {
        std::thread::Builder::new()
            .stack_size(8 * 1024 * 1024)
            .spawn(|| {
                let fixture = Path::new("../avs3a-rust/tests/fixtures/test.av3a");
                let data = std::fs::read(fixture).expect("test.av3a fixture");
                assert_eq!(probe::probe_raw(&data).verdict, bridge_api::RProbeVerdict::Claim);

                let mut bridge = Av3aBridge::new(false);
                assert!(bridge.configure(RStr::from("input_codec"), RStr::from("av3a")));
                assert!(bridge.configure(RStr::from("presentation"), RStr::from("best")));

                let mut decoded_frames = 0usize;
                let mut non_zero = false;
                for chunk in data.chunks(512) {
                    let res = bridge.push_packet(RSlice::from_slice(chunk), RInputTransport::Raw, 0);
                    assert!(res.error_message.is_empty());
                    for f in res.frames.iter() {
                        decoded_frames += 1;
                        assert_eq!(f.sampling_frequency, 44_100);
                        assert_eq!(f.channel_count, 12);
                        if f.pcm.iter().any(|&s| s != 0) {
                            non_zero = true;
                        }
                    }
                }
                assert!(bridge.is_ready());
                assert!(decoded_frames > 0);
                assert!(non_zero);
                assert_eq!(bridge.source_family().as_str(), "av3a");
                assert_eq!(bridge.source_label().as_str(), "Audio Vivid 7.1.4");
            })
            .expect("spawn test thread")
            .join()
            .expect("join test thread");
    }

    #[test]
    fn all_channel_configs_mixed_and_hoa_orders_map_cleanly() {
        use avs3a::header::{AudioCodecId, BitDepth, ChannelConfig, NnType, SoundBedType};
        use bridge_api::RChannelLabel::*;

        let expected: &[(ChannelConfig, &[RChannelLabel])] = &[
            (ChannelConfig::Mono, &[C]),
            (ChannelConfig::Stereo, &[L, R]),
            (ChannelConfig::Mc4_0, &[L, R, Ls, Rs]),
            (ChannelConfig::Mc5_1, &[L, R, C, LFE, Ls, Rs]),
            (ChannelConfig::Mc5_1_2, &[L, R, C, LFE, Ls, Rs, Tfl, Tfr]),
            (ChannelConfig::Mc5_1_4, &[L, R, C, LFE, Ls, Rs, Tfl, Tfr, Tbl, Tbr]),
            (ChannelConfig::Mc7_1, &[L, R, C, LFE, Lb, Rb, Ls, Rs]),
            (ChannelConfig::Mc7_1_2, &[L, R, C, LFE, Lb, Rb, Ls, Rs, Tfl, Tfr]),
            (ChannelConfig::Mc7_1_4, &[L, R, C, LFE, Lb, Rb, Ls, Rs, Tfl, Tfr, Tbl, Tbr]),
            (ChannelConfig::Mc10_2, &[L, R, C, LFE, LFE2, Lb, Rb, Ls, Rs, Tfl, Tfr, Tfc]),
            (ChannelConfig::Mc22_2, &[
                L, R, C, LFE, Lb, Rb, Lsc, Rsc, Ls, Rs, LFE2, C, Tfl, Tfr, Tfc, Tc, Tbl, Tbr,
                Tsl, Tsr, Tbc, Bfl, Bfr, Bfc,
            ]),
            (ChannelConfig::Hoa1, &hoa_bed::HOA_BED_LABELS),
            (ChannelConfig::Hoa2, &hoa_bed::HOA_BED_LABELS),
            (ChannelConfig::Hoa3, &hoa_bed::HOA_BED_LABELS),
        ];

        for &(cfg, want) in expected {
            let hdr = FrameHeader {
                codec_id: AudioCodecId::Avs3P3,
                nn_type: NnType::Main,
                profile: if matches!(cfg, ChannelConfig::Hoa1 | ChannelConfig::Hoa2 | ChannelConfig::Hoa3) {
                    CodecProfile::Hoa
                } else {
                    CodecProfile::ChannelBased
                },
                sample_rate: 48_000,
                bit_depth: BitDepth::TwentyFour,
                channel_config: Some(cfg),
                sound_bed_type: None,
                hoa_order: match cfg {
                    ChannelConfig::Hoa1 => Some(1),
                    ChannelConfig::Hoa2 => Some(2),
                    ChannelConfig::Hoa3 => Some(3),
                    _ => None,
                },
                objects: 0,
                bed_channels: cfg.channels(),
                channels: cfg.channels(),
                has_lfe: cfg.has_lfe(),
                bed_bitrate: None,
                object_bitrate: None,
                bitrate: 256_000,
                crc: 0,
                header_len: 7,
                payload_bits: 0,
                payload_len: 0,
                frame_len: 0,
                samples_per_channel: 1024,
            };
            assert_eq!(metadata::build_channel_labels(&hdr).as_slice(), want, "cfg={cfg:?}");
        }

        // Mixed: 5.1.4 bed + 4 dynamic objects
        let mixed = FrameHeader {
            codec_id: AudioCodecId::Avs3P3,
            nn_type: NnType::LowComplexity,
            profile: CodecProfile::Mixed,
            sample_rate: 48_000,
            bit_depth: BitDepth::Sixteen,
            channel_config: Some(ChannelConfig::Mc5_1_4),
            sound_bed_type: Some(SoundBedType::ChannelBed),
            hoa_order: None,
            objects: 4,
            bed_channels: 10,
            channels: 14,
            has_lfe: true,
            bed_bitrate: None,
            object_bitrate: None,
            bitrate: 704_000,
            crc: 0,
            header_len: 9,
            payload_bits: 0,
            payload_len: 0,
            frame_len: 0,
            samples_per_channel: 1024,
        };
        let mixed_labels = metadata::build_channel_labels(&mixed);
        assert_eq!(mixed_labels.len(), 14);
        assert_eq!(&mixed_labels[10..], &[Object, Object, Object, Object]);
        assert_eq!(metadata::source_label_for_header(&mixed), "Audio Vivid Mix (5.1.4 + 4 obj)");

        // HOA1..HOA7 projection & fixed speaker poses
        assert_eq!(hoa_bed::hoa_bed_poses().len(), 11);
        for order in 1u8..=7 {
            let acn_ch = usize::from(order + 1) * usize::from(order + 1);
            let mut acn = vec![0.0f32; acn_ch];
            acn[0] = 1.0; // W
            acn[1] = 0.5; // Y (left-right)
            let proj = HoaBedProjector::new(order);
            let mut bed = Vec::new();
            proj.project(&acn, 1, &mut bed);
            assert_eq!(bed.len(), 12);
            assert_eq!(bed[3], 0.0); // LFE silent
            assert!(bed[0] > bed[1], "HOA{order} +Y must steer left > right");
        }
        // Legacy HoaBedProjector fallback vs bumped CAP_RAW_HOA host negotiation
        let bridge_legacy = Av3aBridge::new(false);
        assert_eq!(bridge_legacy.hoa_descriptor(), RHoaStreamDescriptor::default());
        let mut bridge_v08 = Av3aBridge::new(false);
        bridge_v08.host_capabilities(CAP_RAW_HOA, 7);
        assert_eq!(bridge_v08.host_caps, CAP_RAW_HOA);
        assert_eq!(bridge_v08.max_hoa_order, 7);
    }
}
