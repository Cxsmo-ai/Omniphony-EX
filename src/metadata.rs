use abi_stable::std_types::{RString, RVec};
use avs3a::header::{ChannelConfig, CodecProfile, FrameHeader, SoundBedType};
use avs3a::metadata::{DynamicObjectExtent, DynamicObjectPosition, FrameMetadata};
use bridge_api::{
    RChannelLabel, RCoordinateFormat, REvent, RMetadataFrame, RNameUpdate, RObjectChannel,
};

pub fn channel_labels_for_config(cfg: ChannelConfig) -> Vec<RChannelLabel> {
    use RChannelLabel::*;
    match cfg {
        ChannelConfig::Mono => vec![C],
        ChannelConfig::Stereo => vec![L, R],
        ChannelConfig::Mc4_0 => vec![L, R, Ls, Rs],
        ChannelConfig::Mc5_1 => vec![L, R, C, LFE, Ls, Rs],
        ChannelConfig::Mc5_1_2 => vec![L, R, C, LFE, Ls, Rs, Tfl, Tfr],
        ChannelConfig::Mc5_1_4 => vec![L, R, C, LFE, Ls, Rs, Tfl, Tfr, Tbl, Tbr],
        ChannelConfig::Mc7_1 => vec![L, R, C, LFE, Lb, Rb, Ls, Rs],
        ChannelConfig::Mc7_1_2 => vec![L, R, C, LFE, Lb, Rb, Ls, Rs, Tfl, Tfr],
        ChannelConfig::Mc7_1_4 => vec![L, R, C, LFE, Lb, Rb, Ls, Rs, Tfl, Tfr, Tbl, Tbr],
        ChannelConfig::Mc10_2 => vec![
            L, R, C, LFE, LFE2, Lb, Rb, Ls, Rs, Tfl, Tfr, Tfc,
        ],
        ChannelConfig::Mc22_2 => vec![
            L, R, C, LFE, Lb, Rb, Lsc, Rsc, Ls, Rs, LFE2, C, Tfl, Tfr, Tfc, Tc, Tbl, Tbr,
            Tsl, Tsr, Tbc, Bfl, Bfr, Bfc,
        ],
        ChannelConfig::Hoa1 | ChannelConfig::Hoa2 | ChannelConfig::Hoa3 => {
            crate::hoa_bed::HOA_BED_LABELS.to_vec()
        }
    }
}

pub fn build_channel_labels(header: &FrameHeader) -> Vec<RChannelLabel> {
    match header.profile {
        CodecProfile::ChannelBased => header
            .channel_config
            .map(channel_labels_for_config)
            .unwrap_or_else(|| vec![RChannelLabel::Unknown; usize::from(header.channels)]),
        CodecProfile::Hoa => crate::hoa_bed::HOA_BED_LABELS.to_vec(),
        CodecProfile::Mixed => {
            let mut labels = match header.sound_bed_type {
                Some(SoundBedType::ChannelBed) => header
                    .channel_config
                    .map(channel_labels_for_config)
                    .unwrap_or_else(|| {
                        vec![RChannelLabel::Unknown; usize::from(header.bed_channels)]
                    }),
                _ => Vec::new(),
            };
            labels.resize(
                labels.len() + usize::from(header.objects),
                RChannelLabel::Object,
            );
            labels
        }
    }
}

pub fn source_label_for_header(header: &FrameHeader) -> String {
    match header.profile {
        CodecProfile::ChannelBased => match header.channel_config {
            Some(cfg) => format!("Audio Vivid {cfg}"),
            None => format!("Audio Vivid {}ch", header.channels),
        },
        CodecProfile::Mixed => match (header.sound_bed_type, header.channel_config) {
            (Some(SoundBedType::ChannelBed), Some(cfg)) => {
                format!("Audio Vivid Mix ({cfg} + {} obj)", header.objects)
            }
            _ => format!("Audio Vivid ({} obj)", header.objects),
        },
        CodecProfile::Hoa => match header.hoa_order {
            Some(order) => format!("Audio Vivid HOA{order}"),
            None => "Audio Vivid HOA".to_owned(),
        },
    }
}

fn linear_to_db_i8(linear: f32) -> i8 {
    if linear <= 0.0 {
        return -128;
    }
    let db = 20.0 * linear.log10();
    db.round().clamp(-128.0, 127.0) as i8
}

/// Convert AVS3-P3 `DynamicObjectPosition` to Omniphony Cartesian `[x, y, z]`
/// (`+X` right, `+Y` front, `+Z` up) so all `orender` bridges share one format.
fn to_omniphony_cartesian(pos: DynamicObjectPosition) -> [f64; 3] {
    match pos {
        DynamicObjectPosition::Polar {
            azimuth,
            elevation,
            distance,
        } => {
            let az_omni = f64::from(-azimuth).to_radians();
            let el = f64::from(elevation).to_radians();
            let d = f64::from(distance.max(0.0));
            let cos_el = el.cos();
            [d * cos_el * az_omni.sin(), d * cos_el * az_omni.cos(), d * el.sin()]
        }
        DynamicObjectPosition::Cartesian { x, y, z } => {
            [f64::from(x), f64::from(y), f64::from(z)]
        }
    }
}

