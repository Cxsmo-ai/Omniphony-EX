use std::f32::consts::PI;

use avs3a::metadata::{VrAudioEffectMetadata, VrDrcMetadata, VrEqBandMetadata};

const MAX_CHANNELS: usize = 32;
const MAX_EQ_BANDS: usize = 11;

#[derive(Clone, Copy, Default)]
struct BiquadState {
    z1: f32,
    z2: f32,
}

#[derive(Clone, Copy)]
struct BiquadCoeffs {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
}

impl BiquadCoeffs {
    fn from_band(band: &VrEqBandMetadata, sample_rate: f32) -> Option<Self> {
        if sample_rate <= 0.0
            || band.center_frequency <= 0.0
            || band.center_frequency >= sample_rate * 0.495
        {
            return None;
        }
        let q = band.q.max(0.05);
        let w0 = 2.0 * PI * band.center_frequency / sample_rate;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let a = 10.0_f32.powf(band.gain / 40.0);
        let alpha = sin_w0 / (2.0 * q);

        let (b0, b1, b2, a0, a1, a2) = match band.eq_type {
            // Peaking EQ
            0 => (
                1.0 + alpha * a,
                -2.0 * cos_w0,
                1.0 - alpha * a,
                1.0 + alpha / a,
                -2.0 * cos_w0,
                1.0 - alpha / a,
            ),
            // Low-shelf
            1 => {
                let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;
                (
                    a * ((a + 1.0) - (a - 1.0) * cos_w0 + two_sqrt_a_alpha),
                    2.0 * a * ((a - 1.0) - (a + 1.0) * cos_w0),
                    a * ((a + 1.0) - (a - 1.0) * cos_w0 - two_sqrt_a_alpha),
                    (a + 1.0) + (a - 1.0) * cos_w0 + two_sqrt_a_alpha,
                    -2.0 * ((a - 1.0) + (a + 1.0) * cos_w0),
                    (a + 1.0) + (a - 1.0) * cos_w0 - two_sqrt_a_alpha,
                )
            }
            // High-shelf
            2 => {
                let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;
                (
                    a * ((a + 1.0) + (a - 1.0) * cos_w0 + two_sqrt_a_alpha),
                    -2.0 * a * ((a - 1.0) + (a + 1.0) * cos_w0),
                    a * ((a + 1.0) + (a - 1.0) * cos_w0 - two_sqrt_a_alpha),
                    (a + 1.0) - (a - 1.0) * cos_w0 + two_sqrt_a_alpha,
                    2.0 * ((a - 1.0) - (a + 1.0) * cos_w0),
                    (a + 1.0) - (a - 1.0) * cos_w0 - two_sqrt_a_alpha,
                )
            }
            // Low-pass
            3 => (
                (1.0 - cos_w0) * 0.5,
                1.0 - cos_w0,
                (1.0 - cos_w0) * 0.5,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
            // High-pass
            4 => (
                (1.0 + cos_w0) * 0.5,
                -(1.0 + cos_w0),
                (1.0 + cos_w0) * 0.5,
                1.0 + alpha,
                -2.0 * cos_w0,
                1.0 - alpha,
            ),
            _ => return None,
        };

        if a0.abs() < 1e-12 {
            return None;
        }
        Some(Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
        })
    }

    #[inline]
    fn process(&self, state: &mut BiquadState, x: f32) -> f32 {
        let y = self.b0 * x + state.z1;
        state.z1 = self.b1 * x - self.a1 * y + state.z2;
        state.z2 = self.b2 * x - self.a2 * y;
        y
    }
}

/// Source-authored VR `AudioEffect()` processor (T/AI 109.3-2023 §9.22):
/// executes `effectChain` 0..5 across Gain, 11-band Biquad EQ, and linked-channel DRC.
pub struct VrAudioEffectProcessor {
    eq_states: [[BiquadState; MAX_EQ_BANDS]; MAX_CHANNELS],
    drc_env: f32,
}

impl Default for VrAudioEffectProcessor {
    fn default() -> Self {
        Self::new()
    }
}

impl VrAudioEffectProcessor {
    pub fn new() -> Self {
        Self {
            eq_states: [[BiquadState::default(); MAX_EQ_BANDS]; MAX_CHANNELS],
            drc_env: 0.0,
        }
    }

    pub fn reset(&mut self) {
        self.eq_states = [[BiquadState::default(); MAX_EQ_BANDS]; MAX_CHANNELS];
        self.drc_env = 0.0;
    }

