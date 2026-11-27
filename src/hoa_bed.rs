use bridge_api::{RChannelLabel, RChannelPose};

/// BS.2051 System J (7.1.4) virtual speaker bed used to project HOA (1st-3rd order).
pub const HOA_BED_LABELS: [RChannelLabel; 12] = [
    RChannelLabel::L,
    RChannelLabel::R,
    RChannelLabel::C,
    RChannelLabel::LFE,
    RChannelLabel::Ls,
    RChannelLabel::Rs,
    RChannelLabel::Lb,
    RChannelLabel::Rb,
    RChannelLabel::Tfl,
    RChannelLabel::Tfr,
    RChannelLabel::Tbl,
    RChannelLabel::Tbr,
];

/// Nominal BS.2051 System J speaker angles (azimuth deg, elevation deg) in
/// bridge_api polar convention: azimuth 0=front, negative=left, positive=right.
const HOA_SPEAKER_ANGLES: [(RChannelLabel, f32, f32); 11] = [
    (RChannelLabel::L, -30.0, 0.0),
    (RChannelLabel::R, 30.0, 0.0),
    (RChannelLabel::C, 0.0, 0.0),
    (RChannelLabel::Ls, -110.0, 0.0),
    (RChannelLabel::Rs, 110.0, 0.0),
    (RChannelLabel::Lb, -135.0, 0.0),
    (RChannelLabel::Rb, 135.0, 0.0),
    (RChannelLabel::Tfl, -45.0, 35.0),
    (RChannelLabel::Tfr, 45.0, 35.0),
    (RChannelLabel::Tbl, -135.0, 35.0),
    (RChannelLabel::Tbr, 135.0, 35.0),
];

pub fn hoa_bed_poses() -> Vec<RChannelPose> {
    HOA_SPEAKER_ANGLES
        .iter()
        .map(|&(label, azimuth_deg, elevation_deg)| RChannelPose {
            label,
            azimuth_deg,
            elevation_deg,
        })
        .collect()
}

/// Evaluate real SN3D spherical harmonics in ACN order (0..16) for a direction.
/// Omniphony polar convention: azimuth 0=front, negative=left, positive=right.
/// Ambisonics standard: phi = -azimuth (positive=left), theta = elevation.
fn sn3d_acn_basis(az_deg: f32, el_deg: f32, order: u8) -> [f32; 16] {
    let phi = (-az_deg).to_radians();
    let el = el_deg.to_radians();
    let (sp, cp) = phi.sin_cos();
    let (se, ce) = el.sin_cos();
    let s2p = (2.0 * phi).sin();
    let c2p = (2.0 * phi).cos();
    let s3p = (3.0 * phi).sin();
    let c3p = (3.0 * phi).cos();

    let mut y = [0.0f32; 16];
    // Order 0 (ACN 0)
    y[0] = 1.0;
    if order < 1 {
        return y;
    }
    // Order 1 (ACN 1..3)
    y[1] = ce * sp;
    y[2] = se;
    y[3] = ce * cp;
    if order < 2 {
        return y;
    }
    // Order 2 (ACN 4..8), SN3D
    let s3_2 = 0.866_025_4_f32; // sqrt(3)/2
    y[4] = s3_2 * ce * ce * s2p;
    y[5] = s3_2 * 2.0 * se * ce * sp;
    y[6] = 0.5 * (3.0 * se * se - 1.0);
    y[7] = s3_2 * 2.0 * se * ce * cp;
    y[8] = s3_2 * ce * ce * c2p;
    if order < 3 {
        return y;
    }
    // Order 3 (ACN 9..15), SN3D
    let k31 = (3.0f32 / 8.0).sqrt();
    let k32 = (15.0f32).sqrt() * 0.5;
    let k33 = (5.0f32 / 8.0).sqrt();
    let ce2 = ce * ce;
    let se2 = se * se;
    y[9] = k33 * ce2 * ce * s3p;
    y[10] = k32 * se * ce2 * s2p;
    y[11] = k31 * ce * (5.0 * se2 - 1.0) * sp;
    y[12] = 0.5 * se * (5.0 * se2 - 3.0);
    y[13] = k31 * ce * (5.0 * se2 - 1.0) * cp;
    y[14] = k32 * se * ce2 * c2p;
    y[15] = k33 * ce2 * ce * c3p;
    y
}

/// Precomputed decoding matrix: `[speaker_idx 0..12][acn_idx 0..16]`.
pub struct HoaBedProjector {
    order: u8,
    acn_channels: usize,
    matrix: [[f32; 16]; 12],
}

impl HoaBedProjector {
    pub fn new(order: u8) -> Self {
        let clamped_order = order.clamp(1, 3);
        let acn_channels = usize::from(clamped_order + 1) * usize::from(clamped_order + 1);
        let mut matrix = [[0.0f32; 16]; 12];
        // Simple sampling decoder scaled by 1 / N_speakers (LFE at index 3 remains 0).
        let norm = 1.0 / (HOA_SPEAKER_ANGLES.len() as f32);
        for (spk_idx, &label) in HOA_BED_LABELS.iter().enumerate() {
            if let Some(&(_, az, el)) = HOA_SPEAKER_ANGLES.iter().find(|&&(l, _, _)| l == label) {
                let y = sn3d_acn_basis(az, el, clamped_order);
                for acn in 0..acn_channels {
                    matrix[spk_idx][acn] = y[acn] * norm;
                }
            }
        }
        Self {
            order: clamped_order,
            acn_channels,
            matrix,
        }
    }

    pub fn order(&self) -> u8 {
        self.order
    }

    /// Project interleaved ACN `f32` samples (`samples_per_ch * acn_channels`) into
    /// interleaved 12-channel 7.1.4 bed `f32` samples.
    pub fn project(&self, acn_pcm: &[f32], samples_per_ch: usize, out_bed: &mut Vec<f32>) {
        out_bed.clear();
        out_bed.resize(samples_per_ch * 12, 0.0);
        for s in 0..samples_per_ch {
            let in_base = s * self.acn_channels;
            let out_base = s * 12;
            for spk in 0..12 {
                if spk == 3 {
                    continue; // LFE
                }
                let mut sum = 0.0f32;
                let row = &self.matrix[spk];
                for acn in 0..self.acn_channels {
                    sum += acn_pcm[in_base + acn] * row[acn];
                }
                out_bed[out_base + spk] = sum;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hoa_bed_projector_preserves_omnidirectional_energy() {
        let proj = HoaBedProjector::new(1);
        let acn = [1.0f32, 0.0, 0.0, 0.0];
        let mut bed = Vec::new();
        proj.project(&acn, 1, &mut bed);
        assert_eq!(bed.len(), 12);
        assert_eq!(bed[3], 0.0); // LFE is silent
        assert!(bed[0] > 0.0 && bed[1] > 0.0 && bed[2] > 0.0);
    }
}