/// Convert AVS3-P3 `DynamicObjectPosition` to Omniphony polar `[azimuth_deg, elevation_deg, distance]`.
/// AVS3-P3 polar uses ADM convention (positive azimuth = left, negative = right).
/// Omniphony polar uses negative = left, positive = right.
#[allow(dead_code)]
fn to_omniphony_polar(pos: DynamicObjectPosition) -> [f64; 3] {
    match pos {
        DynamicObjectPosition::Polar {
            azimuth,
            elevation,
            distance,
        } => [
            f64::from(-azimuth).clamp(-180.0, 180.0),
            f64::from(elevation).clamp(-90.0, 90.0),
            f64::from(distance.max(0.0)),
        ],
        DynamicObjectPosition::Cartesian { x, y, z } => {
            let xf = f64::from(x);
            let yf = f64::from(y);
            let zf = f64::from(z);
            let dist = (xf * xf + yf * yf + zf * zf).sqrt();
            if dist <= 1e-6 {
                [0.0, 0.0, 0.0]
            } else {
                // ADM Cartesian: +X right, +Y front, +Z up -> Omniphony az = atan2(x, y)
                let az = xf.atan2(yf).to_degrees();
                let el = (zf / dist).clamp(-1.0, 1.0).asin().to_degrees();
                [az, el, dist]
            }
        }
    }
}

fn to_omniphony_size(extent: Option<DynamicObjectExtent>) -> [f64; 3] {
    match extent {
        Some(DynamicObjectExtent::Polar {
            width,
            height,
            depth,
        }) => [
            f64::from((width / 360.0).clamp(0.0, 1.0)),
            f64::from(depth.clamp(0.0, 1.0)),
            f64::from((height / 180.0).clamp(0.0, 1.0)),
        ],
        Some(DynamicObjectExtent::Cartesian {
            width_x,
            height_y,
            depth_z,
        }) => [
            f64::from(width_x.clamp(0.0, 1.0)),
            f64::from(depth_z.clamp(0.0, 1.0)),
            f64::from(height_y.clamp(0.0, 1.0)),
        ],
        None => [0.0, 0.0, 0.0],
    }
}

pub fn build_metadata_frame(
    header: &FrameHeader,
    meta: Option<&FrameMetadata>,
    sample_pos: u64,
    emit_declarations: bool,
) -> Option<RMetadataFrame> {
    if header.profile != CodecProfile::Mixed || header.objects == 0 {
        return None;
    }

    let bed_channels = match header.sound_bed_type {
        Some(SoundBedType::ChannelBed) => u32::from(header.bed_channels),
        _ => 0,
    };

    let mut object_channels = RVec::new();
    let mut name_updates = RVec::new();

    if emit_declarations {
        for obj_idx in 0..u32::from(header.objects) {
            object_channels.push(RObjectChannel {
                id: obj_idx,
                channel: bed_channels + obj_idx,
            });
        }
        if let Some(static_meta) = meta.and_then(|m| m.static_metadata()) {
            for obj in static_meta.basic.objects.iter() {
                if let Some(raw_name) = obj.name {
                    let end = raw_name.iter().position(|&b| b == 0).unwrap_or(raw_name.len());
                    let name = String::from_utf8_lossy(&raw_name[..end]).trim().to_owned();
                    if !name.is_empty() {
                        name_updates.push(RNameUpdate {
                            id: u32::from(obj.index),
                            name: RString::from(name),
                        });
                    }
                }
            }
        }
    }

    let mut events = RVec::new();
    if let Some(dyn_meta) = meta.and_then(|m| m.dynamic_metadata()) {
        for (idx, obj) in dyn_meta.objects.iter().enumerate() {
            let id = u32::from(obj.transport_channel_reference)
                .checked_sub(bed_channels)
                .unwrap_or(idx as u32);
            if id >= u32::from(header.objects) {
                continue;
            }
            let (has_pos, pos, size, gain_db, ramp_duration) = if let Some(l1) = obj.level1 {
                let gain = if obj.muted {
                    -128
                } else {
                    l1.gain.map(linear_to_db_i8).unwrap_or(0)
                };
                let ramp = if l1.jump_position {
                    0
                } else {
                    header.samples_per_channel
                };
                (
                    true,
                    to_omniphony_cartesian(l1.position),
                    to_omniphony_size(l1.extent),
                    gain,
                    ramp,
                )
            } else {
                (false, [0.0, 0.0, 0.0], [0.0, 0.0, 0.0], 0, 0)
            };

            events.push(REvent {
                id,
                sample_pos,
                has_pos,
                pos,
                gain_db,
                size,
                ramp_duration,
            });
        }
    }

    if events.is_empty() && object_channels.is_empty() && name_updates.is_empty() {
        return None;
    }

    Some(RMetadataFrame {
        events,
        object_channels,
        channel_gains: RVec::new(),
        name_updates,
        sample_pos,
        ramp_duration: header.samples_per_channel,
    })
}

pub fn coordinate_format() -> RCoordinateFormat {
    RCoordinateFormat::Cartesian
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn polar_azimuth_sign_flips_adm_to_omniphony() {
        // ADM +30 deg is left; Omniphony -30 deg is left.
        let p = to_omniphony_polar(DynamicObjectPosition::Polar {
            azimuth: 30.0,
            elevation: 15.0,
            distance: 1.0,
        });
        assert_eq!(p, [-30.0, 15.0, 1.0]);

        let c = to_omniphony_cartesian(DynamicObjectPosition::Polar {
            azimuth: 30.0,
            elevation: 0.0,
            distance: 1.0,
        });
        assert!((c[0] - (-0.5)).abs() < 1e-6);
        assert!((c[1] - (3.0_f64.sqrt() / 2.0)).abs() < 1e-6);
        assert!(c[2].abs() < 1e-6);
    }
}
