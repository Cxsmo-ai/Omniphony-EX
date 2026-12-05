// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Cxsmo-ai (https://github.com/Cxsmo-ai/Omniphony-EX)
// Subject to GPL-3.0-only and the GPLv3 Section 7(b)-(e) attribution and
// origin-preservation terms in the root `NOTICE` file.

//! Omniphony `bridge_api` 0.8.0 plugin for Sony 360 Reality Audio / MPEG-H 3D Audio.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::mpsc;
use std::thread;

use abi_stable::{
    export_root_module,
    prefix_type::PrefixTypeTrait,
    sabi_trait::prelude::TD_Opaque,
    std_types::{ROption, RSlice, RStr, RString, RVec},
};
use bridge_api::{
    BridgeLib, BridgeLibRef, CAP_RAW_HOA, FormatBridge, FormatBridge_TO, RChannelLabel,
    RChannelPose, RChannelTag, RCoordinateFormat, RDecodedFrame, REvent, RHoaStreamDescriptor,
    RInputTransport, RMetadataFrame, RObjectChannel, RProbe, RPushResult, RSourceFamily,
    RVbapCartesianDefaults, RVbapTableMode,
};

mod ext_ren;
mod probe;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct MpeghStepResult {
    err: i32,
    init_done: i32,
    bytes_consumed: i32,
    sample_rate: i32,
    num_chan: i32,
    ch_data_present: i32,
    ch_md_len: i32,
    oam_data_present: i32,
    oam_md_len: i32,
    hoa_data_present: i32,
    hoa_md_len: i32,
    pcm_len: i32,
    cicp_index: i32,
}

unsafe extern "C" {
    fn mpegh_shim_create(raw_mode: i32) -> *mut std::ffi::c_void;
    fn mpegh_shim_destroy(handle: *mut std::ffi::c_void);
    fn mpegh_shim_input_cap(handle: *mut std::ffi::c_void) -> u32;
    fn mpegh_shim_ch_md(handle: *mut std::ffi::c_void) -> *const u8;
    fn mpegh_shim_oam_md(handle: *mut std::ffi::c_void) -> *const u8;
    fn mpegh_shim_hoa_md(handle: *mut std::ffi::c_void) -> *const u8;
    fn mpegh_shim_pcm(handle: *mut std::ffi::c_void) -> *const u8;
    fn mpegh_shim_step(handle: *mut std::ffi::c_void, data: *const u8, len: i32) -> MpeghStepResult;
}

enum WorkerCmd {
    Reset { raw_mode: bool },
    Decode {
        chunk: Vec<u8>,
        reply: mpsc::Sender<WorkerOutput>,
    },
    Shutdown,
}

struct WorkerOutput {
    frames: Vec<DecodedChunk>,
    error: Option<String>,
}

struct DecodedChunk {
    sample_rate: u32,
    pcm_i32: Vec<i32>,
    labels: Vec<RChannelLabel>,
    poses: Vec<RChannelPose>,
    object_channels: Vec<RObjectChannel>,
    events: Vec<REvent>,
    has_objects: bool,
    hoa_order: u8,
    hoa_channels: u32,
    hoa_offset: u32,
    source_label: String,
}