    pub fn apply_interleaved(
        &mut self,
        effect: &VrAudioEffectMetadata,
        sample_rate: u32,
        channels: usize,
        samples_per_ch: usize,
        pcm: &mut [f32],
    ) {
        if channels == 0 || samples_per_ch == 0 || pcm.len() < channels * samples_per_ch {
            return;
        }
        let chain = effect.effect_chain.unwrap_or(0);
        if chain > 5 {
            return;
        }
        match chain {
            0 => {
                self.apply_gain(effect.gain, channels, samples_per_ch, pcm);
                self.apply_eq(&effect.eq_bands, sample_rate as f32, channels, samples_per_ch, pcm);
                if let Some(drc) = effect.drc {
                    self.apply_drc(&drc, sample_rate as f32, channels, samples_per_ch, pcm);
                }
            }
            1 => {
                self.apply_gain(effect.gain, channels, samples_per_ch, pcm);
                if let Some(drc) = effect.drc {
                    self.apply_drc(&drc, sample_rate as f32, channels, samples_per_ch, pcm);
                }
                self.apply_eq(&effect.eq_bands, sample_rate as f32, channels, samples_per_ch, pcm);
            }
            2 => {
                self.apply_eq(&effect.eq_bands, sample_rate as f32, channels, samples_per_ch, pcm);
                if let Some(drc) = effect.drc {
                    self.apply_drc(&drc, sample_rate as f32, channels, samples_per_ch, pcm);
                }
                self.apply_gain(effect.gain, channels, samples_per_ch, pcm);
            }
            3 => {
                self.apply_eq(&effect.eq_bands, sample_rate as f32, channels, samples_per_ch, pcm);
                self.apply_gain(effect.gain, channels, samples_per_ch, pcm);
                if let Some(drc) = effect.drc {
                    self.apply_drc(&drc, sample_rate as f32, channels, samples_per_ch, pcm);
                }
            }
            4 => {
                if let Some(drc) = effect.drc {
                    self.apply_drc(&drc, sample_rate as f32, channels, samples_per_ch, pcm);
                }
                self.apply_eq(&effect.eq_bands, sample_rate as f32, channels, samples_per_ch, pcm);
                self.apply_gain(effect.gain, channels, samples_per_ch, pcm);
            }
            5 => {
                if let Some(drc) = effect.drc {
                    self.apply_drc(&drc, sample_rate as f32, channels, samples_per_ch, pcm);
                }
                self.apply_gain(effect.gain, channels, samples_per_ch, pcm);
                self.apply_eq(&effect.eq_bands, sample_rate as f32, channels, samples_per_ch, pcm);
            }
            _ => unreachable!(),
        }
    }

    fn apply_gain(
        &self,
        gain_db: Option<f32>,
        channels: usize,
        samples_per_ch: usize,
        pcm: &mut [f32],
    ) {
        let Some(db) = gain_db else {
            return;
        };
        if db.abs() < 1e-4 {
            return;
        }
        let lin = 10.0_f32.powf(db / 20.0);
        for s in &mut pcm[..channels * samples_per_ch] {
            *s *= lin;
        }
    }

    fn apply_eq(
        &mut self,
        bands: &avs3a::metadata::MetadataList<VrEqBandMetadata, MAX_EQ_BANDS>,
        sample_rate: f32,
        channels: usize,
        samples_per_ch: usize,
        pcm: &mut [f32],
    ) {
        let active_ch = channels.min(MAX_CHANNELS);
        for (band_idx, band) in bands.iter().enumerate() {
            if band.eq_type == 0 && band.gain.abs() < 1e-4 {
                continue;
            }
            let Some(coeffs) = BiquadCoeffs::from_band(band, sample_rate) else {
                continue;
            };
            for ch in 0..active_ch {
                let state = &mut self.eq_states[ch][band_idx];
                for frame in 0..samples_per_ch {
                    let idx = frame * channels + ch;
                    pcm[idx] = coeffs.process(state, pcm[idx]);
                }
            }
        }
    }

