use bridge_api::{RChannelLabel, RChannelPose, REvent};

struct BitReader<'a> {
    data: &'a [u8],
    bit_pos: usize,
}

impl<'a> BitReader<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self { data, bit_pos: 0 }
    }

    fn read_bits(&mut self, n: usize) -> Option<u32> {
        if n == 0 {
            return Some(0);
        }
        if n > 32 || self.bit_pos + n > self.data.len() * 8 {
            return None;
        }
        let mut val = 0u32;
        for _ in 0..n {
            let byte = self.data[self.bit_pos >> 3];
            let bit = (byte >> (7 - (self.bit_pos & 7))) & 1;
            val = (val << 1) | u32::from(bit);
            self.bit_pos += 1;
        }
        Some(val)
    }

    fn read_signed(&mut self, n: usize) -> Option<i32> {
        let u = self.read_bits(n)?;
        let sign_bit = 1u32 << (n - 1);
        if (u & sign_bit) != 0 {
            Some((u as i32) - ((1i32) << n))
        } else {
            Some(u as i32)
        }
    }

    fn read_escape(&mut self, b1: usize, b2: usize, b3: usize) -> Option<u32> {
        let v1 = self.read_bits(b1)?;
        let max1 = (1u32 << b1) - 1;
        if v1 < max1 {
            return Some(v1);
        }
        let v2 = self.read_bits(b2)?;
        let max2 = (1u32 << b2) - 1;
        if v2 < max2 {
            return Some(v1 + v2);
        }
        let v3 = self.read_bits(b3)?;
        Some(v1 + v2 + v3)
    }
}

pub fn cicp_speaker_to_label(spk_idx: u32) -> RChannelLabel {
    match spk_idx {
        0 => RChannelLabel::L,
        1 => RChannelLabel::R,
        2 => RChannelLabel::C,
        3 => RChannelLabel::LFE,
        4 => RChannelLabel::Ls,
        5 => RChannelLabel::Rs,
        6 => RChannelLabel::L,    // M_L022
        7 => RChannelLabel::R,    // M_R022
        8 => RChannelLabel::Lb,
        9 => RChannelLabel::Rb,
        10 => RChannelLabel::Cb,
        13 => RChannelLabel::Lsd,
        14 => RChannelLabel::Rsd,
        15 => RChannelLabel::Lw,
        16 => RChannelLabel::Rw,
        17 => RChannelLabel::Lh,
        18 => RChannelLabel::Rh,
        19 => RChannelLabel::Ch,
        20 => RChannelLabel::Tbl,
        21 => RChannelLabel::Tbr,
        22 => RChannelLabel::Tbc,
        23 => RChannelLabel::Tsl,
        24 => RChannelLabel::Tsr,
        25 => RChannelLabel::Tc,
        26 => RChannelLabel::LFE2,
        27 => RChannelLabel::Bfl,
        28 => RChannelLabel::Bfr,
        29 => RChannelLabel::Bfc,
        30 => RChannelLabel::Lhs,
        31 => RChannelLabel::Rhs,
        32 => RChannelLabel::Tfl,
        33 => RChannelLabel::Tfr,
        34 => RChannelLabel::L,
        35 => RChannelLabel::R,
        36 => RChannelLabel::LFE,
        37 => RChannelLabel::Lsc,
        38 => RChannelLabel::Rsc,
        _ => RChannelLabel::Unknown,
    }
}

pub fn cicp_layout_to_labels(cicp_idx: u32) -> Vec<RChannelLabel> {
    use RChannelLabel::*;
    match cicp_idx {
        1 => vec![C],
        2 => vec![L, R],
        3 => vec![L, R, C],
        4 => vec![L, R, C, Cb],
        5 => vec![L, R, C, Ls, Rs],
        6 => vec![L, R, C, LFE, Ls, Rs],
        7 => vec![L, R, C, LFE, Ls, Rs, Lsc, Rsc],
        10 => vec![L, R, C, LFE, Ls, Rs, Tfl, Tfr],
        11 => vec![L, R, C, LFE, Ls, Rs, Lb, Rb],
        12 => vec![L, R, C, LFE, Ls, Rs, Lb, Rb],
        13 => vec![
            L, R, C, LFE, Ls, Rs, Lb, Rb, Cb, Tfl, Tfr, Tfc, Tc, Tbl, Tbr, Tsl, Tsr, Tbc, Bfl,
            Bfr, Bfc, LFE2, Lsc, Rsc,
        ],
        14 => vec![L, R, C, LFE, Ls, Rs, Tfl, Tfr],
        15 => vec![L, R, C, LFE, Ls, Rs, Lb, Rb, Tfl, Tfr],
        16 => vec![L, R, C, LFE, Ls, Rs, Lh, Rh, Lhs, Rhs], // 5.1.4 (CICP 16)
        17 => vec![L, R, C, LFE, Ls, Rs, Lh, Rh, Ch, Lhs, Rhs, Tc],
        18 => vec![L, R, C, LFE, Ls, Rs, Lb, Rb, Lh, Rh, Ch, Lhs, Rhs, Tc],
        19 => vec![L, R, C, LFE, Ls, Rs, Lb, Rb, Lh, Rh, Lhs, Rhs], // 7.1.4 (CICP 19)
        _ => Vec::new(),
    }
}

