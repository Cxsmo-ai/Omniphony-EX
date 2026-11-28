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

const MAX_HOA_ORDER: usize = 7;
const MAX_HOA_CHANNELS: usize = (MAX_HOA_ORDER + 1) * (MAX_HOA_ORDER + 1); // 64

/// Evaluate real SN3D spherical harmonics in ACN order (up to order 7 / 64 channels)
/// using exact Associated Legendre Polynomials without Condon-Shortley phase.
/// Omniphony polar convention: azimuth 0=front, negative=left, positive=right.
/// Ambisonics standard: phi = -azimuth (positive=left), theta = elevation.
fn sn3d_acn_basis(az_deg: f32, el_deg: f32, order: u8) -> [f32; MAX_HOA_CHANNELS] {
    let max_l = usize::from(order).min(MAX_HOA_ORDER);
    let phi = f64::from(-az_deg).to_radians();
    let el = f64::from(el_deg).to_radians();
    let (se, ce) = el.sin_cos();

    let mut p = [[0.0_f64; MAX_HOA_ORDER + 1]; MAX_HOA_ORDER + 1];
    p[0][0] = 1.0;
    for m in 1..=max_l {
        p[m][m] = ((2 * m - 1) as f64) * ce * p[m - 1][m - 1];
    }
    for m in 0..max_l {
        p[m + 1][m] = ((2 * m + 1) as f64) * se * p[m][m];
    }
    for m in 0..=max_l {
        for l in (m + 2)..=max_l {
            p[l][m] = (((2 * l - 1) as f64) * se * p[l - 1][m]
                - ((l + m - 1) as f64) * p[l - 2][m])
                / ((l - m) as f64);
        }
    }

    let mut y = [0.0_f32; MAX_HOA_CHANNELS];
    for l in 0..=max_l {
        let center = l * l + l;
        y[center] = p[l][0] as f32;
        for m in 1..=l {
            // (l - m)! / (l + m)!
            let mut ratio = 1.0_f64;
            for k in (l - m + 1)..=(l + m) {
                ratio /= k as f64;
            }
            let norm = (2.0 * ratio).sqrt();
            let val = norm * p[l][m];
            let (sm, cm) = ((m as f64) * phi).sin_cos();
            y[center + m] = (val * cm) as f32;
            y[center - m] = (val * sm) as f32;
        }
    }
    y
}

/// Precomputed decoding matrix: `[speaker_idx 0..12][acn_idx 0..64]` (supports HOA1..HOA7).
pub struct HoaBedProjector {
    acn_channels: usize,
    matrix: [[f32; MAX_HOA_CHANNELS]; 12],
}

impl HoaBedProjector {
    pub fn new(order: u8) -> Self {
        let clamped_order = order.clamp(1, MAX_HOA_ORDER as u8);
        let acn_channels = usize::from(clamped_order + 1) * usize::from(clamped_order + 1);
        let mut matrix = [[0.0f32; MAX_HOA_CHANNELS]; 12];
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
            acn_channels,
            matrix,
        }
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