fn spawn_decoder_worker() -> mpsc::Sender<WorkerCmd> {
    let (tx, rx) = mpsc::channel::<WorkerCmd>();
    thread::Builder::new()
        .name("mpegh-dec".into())
        .stack_size(8 * 1024 * 1024)
        .spawn(move || {
            let mut handle: *mut std::ffi::c_void = std::ptr::null_mut();
            let mut pending: Vec<u8> = Vec::new();
            let mut raw_mode = false;
            let mut initialized = false;
            let mut sample_pos: u64 = 0;

            while let Ok(cmd) = rx.recv() {
                match cmd {
                    WorkerCmd::Reset { raw_mode: rm } => {
                        if !handle.is_null() {
                            unsafe { mpegh_shim_destroy(handle) };
                            handle = std::ptr::null_mut();
                        }
                        pending.clear();
                        raw_mode = rm;
                        initialized = false;
                        sample_pos = 0;
                    }
                    WorkerCmd::Decode { chunk, reply } => {
                        if handle.is_null() {
                            handle = unsafe { mpegh_shim_create(if raw_mode { 1 } else { 0 }) };
                            if handle.is_null() {
                                let _ = reply.send(WorkerOutput {
                                    frames: Vec::new(),
                                    error: Some("ia_mpegh_dec_create failed".into()),
                                });
                                continue;
                            }
                        }
                        pending.extend_from_slice(&chunk);
                        let mut frames = Vec::new();
                        let mut error = None;

                        let cap = unsafe { mpegh_shim_input_cap(handle) }.max(4096) as usize;
                        while !pending.is_empty() {
                            let step_len = if !raw_mode {
                                let mut acc = 0usize;
                                while acc < pending.len() {
                                    match ext_ren::mhas_packet_total_len(&pending[acc..]) {
                                        Some(pkt_len) if acc + pkt_len <= pending.len() && acc + pkt_len <= cap => {
                                            acc += pkt_len;
                                        }
                                        _ => break,
                                    }
                                }
                                if acc == 0 {
                                    // If a single MHAS packet exceeds cap, feed up to cap once complete or wait
                                    match ext_ren::mhas_packet_total_len(&pending) {
                                        Some(pkt_len) if pending.len() < pkt_len => break,
                                        None => break,
                                        Some(_) => pending.len().min(cap) as i32,
                                    }
                                } else {
                                    acc as i32
                                }
                            } else {
                                pending.len().min(cap) as i32
                            };
                            let res = unsafe { mpegh_shim_step(handle, pending.as_ptr(), step_len) };
                            if res.init_done != 0 {
                                initialized = true;
                            }
                            let _ = initialized;
                            // 0x1000 = INIT_NONFATAL_INSUFFICIENT_INPUT_BYTES
                            // 0x1800 = EXE_NONFATAL_INSUFFICIENT_INPUT_BYTES
                            if res.err == 0x1000 || res.err == 0x1800 {
                                break;
                            }
                            if res.bytes_consumed > 0 {
                                let drain_n = (res.bytes_consumed as usize).min(pending.len());
                                pending.drain(..drain_n);
                            } else if res.err == 0 {
                                // Decoder consumed 0 bytes without error (needs more data or stalled)
                                break;
                            }

                            if res.err == 0 && res.init_done != 0 && res.pcm_len > 0 {
                                let pcm_bytes = unsafe {
                                    std::slice::from_raw_parts(
                                        mpegh_shim_pcm(handle),
                                        res.pcm_len as usize,
                                    )
                                };
                                let ch_meta = if res.ch_data_present != 0 && res.ch_md_len > 0 {
                                    let b = unsafe {
                                        std::slice::from_raw_parts(
                                            mpegh_shim_ch_md(handle),
                                            res.ch_md_len as usize,
                                        )
                                    };
                                    ext_ren::parse_ch_metadata(b)
                                } else {
                                    None
                                };

                                let mut labels = ch_meta
                                    .as_ref()
                                    .map(|m| m.labels.clone())
                                    .unwrap_or_default();
                                let poses = ch_meta
                                    .as_ref()
                                    .map(|m| m.poses.clone())
                                    .unwrap_or_default();
                                let bed_ch = labels.len();

                                // Determine channel count from PCM (3 bytes/sample, ccfl=1024)
                                let ccfl = 1024usize;
                                let total_samples = pcm_bytes.len() / 3;
                                let total_ch = if total_samples >= ccfl && total_samples % ccfl == 0 {
                                    total_samples / ccfl
                                } else {
                                    (res.num_chan.max(1)) as usize
                                };

                                let mut pcm_i32 = Vec::with_capacity(total_samples);
                                for b3 in pcm_bytes.chunks_exact(3) {
                                    // Sign-extend 24-bit signed sample to i32 (unity = 2^23 = I32_PCM_FULL_SCALE)
                                    let v = (((b3[0] as i32)
                                        | ((b3[1] as i32) << 8)
                                        | ((b3[2] as i32) << 16))
                                        << 8)
                                        >> 8;
                                    pcm_i32.push(v);
                                }

                                let mut object_channels = Vec::new();
                                let mut events = Vec::new();
                                let mut has_objects = false;

                                if res.oam_data_present != 0 && res.oam_md_len > 0 {
                                    let b = unsafe {
                                        std::slice::from_raw_parts(
                                            mpegh_shim_oam_md(handle),
                                            res.oam_md_len as usize,
                                        )
                                    };
                                    if let Some(oam) =
                                        ext_ren::parse_oam_metadata(b, sample_pos, ccfl as u64)
                                    {
                                        has_objects = oam.num_objects > 0;
                                        for obj in 0..oam.num_objects {
                                            let ch_idx = (bed_ch + obj) as u32;
                                            if (ch_idx as usize) < total_ch {
                                                object_channels.push(RObjectChannel {
                                                    id: (obj + 1) as u32,
                                                    channel: ch_idx,
                                                });
                                                labels.push(RChannelLabel::Object);
                                            }
                                        }
                                        events = oam.events;
                                    }
                                }

                                let mut hoa_order = 0u8;
                                let mut hoa_channels = 0u32;
                                let mut hoa_offset = 0u32;
                                if res.hoa_data_present != 0 && res.hoa_md_len > 0 {
                                    let b = unsafe {
                                        std::slice::from_raw_parts(
                                            mpegh_shim_hoa_md(handle),
                                            res.hoa_md_len as usize,
                                        )
                                    };
                                    if let Some(hoa) = ext_ren::parse_hoa_metadata(b) {
                                        hoa_order = hoa.order;
                                        hoa_offset = labels.len() as u32;
                                        hoa_channels = total_ch.saturating_sub(labels.len()) as u32;
                                    }
                                }

                                if labels.is_empty() && res.cicp_index > 0 {
                                    labels = ext_ren::cicp_layout_to_labels(res.cicp_index as u32);
                                }
                                while labels.len() < total_ch {
                                    labels.push(RChannelLabel::Unknown);
                                }
                                labels.truncate(total_ch);

                                let source_label = if has_objects && bed_ch > 0 {
                                    format!("Sony 360RA / MPEG-H ({}ch + {} obj)", bed_ch, object_channels.len())
                                } else if has_objects {
                                    format!("Sony 360RA / MPEG-H ({} obj)", object_channels.len())
                                } else if hoa_order > 0 {
                                    format!("MPEG-H HOA Order {hoa_order}")
                                } else {
                                    format!("MPEG-H 3D Audio ({total_ch}ch)")
                                };

                                sample_pos += ccfl as u64;
                                frames.push(DecodedChunk {
                                    sample_rate: res.sample_rate.max(48_000) as u32,
                                    pcm_i32,
                                    labels,
                                    poses,
                                    object_channels,
                                    events,
                                    has_objects,
                                    hoa_order,
                                    hoa_channels,
                                    hoa_offset,
                                    source_label,
                                });
                            }

                            if res.bytes_consumed <= 0 {
                                if res.err != 0 && res.init_done != 0 {
                                    // Avoid spinning on malformed bytes
                                    error = Some(format!("libmpegh error 0x{:x}", res.err));
                                    pending.clear();
                                }
                                break;
                            }
                        }

                        let _ = reply.send(WorkerOutput { frames, error });
                    }
                    WorkerCmd::Shutdown => {
                        if !handle.is_null() {
                            unsafe { mpegh_shim_destroy(handle) };
                        }
                        break;
                    }
                }
            }
        })
        .expect("spawn mpegh decoder worker")
        .let_tx(tx)
}