#[derive(Debug, Default)]
pub struct ParsedChMeta {
    pub labels: Vec<RChannelLabel>,
    pub poses: Vec<RChannelPose>,
}

pub fn parse_ch_metadata(buf: &[u8]) -> Option<ParsedChMeta> {
    let mut br = BitReader::new(buf);
    let _frame_len_div64 = br.read_bits(6)?;
    let trunc = br.read_bits(2)?;
    if trunc > 0 {
        let _ = br.read_bits(13)?;
    }
    let num_groups = br.read_bits(9)?;
    let mut out = ParsedChMeta::default();

    for _ in 0..num_groups {
        let num_sig = br.read_bits(16)?;
        let spk_layout_type = br.read_bits(2)?;
        let mut group_labels = Vec::new();
        match spk_layout_type {
            0 => {
                let cicp_idx = br.read_bits(6)?;
                group_labels = cicp_layout_to_labels(cicp_idx);
            }
            1 => {
                let num_spk = br.read_escape(5, 8, 16)? + 1;
                for _ in 0..num_spk {
                    let spk = br.read_bits(7)?;
                    group_labels.push(cicp_speaker_to_label(spk));
                }
            }
            2 => {
                let num_spk = br.read_escape(5, 8, 16)? + 1;
                let ang_prec = br.read_bits(1)?;
                let mut s = 0u32;
                while s < num_spk {
                    let is_cicp = br.read_bits(1)?;
                    let mut az_deg = 0i32;
                    let mut is_lfe = 0u32;
                    if is_cicp == 0 {
                        let el_class = br.read_bits(2)?;
                        let mut el_deg = match el_class {
                            0 => 0.0f32,
                            1 => 30.0f32,
                            2 => -15.0f32,
                            _ => {
                                let idx = br.read_bits(if ang_prec != 0 { 7 } else { 5 })?;
                                let step = if ang_prec != 0 { 1.0 } else { 5.0 };
                                let dir = if (idx as f32 * step) != 0.0 {
                                    br.read_bits(1)?
                                } else {
                                    0
                                };
                                let mag = idx as f32 * step;
                                if dir != 0 { -mag } else { mag }
                            }
                        };
                        let az_idx = br.read_bits(if ang_prec != 0 { 8 } else { 6 })?;
                        let az_step = if ang_prec != 0 { 1.0 } else { 5.0 };
                        let az_mag = (az_idx as f32 * az_step).round() as i32;
                        let az_dir = if az_mag != 0 && az_mag != 180 {
                            br.read_bits(1)?
                        } else {
                            0
                        };
                        az_deg = if az_dir != 0 { -az_mag } else { az_mag };
                        is_lfe = br.read_bits(1)?;
                        let label = if is_lfe != 0 {
                            RChannelLabel::LFE
                        } else {
                            RChannelLabel::Unknown
                        };
                        if is_lfe == 0 {
                            // MPEG-H +az = left -> Omniphony polar az = -az
                            let _ = &mut el_deg;
                            out.poses.push(RChannelPose {
                                label,
                                azimuth_deg: -(az_deg as f32),
                                elevation_deg: el_deg,
                            });
                        }
                        group_labels.push(label);
                    } else {
                        let spk = br.read_bits(7)?;
                        group_labels.push(cicp_speaker_to_label(spk));
                    }
                    if is_cicp == 0 && az_deg != 0 && az_deg != 180 {
                        let _sym = br.read_bits(1)?;
                    }
                    let _ = is_lfe;
                    s += 1;
                }
            }
            _ => {}
        }
        while group_labels.len() < num_sig as usize {
            group_labels.push(RChannelLabel::Unknown);
        }
        group_labels.truncate(num_sig as usize);
        out.labels.extend(group_labels);

        for _ in 0..num_sig {
            let _ele_id = br.read_bits(9)?;
        }
        let _fixed_pos = br.read_bits(1)?;
        let _priority = br.read_bits(3)?;
        let _loudness = br.read_bits(8)?;
        let dmx_present = br.read_bits(1)?;
        if dmx_present != 0 {
            break; // downmix config follows; remaining groups not needed if truncated
        }
        let num_ext = br.read_bits(3)?;
        for _ in 0..num_ext {
            let _ext_type = br.read_bits(3)?;
            let len = br.read_bits(10)? as usize;
            let _ = br.read_bits((len * 8).min(64));
        }
    }
    Some(out)
}

#[derive(Debug, Default)]
pub struct ParsedOamMeta {
    pub num_objects: usize,
    pub element_ids: Vec<u32>,
    pub events: Vec<REvent>,
}

