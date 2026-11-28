use abi_stable::std_types::{RString, RVec};
use avs3a::header::{ChannelConfig, CodecProfile, FrameHeader, SoundBedType};
use avs3a::metadata::{
    DynamicObjectExtent, DynamicObjectPosition, FrameMetadata, MetadataGain, MetadataGainUnit,
    StaticMetadata,
};
use bridge_api::{
    RChannelGain, RChannelLabel, RChannelPose, RChannelTag, RCoordinateFormat, REvent,
    RMetadataFrame, RNameUpdate, RObjectChannel,
};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub enum PresentationSelection {
    #[default]
    Default,
    Language(&'static str),
    Content(u8),
    Object(u8),
}

impl PresentationSelection {
    pub fn parse(raw: &str) -> Self {
        let trimmed = raw.trim();
        let lower = trimmed.to_ascii_lowercase();
        if lower.is_empty() || lower == "best" || lower == "default" || lower == "auto" {
            return Self::Default;
        }
        if let Some(rest) = lower.strip_prefix("content:") {
            if let Ok(idx) = rest.parse::<u8>() {
                return Self::Content(idx);
            }
        }
        if let Some(rest) = lower.strip_prefix("object:") {
            if let Ok(idx) = rest.parse::<u8>() {
                return Self::Object(idx);
            }
        }
        let lang = lower.strip_prefix("lang:").unwrap_or(&lower);
        match lang {
            "zh" | "zho" | "chi" | "cmn" => Self::Language("zh"),
            "en" | "eng" => Self::Language("en"),
            "fr" | "fra" | "fre" => Self::Language("fr"),
            "es" | "spa" => Self::Language("es"),
            "pt" | "por" => Self::Language("pt"),
            "de" | "deu" | "ger" => Self::Language("de"),
            _ => Self::Default,
        }
    }
}

fn object_language<'a>(static_meta: &StaticMetadata, obj_index: u8) -> Option<&'static str> {
    let obj_lang = static_meta
        .basic
        .objects
        .iter()
        .find(|o| o.index == obj_index)
        .and_then(|o| av3a_language_to_bcp47(o.language));
    let content_lang = static_meta
        .basic
        .contents
        .iter()
        .find(|c| c.object_references.iter().any(|&idx| idx == obj_index))
        .and_then(|c| av3a_language_to_bcp47(c.language));
    obj_lang
        .or(content_lang)
        .or_else(|| av3a_language_to_bcp47(static_meta.basic.programme.language))
}

pub fn is_object_active(
    static_meta: Option<&StaticMetadata>,
    obj_index: u8,
    selection: &PresentationSelection,
) -> bool {
    let Some(static_meta) = static_meta else {
        return true;
    };
    if let Some(obj) = static_meta.basic.objects.iter().find(|o| o.index == obj_index) {
        if obj.muted {
            return false;
        }
    }

    if let PresentationSelection::Object(target) = selection {
        for content in static_meta.basic.contents.iter() {
            for group in content.complementary_object_groups.iter() {
                if group.object_references.iter().any(|&id| id == obj_index)
                    && group.object_references.iter().any(|&id| id == *target)
                {
                    return obj_index == *target;
                }
            }
        }
        return true;
    }

    if let PresentationSelection::Content(target_content) = selection {
        let in_target = static_meta
            .basic
            .contents
            .iter()
            .find(|c| c.index == *target_content)
            .is_some_and(|c| c.object_references.iter().any(|&id| id == obj_index));
        let in_any_content = static_meta
            .basic
            .contents
            .iter()
            .any(|c| c.object_references.iter().any(|&id| id == obj_index));
        if in_any_content && !in_target {
            return false;
        }
    }

    for content in static_meta.basic.contents.iter() {
        for group in content.complementary_object_groups.iter() {
            if !group.object_references.iter().any(|&id| id == obj_index) {
                continue;
            }
            let chosen = match selection {
                PresentationSelection::Language(lang) => group
                    .object_references
                    .iter()
                    .copied()
                    .find(|&id| object_language(static_meta, id) == Some(*lang))
                    .or_else(|| group.object_references.iter().copied().next()),
                _ => group.object_references.iter().copied().next(),
            };
            if let Some(chosen_id) = chosen {
                return obj_index == chosen_id;
            }
        }
    }

    if let PresentationSelection::Language(lang) = selection {
        let matching_dialogue_exists = static_meta.basic.contents.iter().any(|c| {
            c.dialogue.is_some() && av3a_language_to_bcp47(c.language) == Some(*lang)
        });
        if matching_dialogue_exists {
            if let Some(content) = static_meta
                .basic
                .contents
                .iter()
                .find(|c| c.object_references.iter().any(|&id| id == obj_index))
            {
                if content.dialogue.is_some()
                    && av3a_language_to_bcp47(content.language) != Some(*lang)
                {
                    return false;
                }
            }
        }
    }

    true
}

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

fn metadata_gain_to_db_i8(gain: MetadataGain) -> i8 {
    match gain.unit {
        MetadataGainUnit::Linear => linear_to_db_i8(gain.value),
        MetadataGainUnit::Decibels => gain.value.round().clamp(-128.0, 127.0) as i8,
    }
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
    selection: &PresentationSelection,
) -> Option<RMetadataFrame> {
    if header.profile != CodecProfile::Mixed || header.objects == 0 {
        return None;
    }

    let bed_channels = match header.sound_bed_type {
        Some(SoundBedType::ChannelBed) => u32::from(header.bed_channels),
        _ => 0,
    };

    let static_meta = meta.and_then(|m| m.static_metadata());
    let mut object_channels = RVec::new();
    let mut channel_gains = RVec::new();
    let mut name_updates = RVec::new();

    if emit_declarations {
        for obj_idx in 0..u32::from(header.objects) {
            object_channels.push(RObjectChannel {
                id: obj_idx,
                channel: bed_channels + obj_idx,
            });
        }
        if let Some(static_meta) = static_meta {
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
            for ch in static_meta.basic.channels.iter() {
                if u32::from(ch.index) < bed_channels {
                    if let Some(gain) = ch.gain {
                        channel_gains.push(RChannelGain {
                            channel: u32::from(ch.index),
                            gain_db: metadata_gain_to_db_i8(gain),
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
            let static_obj = static_meta.and_then(|s| {
                s.basic
                    .objects
                    .iter()
                    .find(|o| u32::from(o.index) == id)
            });
            let static_muted = !is_object_active(static_meta, id as u8, selection);
            let static_gain_db = static_obj
                .and_then(|o| o.gain)
                .map(metadata_gain_to_db_i8)
                .unwrap_or(0);
            let (has_pos, pos, size, gain_db, ramp_duration) = if let Some(l1) = obj.level1 {
                let gain = if obj.muted || static_muted {
                    -128
                } else {
                    l1.gain.map(linear_to_db_i8).unwrap_or(static_gain_db)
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
                (
                    false,
                    [0.0, 0.0, 0.0],
                    [0.0, 0.0, 0.0],
                    if obj.muted || static_muted { -128 } else { static_gain_db },
                    0,
                )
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

    if events.is_empty()
        && object_channels.is_empty()
        && channel_gains.is_empty()
        && name_updates.is_empty()
    {
        return None;
    }

    Some(RMetadataFrame {
        events,
        object_channels,
        channel_gains,
        name_updates,
        sample_pos,
        ramp_duration: header.samples_per_channel,
    })
}

pub fn av3a_language_to_bcp47(language: Option<u8>) -> Option<&'static str> {
    match language {
        Some(0) => Some("zh"),
        Some(1) => Some("en"),
        Some(2) => Some("fr"),
        Some(3) => Some("es"),
        Some(4) => Some("pt"),
        Some(5) => Some("de"),
        _ => None,
    }
}

pub fn build_channel_tags(
    header: &FrameHeader,
    meta: Option<&FrameMetadata>,
    selection: &PresentationSelection,
) -> Vec<RChannelTag> {
    let Some(static_meta) = meta.and_then(|m| m.static_metadata()) else {
        return Vec::new();
    };

    let bed_channels = match header.profile {
        CodecProfile::ChannelBased => u32::from(header.channels),
        CodecProfile::Mixed => match header.sound_bed_type {
            Some(SoundBedType::ChannelBed) => u32::from(header.bed_channels),
            _ => 0,
        },
        CodecProfile::Hoa => return Vec::new(),
    };
    let total_channels = bed_channels + u32::from(header.objects);

    let mut dialogue_channels = Vec::new();
    let mut dialogue_language: Option<&'static str> = None;
    for obj in static_meta.basic.objects.iter() {
        if !is_object_active(Some(static_meta), obj.index, selection) {
            continue;
        }
        let matching_content = static_meta.basic.contents.iter().find(|content| {
            content
                .object_references
                .iter()
                .any(|&idx| idx == obj.index)
        });
        let content_has_dialogue = matching_content.is_some_and(|c| c.dialogue.is_some());
        if obj.dialogue.is_none() && !content_has_dialogue {
            continue;
        }

        if dialogue_language.is_none() {
            dialogue_language = av3a_language_to_bcp47(obj.language)
                .or_else(|| av3a_language_to_bcp47(matching_content.and_then(|c| c.language)))
                .or_else(|| av3a_language_to_bcp47(static_meta.basic.programme.language));
        }

        if header.profile == CodecProfile::Mixed && u32::from(obj.index) < u32::from(header.objects)
        {
            let ch = bed_channels + u32::from(obj.index);
            if ch < total_channels && !dialogue_channels.contains(&ch) {
                dialogue_channels.push(ch);
            }
        }

        for &pack_idx in obj.pack_references.iter() {
            if let Some(pack) = static_meta
                .basic
                .packs
                .iter()
                .find(|p| p.index == pack_idx)
            {
                for ch_ref in pack.channels.iter() {
                    let ch = u32::from(ch_ref.channel_index);
                    if ch < total_channels && !dialogue_channels.contains(&ch) {
                        dialogue_channels.push(ch);
                    }
                }
            }
        }
    }

    if dialogue_channels.is_empty() {
        return Vec::new();
    }
    dialogue_channels.sort_unstable();

    let mut channels = RVec::with_capacity(dialogue_channels.len());
    channels.extend(dialogue_channels);

    vec![RChannelTag {
        kind: RString::from("dialogue"),
        language: RString::from(dialogue_language.unwrap_or("")),
        label: RString::from("Dialogue"),
        channels,
    }]
}

pub fn build_fixed_channel_poses(
    header: &FrameHeader,
    meta: Option<&FrameMetadata>,
) -> Vec<RChannelPose> {
    if header.profile == CodecProfile::Hoa {
        return Vec::new();
    }
    let Some(static_meta) = meta.and_then(|m| m.static_metadata()) else {
        return Vec::new();
    };
    let labels = build_channel_labels(header);
    let mut poses = Vec::new();
    for ch in static_meta.basic.channels.iter() {
        let Some(pos) = ch.direct_speaker_position else {
            continue;
        };
        let Some(&label) = labels.get(usize::from(ch.index)) else {
            continue;
        };
        if matches!(label, RChannelLabel::Object | RChannelLabel::Unknown) {
            continue;
        }
        poses.push(RChannelPose {
            label,
            azimuth_deg: (-pos.azimuth).clamp(-180.0, 180.0),
            elevation_deg: pos.elevation.clamp(-90.0, 90.0),
        });
    }
    poses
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

    #[test]
    fn av3a_language_codes_map_per_gyt_363() {
        assert_eq!(av3a_language_to_bcp47(Some(0)), Some("zh"));
        assert_eq!(av3a_language_to_bcp47(Some(1)), Some("en"));
        assert_eq!(av3a_language_to_bcp47(Some(2)), Some("fr"));
        assert_eq!(av3a_language_to_bcp47(Some(3)), Some("es"));
        assert_eq!(av3a_language_to_bcp47(Some(4)), Some("pt"));
        assert_eq!(av3a_language_to_bcp47(Some(5)), Some("de"));
        assert_eq!(av3a_language_to_bcp47(Some(6)), None);
        assert_eq!(av3a_language_to_bcp47(None), None);
    }

    #[test]
    fn presentation_selection_parses_variants() {
        assert_eq!(PresentationSelection::parse(""), PresentationSelection::Default);
        assert_eq!(PresentationSelection::parse("best"), PresentationSelection::Default);
        assert_eq!(PresentationSelection::parse("default"), PresentationSelection::Default);
        assert_eq!(PresentationSelection::parse("lang:en"), PresentationSelection::Language("en"));
        assert_eq!(PresentationSelection::parse("zh"), PresentationSelection::Language("zh"));
        assert_eq!(PresentationSelection::parse("deu"), PresentationSelection::Language("de"));
        assert_eq!(PresentationSelection::parse("content:2"), PresentationSelection::Content(2));
        assert_eq!(PresentationSelection::parse("object:1"), PresentationSelection::Object(1));
        assert!(is_object_active(None, 0, &PresentationSelection::Language("en")));
    }
}