trait LetTx {
    fn let_tx(self, tx: mpsc::Sender<WorkerCmd>) -> mpsc::Sender<WorkerCmd>;
}
impl LetTx for thread::JoinHandle<()> {
    fn let_tx(self, tx: mpsc::Sender<WorkerCmd>) -> mpsc::Sender<WorkerCmd> {
        tx
    }
}

pub struct MpeghBridge {
    worker: mpsc::Sender<WorkerCmd>,
    input_codec: String,
    ready: bool,
    has_objects: bool,
    last_labels: Vec<RChannelLabel>,
    fixed_poses: Vec<RChannelPose>,
    channel_tags: Vec<RChannelTag>,
    hoa_desc: RHoaStreamDescriptor,
    source_label: String,
    host_caps: u64,
    max_hoa_order: u8,
}

impl MpeghBridge {
    pub fn new(_strict: bool) -> Self {
        Self {
            worker: spawn_decoder_worker(),
            input_codec: String::new(),
            ready: false,
            has_objects: false,
            last_labels: Vec::new(),
            fixed_poses: Vec::new(),
            channel_tags: Vec::new(),
            hoa_desc: RHoaStreamDescriptor::default(),
            source_label: "Sony 360RA / MPEG-H".to_owned(),
            host_caps: 0,
            max_hoa_order: 3,
        }
    }

    fn raw_mode(&self) -> bool {
        matches!(self.input_codec.as_str(), "mha1" | "mha2")
    }
}

impl Drop for MpeghBridge {
    fn drop(&mut self) {
        let _ = self.worker.send(WorkerCmd::Shutdown);
    }
}