pub fn parse_oam_metadata(buf: &[u8], base_sample_pos: u64, ccfl: u64) -> Option<ParsedOamMeta> {
    let mut br = BitReader::new(buf);
    let _oam_frame_len_div64 = br.read_bits(6)?;
    let trunc = br.read_bits(2)?;
    if trunc > 0 {
        let _ = br.read_bits(13)?;
    }
    let num_objects = br.read_bits(9)? as usize;
    let mut out = ParsedOamMeta {
        num_objects,
        element_ids: Vec::with_capacity(num_objects),
        events: Vec::new(),
    };

    for obj in 0..num_objects {
        let ele_id = br.read_bits(9)?;
        out.element_ids.push(ele_id);
        let dyn_prio = br.read_bits(1)? != 0;
        let uniform_spread = br.read_bits(1)? != 0;
        let num_frames_goa = br.read_bits(6)?.max(1) as usize;

        for frame in 0..num_frames_goa {
            let has_md = br.read_bits(1)? != 0;
            if has_md {
                let az_q = br.read_signed(8)?;
                let el_q = br.read_signed(6)?;
                let rad_q = br.read_bits(4)?;
                let gain_q = br.read_bits(7)?;
                if dyn_prio {
                    let _ = br.read_bits(3)?;
                }
                let (sw_q, sh_q, sd_q) = if !uniform_spread {
                    (br.read_bits(7)?, br.read_bits(5)?, br.read_bits(4)?)
                } else {
                    let w = br.read_bits(7)?;
                    (w, w, w)
                };

                // MPEG-H +azimuth = left; Omniphony polar: -90 = left, +90 = right
                // ADM / Omniphony Cartesian: x = right (+), y = front (+), z = up (+)
                let az_deg = -((az_q as f64) * 1.5);
                let el_deg = ((el_q as f64) * 3.0).clamp(-90.0, 90.0);
                let radius = (2.0_f64.powf((rad_q as f64) / 3.0) / 2.0).clamp(0.0, 2.0);
                let az_rad = az_deg.to_radians();
                let el_rad = el_deg.to_radians();
                let cos_el = el_rad.cos();
                let x = (radius * cos_el * az_rad.sin()).clamp(-1.0, 1.0);
                let y = (radius * cos_el * az_rad.cos()).clamp(-1.0, 1.0);
                let z = (radius * el_rad.sin()).clamp(-1.0, 1.0);
                let gain_db = (((gain_q as i32) - 32) / 2).clamp(-127, 127) as i8;
                let spread = if uniform_spread {
                    let s = (sw_q as f64 / 127.0).clamp(0.0, 1.0);
                    [s, s, s]
                } else {
                    [
                        (sw_q as f64 / 127.0).clamp(0.0, 1.0),
                        (sh_q as f64 / 31.0).clamp(0.0, 1.0),
                        (sd_q as f64 / 15.0).clamp(0.0, 1.0),
                    ]
                };

                let step = ccfl / (num_frames_goa as u64);
                let sample_pos = base_sample_pos + (frame as u64) * step;
                out.events.push(REvent {
                    id: (obj + 1) as u32,
                    sample_pos,
                    has_pos: true,
                    pos: [x, y, z],
                    gain_db,
                    size: spread,
                    ramp_duration: step.min(u32::MAX as u64) as u32,
                });
            }
        }

        let _fixed_pos = br.read_bits(1)?;
        let _grp_prio = br.read_bits(3)?;
        let _diffuseness = br.read_bits(7)?;
        let _divergence = br.read_bits(7)?;
        let _div_az_range = br.read_bits(6)?;
        let num_excl = br.read_bits(4)?;
        for _ in 0..num_excl {
            let predef = br.read_bits(1)?;
            if predef == 0 {
                let _ = br.read_bits(7 + 7 + 5 + 5)?;
            } else {
                let _ = br.read_bits(4)?;
            }
        }
    }
    Some(out)
}

#[derive(Debug, Default)]
pub struct ParsedHoaMeta {
    pub order: u8,
    pub num_groups: usize,
}

pub fn parse_hoa_metadata(buf: &[u8]) -> Option<ParsedHoaMeta> {
    let mut br = BitReader::new(buf);
    let _frame_len_div64 = br.read_bits(6)?;
    let trunc = br.read_bits(2)?;
    if trunc > 0 {
        let _ = br.read_bits(13)?;
    }
    let num_groups = br.read_bits(9)? as usize;
    let mut order = 0u8;
    if num_groups > 0 {
        let _fixed_pos = br.read_bits(1)?;
        let _prio = br.read_bits(3)?;
        order = br.read_bits(9)?.min(7) as u8;
    }
    Some(ParsedHoaMeta { order, num_groups })
}

pub fn mhas_packet_total_len(buf: &[u8]) -> Option<usize> {
    let mut br = BitReader::new(buf);
    let _pkt_type = br.read_escape(3, 8, 8)?;
    let _pkt_lbl = br.read_escape(2, 8, 32)?;
    let pkt_len = br.read_escape(11, 24, 24)? as usize;
    let hdr_bytes = (br.bit_pos + 7) >> 3;
    Some(hdr_bytes + pkt_len)
}
