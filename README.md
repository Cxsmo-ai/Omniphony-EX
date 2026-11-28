<div align="center">

<img src="assets/header.svg" alt="Omniphony EX — Full Spatial mpv & Immersive Audio Engine for Omniphony Studio" width="100%" />

<br />

<img src="assets/omniphony-ex-logo.png" alt="Omniphony EX Logo" width="96" />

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

## Easy Release Setup Guide (Files & URLs + Studio + SOFA + Config)

### 1. Download & Extract the Release ZIPs
Download both ZIPs from **[Releases (`v1.0.0`)](https://github.com/Cxsmo-org/Omniphony-EX/releases/tag/v1.0.0)**:
1. **`Omniphony-Studio-SOFA-Config-win64.zip`** — extract to e.g. `C:\Omniphony-EX\studio\`
2. **`Omniphony-EX-mpv-win64.zip`** — extract to e.g. `C:\Omniphony-EX\mpv\`

### 2. Start Omniphony Studio (with SOFA HRTF & `config.yaml`)
1. Open `C:\Omniphony-EX\studio\` and double-click **`Start-Omniphony-Studio.bat`**.
   - It automatically copies the included portable `config.yaml` into `C:\ProgramData\omniphony\config.yaml` (if one does not already exist) and launches `omniphony-studio-egui.exe`.
   - `config.yaml` comes preconfigured for **`binaural`** headphone mode with **SOFA HRTF** (`.\hrtf\Meta_Universal_HRTF_48k_16384pts_128tap_Omniphony.sofa`; a 192 kHz / 512-tap `.sofa` is also included in `hrtf\`).
2. In **Omniphony Studio**, verify or select your Windows **Output Device** (headphones, DAC, or Voicemeeter Input).
3. *(Optional — auto-load all bridges)* In `C:\ProgramData\omniphony\config.yaml` under `render.bridge_paths`, point to the DLLs inside `C:\Omniphony-EX\mpv\bridges\` so `orender.dll` auto-detects every format (`av3a`, `ac4`, `truehd`, `eac3`, `dts`, `auro`, `iamf`):
   ```yaml
   render:
     output_backend: wasapi
     bridge_paths:
       - C:\Omniphony-EX\mpv\bridges\av3a_bridge.dll
       - C:\Omniphony-EX\mpv\bridges\omnifusion_ac4_adapter.dll
       - C:\Omniphony-EX\mpv\bridges\harletty_dolby_bridge.dll
       - C:\Omniphony-EX\mpv\bridges\harletty_dts_bridge.dll
       - C:\Omniphony-EX\mpv\bridges\harletty_iamf_bridge.dll
   ```

### 3. Play Local Files (`.av3a`, `.mp4`, `.mkv`, `.flac`, `.m4a`, `.wav`)
* **Easiest:** Drag and drop any file onto `C:\Omniphony-EX\mpv\play-spatial.bat`.
* **Command line (Audio Vivid / AV3A):**
  ```powershell
  C:\Omniphony-EX\mpv\mpv.com --no-config --ao=wasapi `
    --ad=orender `
    --ad-orender-library=C:\Omniphony-EX\mpv\orender.dll `
    --ad-orender-bridge-path=C:\Omniphony-EX\mpv\av3a_bridge.dll `
    "C:\path\to\song.av3a"
  ```
* **Command line (Dolby AC-4 / AC-4 IMS):**
  ```powershell
  C:\Omniphony-EX\mpv\mpv.com --no-config --ao=wasapi `
    --ad=orender `
    --ad-orender-library=C:\Omniphony-EX\mpv\orender.dll `
    --ad-orender-bridge-path=C:\Omniphony-EX\mpv\bridges\omnifusion_ac4_adapter.dll `
    "C:\path\to\track.mp4"
  ```
* **Command line (Dolby TrueHD / E-AC-3 JOC, DTS:X / Auro-3D, or IAMF):** swap `--ad-orender-bridge-path` to `harletty_dolby_bridge.dll`, `harletty_dts_bridge.dll`, or `harletty_iamf_bridge.dll` (or omit `--ad-orender-bridge-path` if all 5 are listed in `config.yaml`).

### 4. Play Stream URLs (HTTP / HTTPS / HLS / DASH / Addon URLs)
Pass any direct audio/media URL to `mpv.com` (using `--demuxer-readahead-secs=2 --cache-secs=2` for instant startup on large 24-bit/192 kHz FLAC or spatial streams):
```powershell
C:\Omniphony-EX\mpv\mpv.com --no-config --ao=wasapi `
  --demuxer-readahead-secs=2 --cache-secs=2 `
  --ad=orender `
  --ad-orender-library=C:\Omniphony-EX\mpv\orender.dll `
  --ad-orender-bridge-path=C:\Omniphony-EX\mpv\av3a_bridge.dll `
  "https://example.com/your-spatial-stream.mp4"
```

---

## Quick Start (From Repo Checkout)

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