impl FormatBridge for MpeghBridge {
    fn push_packet(
        &mut self,
        data: RSlice<'_, u8>,
        _transport: RInputTransport,
        _data_type: u8,
    ) -> RPushResult {
        let res = catch_unwind(AssertUnwindSafe(|| {
            let (tx, rx) = mpsc::channel();
            if self
                .worker
                .send(WorkerCmd::Decode {
                    chunk: data.as_slice().to_vec(),
                    reply: tx,
                })
                .is_err()
            {
                return RPushResult {
                    frames: RVec::new(),
                    did_reset: false,
                    error_message: RString::from("mpegh worker stopped"),
                };
            }
            let out = match rx.recv() {
                Ok(o) => o,
                Err(_) => {
                    return RPushResult {
                        frames: RVec::new(),
                        did_reset: false,
                        error_message: RString::from("mpegh worker recv failed"),
                    };
                }
            };

            let mut rframes = RVec::new();
            for f in out.frames {
                self.ready = true;
                self.has_objects = f.has_objects;
                self.source_label = f.source_label;
                self.fixed_poses = f.poses;
                if f.hoa_order > 0 && (self.host_caps & CAP_RAW_HOA) != 0 {
                    self.hoa_desc = RHoaStreamDescriptor {
                        order: f.hoa_order.min(self.max_hoa_order),
                        acn_channels: f.hoa_channels,
                        channel_offset: f.hoa_offset,
                    };
                } else {
                    self.hoa_desc = RHoaStreamDescriptor::default();
                }

                let is_new_segment = f.labels != self.last_labels;
                if is_new_segment {
                    self.last_labels = f.labels.clone();
                }
                let mut channel_labels = RVec::new();
                channel_labels.extend(self.last_labels.iter().copied());

                let mut metadata = RVec::new();
                if f.has_objects || !f.events.is_empty() {
                    let mut events = RVec::new();
                    let sample_pos = f.events.first().map(|e| e.sample_pos).unwrap_or(0);
                    events.extend(f.events);
                    let mut object_channels = RVec::new();
                    object_channels.extend(f.object_channels);
                    metadata.push(RMetadataFrame {
                        events,
                        object_channels,
                        channel_gains: RVec::new(),
                        name_updates: RVec::new(),
                        sample_pos,
                        ramp_duration: 1024,
                    });
                }

                let n_ch = self.last_labels.len().max(1) as u32;
                let sample_count = (f.pcm_i32.len() as u32) / n_ch;
                let mut pcm = RVec::new();
                pcm.extend(f.pcm_i32);

                rframes.push(RDecodedFrame {
                    sampling_frequency: f.sample_rate,
                    sample_count,
                    channel_count: n_ch,
                    pcm,
                    channel_labels,
                    metadata,
                    drc_gain: 1.0,
                    drc_ramp_duration: 0,
                    dialogue_level: ROption::RNone,
                    is_new_segment,
                });
            }

            RPushResult {
                frames: rframes,
                did_reset: false,
                error_message: out.error.map(RString::from).unwrap_or_default(),
            }
        }));
        res.unwrap_or_else(|_| RPushResult {
            frames: RVec::new(),
            did_reset: false,
            error_message: RString::from("mpegh_bridge panic"),
        })
    }

    fn reset(&mut self) {
        let rm = self.raw_mode();
        let _ = self.worker.send(WorkerCmd::Reset { raw_mode: rm });
        self.ready = false;
        self.has_objects = false;
        self.last_labels.clear();
        self.fixed_poses.clear();
        self.hoa_desc = RHoaStreamDescriptor::default();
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
                let rm = self.raw_mode();
                let _ = self.worker.send(WorkerCmd::Reset { raw_mode: rm });
                true
            }
            "omniphony.input_pts_us" | "omniphony.input_keyframe" => true,
            _ => false,
        }
    }

    fn coordinate_format(&self) -> RCoordinateFormat {
        RCoordinateFormat::Cartesian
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
        out.extend(self.fixed_poses.iter().copied());
        out
    }

    fn source_family(&self) -> RString {
        RString::from("mpegh")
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
        0
    }

    fn l2_metadata_planes(&self) -> u32 {
        0
    }
}

extern "C" fn new_bridge(strict: bool) -> bridge_api::FormatBridgeBox {
    FormatBridge_TO::from_value(MpeghBridge::new(strict), TD_Opaque)
}

extern "C" fn set_host_log_sink(_sink: usize) {}

extern "C" fn source_families() -> RVec<RSourceFamily> {
    let mut families = RVec::new();
    families.push(RSourceFamily {
        name: RString::from("mpegh"),
        label: RString::from("Sony 360RA / MPEG-H 3D Audio"),
        default_mode: RString::from("sphere"),
    });
    families
}

extern "C" fn probe_fn(data: RSlice<'_, u8>, transport: RInputTransport, data_type: u8) -> RProbe {
    probe::probe_input(data.as_slice(), transport, data_type)
}

