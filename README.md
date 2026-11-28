<div align="center">

<img src="assets/header.svg" alt="Omniphony EX — Full Spatial mpv & Immersive Audio Engine for Omniphony Studio" width="100%" />

<br />

<img src="assets/omniphony-ex-logo.svg" alt="Omniphony EX Logo" width="84" />

<br />

[![Audio Vivid](https://img.shields.io/badge/Audio_Vivid-AV3A_%7C_HOA1--3_%7C_Objects-00d2c4?style=for-the-badge)](https://github.com/Cxsmo-ai/Omniphony-EX)
[![Dolby Atmos](https://img.shields.io/badge/Dolby_Atmos-TrueHD_%7C_EAC3--JOC_%7C_AC--4-31d8ff?style=for-the-badge)](https://github.com/Cxsmo-ai/Omniphony-EX)
[![Auro-3D & DTS:X](https://img.shields.io/badge/Auro--3D_%26_DTS:X-Spatial_Beds_%26_Objects-00ff88?style=for-the-badge)](https://github.com/Cxsmo-ai/Omniphony-EX)
[![bridge_api](https://img.shields.io/badge/bridge__api-v0.7.0_%7C_ABI_0.15-f5c400?style=for-the-badge)](https://github.com/Cxsmo-ai/Omniphony-EX)

</div>

---

## Overview

**Omniphony EX** combines the patched `mpv` spatial audio player (`--ad=orender`), the native Rust **AVS3-P3 / Audio Vivid (`av3a_bridge` + `avs3a-rust`)** decoder, the **OxideAV Dolby AC-4** adapter (`omnifusion_ac4_adapter.dll`), and the ready-to-run **Windows x64 `mpv` + `orender.dll`** spatial runtime for **Omniphony Studio** (with SOFA HRTF binaural headphones, custom speaker layouts, and head tracking).

![Omniphony Studio streaming Audio Vivid via Omniphony EX](assets/omniphony_studio_av3a.png)

![Omniphony Studio 3D Spatial Renderer](assets/omniphony-studio-3d-spatial.png)

---

## Supported Spatial & Immersive Audio Formats

All bridges implement **`bridge_api 0.7.0`**, co-load cleanly in `orender.dll`, and render directly to WASAPI or **Omniphony Studio** without intermediate WAV conversion.

| Format Family | Codecs & Layouts Supported | Bridge / Decoder |
| --- | --- | --- |
| **Audio Vivid (`AV3A` / `AVS3-P3`)** | Neural full-rate (`1.0`, `2.0`, `4.0`, `5.1`, `7.1`, `5.1.2`, `5.1.4`, `7.1.2`, `7.1.4`), `10.2`/`22.2` channel labels, Dynamic Objects & Hybrid Beds (`ChannelBed + Objects`), `HOA1`/`HOA2`/`HOA3` (projected to 7.1.4 bed), GY/T 363 dialogue `channel_tags` + BCP-47 (`zh`, `en`, `fr`, `es`, `pt`, `de`), presentation/complementary-group selection, and T/AI 109.3-2023 §9.22 VR `AudioEffect()` (Gain, 11-band EQ, DRC) | `av3a_bridge.dll` (`avs3a-rust`, included) |
| **Dolby AC-4** | `AC-4` 5.1 / 5.1.4 / 7.1.4, `AC-4 IMS` (Immersive Stereo), `AC-4 A-JOC`, `AC-4 Objects`, direct in-process WASAPI output (no WAV conversion) | `omnifusion_ac4_adapter.dll` (`v0.1.71`, included) |
| **Dolby TrueHD / E-AC-3 / AC-3** | `Dolby TrueHD + Dolby Atmos` (up to 7.1.4 + dynamic objects), `Dolby Digital Plus (E-AC-3 JOC)`, `Dolby Digital (AC-3)` | `harletty_dolby_bridge.dll` (`bridge_api 0.7.0`) + `orender.dll` |
| **Auro-3D** | `Auro-3D` (`9.1`, `10.1`, `11.1`, `13.1` height layers over `DTS-HD MA` or unfolded PCM carrier with `auro` sphere placement poses) | `harletty_dts_bridge.dll` / `orender.dll` (`bridge_api 0.7.0`) |
| **DTS / DTS-HD / DTS:X** | `DTS`, `DTS-HD High Resolution`, `DTS-HD Master Audio`, `DTS:X` spatial objects & beds | `harletty_dts_bridge.dll` (`bridge_api 0.7.0`) + `orender.dll` |
| **IAMF** | Immersive Audio Model and Formats (`Opus`, `AAC`, `FLAC`, `LPCM` audio elements + scene/HOA/mix presentations) | `harletty_iamf_bridge.dll` (`bridge_api 0.7.0`) + `orender.dll` |
| **Standard Lossless & PCM** | `FLAC` (up to 24-bit/192 kHz), `LPCM`, `WAV`, `ALAC`, `Opus`, `AAC`, `Vorbis` | Built-in `mpv` / `FFmpeg` + `orender.dll` |

---

## Repository Layout

| Path | Contents |
| --- | --- |
| `mpv-source/` | Full patched `mpv` source tree (`ad_orender` + `av3a`/`avs3a`/`ac4`/`truehd`/`eac3`/`ac3`/`dts`/`iamf` codec registration) |
| `av3a_bridge/` | Native Rust `bridge_api 0.7.0` plugin for Audio Vivid (`AV3A` / `AVS3-P3`) |
| `avs3a-rust/` | Native Rust `AVS3-P3` bitstream parser & neural/HOA decoder |
| `bridge_api/` | Vendored `bridge_api 0.7.0` crate so the repo builds self-contained |
| `runtime/mpv/` | Prebuilt Windows x64 `mpv.exe`, `mpv.com`, `orender.dll`, `av3a_bridge.dll`, and FFmpeg dependencies |
| `runtime/oxideav-ac4/` | Prebuilt `omnifusion_ac4_adapter.dll` (`v0.1.71`) for direct AC-4 / AC-4 IMS playback |

---

## Quick Start (Windows x64)

Play an Audio Vivid (`.av3a` / `.mp4`), Dolby Atmos (`TrueHD` / `E-AC-3 JOC` / `AC-4`), `DTS:X`, `Auro-3D`, or `IAMF` stream directly through `orender.dll` into WASAPI / **Omniphony Studio**:

```powershell
.\runtime\mpv\mpv.com --no-config --ao=wasapi `
  --ad=orender `
  --ad-orender-library=.\runtime\mpv\orender.dll `
  --ad-orender-bridge-path=.\runtime\mpv\av3a_bridge.dll `
  .\avs3a-rust\tests\fixtures\test.av3a
```

## Building `av3a_bridge` from Source

```powershell
cargo +1.98.1 test --manifest-path .\av3a_bridge\Cargo.toml --lib
cargo +1.98.1 build --release --manifest-path .\av3a_bridge\Cargo.toml
```