    fn apply_drc(
        &mut self,
        drc: &VrDrcMetadata,
        sample_rate: f32,
        channels: usize,
        samples_per_ch: usize,
        pcm: &mut [f32],
    ) {
        if sample_rate <= 0.0 || drc.ratio <= 1.0 {
            return;
        }
        let pre_lin = 10.0_f32.powf(drc.pre_gain / 20.0);
        let post_lin = 10.0_f32.powf(drc.post_gain / 20.0);
        let atk_coeff = (-1.0 / (drc.attack_time.max(0.0001) * sample_rate)).exp();
        let rel_coeff = (-1.0 / (drc.release_time.max(0.001) * sample_rate)).exp();
        let slope = 1.0 - (1.0 / drc.ratio);
        let active_ch = channels.min(MAX_CHANNELS);
        let mut env = self.drc_env;

        for frame in 0..samples_per_ch {
            let base = frame * channels;
            let mut peak = 0.0_f32;
            for ch in 0..active_ch {
                let x = pcm[base + ch] * pre_lin;
                pcm[base + ch] = x;
                peak = peak.max(x.abs());
            }

            let coeff = if peak > env { atk_coeff } else { rel_coeff };
            env = coeff * env + (1.0 - coeff) * peak;

            let gain = if env > 1e-9 {
                let env_db = 20.0 * env.log10();
                if env_db > drc.threshold {
                    let over = env_db - drc.threshold;
                    10.0_f32.powf((-over * slope) / 20.0)
                } else {
                    1.0
                }
            } else {
                1.0
            };

            let total_gain = gain * post_lin;
            for ch in 0..active_ch {
                pcm[base + ch] *= total_gain;
            }
        }
        self.drc_env = env;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vr_gain_stage_scales_accurately() {
        let mut proc = VrAudioEffectProcessor::new();
        let effect = VrAudioEffectMetadata {
            effect_chain: Some(0),
            gain: Some(-6.0206), // ~0.5x
            ..Default::default()
        };
        let mut pcm = [1.0_f32, -1.0_f32, 0.5_f32, -0.5_f32];
        proc.apply_interleaved(&effect, 48_000, 2, 2, &mut pcm);
        assert!((pcm[0] - 0.5).abs() < 1e-3);
        assert!((pcm[1] + 0.5).abs() < 1e-3);
    }

    #[test]
    fn vr_drc_attenuates_peaks_above_threshold() {
        let mut proc = VrAudioEffectProcessor::new();
        let effect = VrAudioEffectMetadata {
            effect_chain: Some(4),
            drc: Some(VrDrcMetadata {
                attack_time: 0.0001,
                release_time: 0.05,
                threshold: -12.0,
                pre_gain: 0.0,
                post_gain: 0.0,
                ratio: 4.0,
            }),
            ..Default::default()
        };
        let mut pcm = vec![0.9_f32; 512];
        proc.apply_interleaved(&effect, 48_000, 1, 512, &mut pcm);
        assert!(pcm[511] < 0.5, "DRC should attenuate 0.9 peak below 0.5, got {}", pcm[511]);
    }

    #[test]
    fn vr_effect_all_six_chain_orders_and_reserved_bypass() {
        let mut proc = VrAudioEffectProcessor::new();
        for chain in 0..=5 {
            proc.reset();
            let effect = VrAudioEffectMetadata {
                effect_chain: Some(chain),
                gain: Some(-6.0),
                ..Default::default()
            };
            let mut pcm = [1.0_f32; 8];
            proc.apply_interleaved(&effect, 48_000, 2, 4, &mut pcm);
            assert!(pcm.iter().all(|s| s.is_finite() && *s < 0.6));
        }

        proc.reset();
        let reserved = VrAudioEffectMetadata {
            effect_chain: Some(6),
            gain: Some(-12.0),
            ..Default::default()
        };
        let mut untouched = [0.75_f32; 4];
        proc.apply_interleaved(&reserved, 48_000, 2, 2, &mut untouched);
        assert_eq!(untouched, [0.75_f32; 4]);
    }

    #[test]
    fn vr_effect_drc_linked_preserves_spatial_balance() {
        let mut proc = VrAudioEffectProcessor::new();
        let effect = VrAudioEffectMetadata {
            effect_chain: Some(0),
            drc: Some(VrDrcMetadata {
                attack_time: 0.0001,
                release_time: 0.05,
                threshold: -12.0,
                pre_gain: 0.0,
                post_gain: 0.0,
                ratio: 4.0,
            }),
            ..Default::default()
        };
        // Left = 0.8, Right = 0.2 (4:1 spatial ratio)
        let mut pcm = Vec::with_capacity(512 * 2);
        for _ in 0..512 {
            pcm.push(0.8);
            pcm.push(0.2);
        }
        proc.apply_interleaved(&effect, 48_000, 2, 512, &mut pcm);
        let l = pcm[511 * 2];
        let r = pcm[511 * 2 + 1];
        assert!((l / r - 4.0).abs() < 1e-4, "linked DRC must preserve 4:1 L/R ratio, got {}", l / r);
    }

    #[test]
    fn vr_effect_all_eq_types_and_nyquist_guard() {
        for eq_type in 0..=4 {
            let band = VrEqBandMetadata {
                eq_type,
                center_frequency: 1_000.0,
                q: 1.0,
                gain: 3.0,
            };
            assert!(BiquadCoeffs::from_band(&band, 48_000.0).is_some());
            assert!(BiquadCoeffs::from_band(&band, 1_500.0).is_none()); // above Nyquist
        }
    }
}