extern "C" fn input_codecs() -> RVec<RString> {
    let mut codecs = RVec::new();
    for c in ["mpegh_3d_audio", "mpegh", "mhm1", "mhm2", "mha1", "mha2", "mhas"] {
        codecs.push(RString::from(c));
    }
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

    fn required_fixture(var: &str) -> Vec<u8> {
        let path = std::env::var_os(var).unwrap_or_else(|| panic!("{var} must be set"));
        std::fs::read(&path).unwrap_or_else(|e| panic!("cannot read {var}: {e}"))
    }

    #[test]
    #[ignore = "Requires external MPEG-H fixture (set MPEGH_TEST_MHAS)"]
    fn decodes_mhas_sine_cicp16() {
        let data = required_fixture("MPEGH_TEST_MHAS");
        assert_eq!(probe::probe_input(&data, RInputTransport::Raw, 0).verdict, bridge_api::RProbeVerdict::Claim);

        let mut bridge = MpeghBridge::new(false);
        assert!(bridge.configure(RStr::from("input_codec"), RStr::from("mpegh_3d_audio")));
        let mut total_frames = 0usize;
        let mut non_zero = false;
        for chunk in data.chunks(2048) {
            let res = bridge.push_packet(RSlice::from_slice(chunk), RInputTransport::Raw, 0);
            assert!(res.error_message.is_empty(), "err: {}", res.error_message);
            for f in res.frames.iter() {
                total_frames += 1;
                assert_eq!(f.sampling_frequency, 48_000);
                if f.pcm.iter().any(|&s| s != 0) {
                    non_zero = true;
                }
            }
        }
        assert!(bridge.is_ready(), "bridge not ready");
        assert!(total_frames > 0, "no frames decoded");
        assert!(non_zero, "all zero pcm");
    }

    #[test]
    #[ignore = "Requires external MPEG-H fixture (set MPEGH_TEST_MHAS)"]
    fn decodes_raw_mha1_sine_cicp16() {
        let data = required_fixture("MPEGH_TEST_MHAS");
        let mut bridge = MpeghBridge::new(false);
        assert!(bridge.configure(RStr::from("input_codec"), RStr::from("mha1")));

        // Parse MHAS packets: packet 0 = SYNC (3B), packet 1 = CFG (2B hdr + 12B), packet 2+ = FRAME (2B hdr + payload)
        let mut off = 3usize; // skip SYNC (c0 01 a5)
        let cfg_len = data[off + 1] as usize;
        let cfg = &data[off + 2..off + 2 + cfg_len];
        off += 2 + cfg_len;

        let res0 = bridge.push_packet(RSlice::from_slice(cfg), RInputTransport::Raw, 0);
        assert!(res0.error_message.is_empty(), "cfg err: {}", res0.error_message);

        let mut total_frames = 0usize;
        while off + 2 < data.len() {
            let plen = ext_ren::mhas_packet_total_len(&data[off..]).expect("mhas pkt");
            let hlen = if data[off + 1] < 0xff { 2 } else { 4 };
            let pkt = &data[off + hlen..off + plen];
            off += plen;
            let res = bridge.push_packet(RSlice::from_slice(pkt), RInputTransport::Raw, 0);
            assert!(res.error_message.is_empty(), "pkt err: {}", res.error_message);
            total_frames += res.frames.len();
            if total_frames >= 5 { break; }
        }
        assert!(total_frames > 0, "no raw mha1 frames decoded");
    }

    #[test]
    #[ignore = "Requires external MPEG-H fixture (set MPEGH_TEST_TRI_MHAS)"]
    fn decodes_tri_mhas() {
        let data = required_fixture("MPEGH_TEST_TRI_MHAS");
        let mut bridge = MpeghBridge::new(false);
        assert!(bridge.configure(RStr::from("input_codec"), RStr::from("mpegh_3d_audio")));
        let mut total_frames = 0usize;
        for chunk in data[..data.len().min(65536)].chunks(2389) {
            let res = bridge.push_packet(RSlice::from_slice(chunk), RInputTransport::Raw, 0);
            if !res.error_message.is_empty() {
                panic!("err: {}", res.error_message);
            }
            for f in res.frames.iter() {
                total_frames += 1;
                if total_frames == 1 {
                    eprintln!("TRI frame 1: sr={} ch={} sc={} labels={:?} meta={}", f.sampling_frequency, f.channel_count, f.sample_count, f.channel_labels.as_slice(), f.metadata.len());
                }
            }
        }
        assert!(total_frames > 0, "no TRI frames decoded");
    }
}
