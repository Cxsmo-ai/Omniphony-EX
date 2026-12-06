<div align="center">

<img src="assets/header.svg" alt="Omniphony EX — Full Spatial mpv & Immersive Audio Engine for Omniphony Studio" width="100%" />

<br />

<img src="assets/omniphony-ex-logo.svg" alt="Omniphony EX Logo" width="96" />

<br />

<img src="assets/formats/audio/audio-vivid.svg" alt="Audio Vivid (AV3A · HOA7)" height="30" />
<img src="assets/formats/audio/mpeg-h.svg" alt="MPEG-H Audio (360RA)" height="30" />
<img src="assets/formats/audio/dolby-atmos.svg" alt="Dolby Atmos (TrueHD · JOC)" height="30" />
<img src="assets/formats/audio/ac4.svg" alt="Dolby AC-4 (IMS · A-JOC)" height="30" />
<img src="assets/formats/audio/auro-3d.svg" alt="Auro-3D (9.1 · 10.1 · 13.1)" height="30" />
<img src="assets/formats/audio/dts-x.svg" alt="DTS:X (Objects)" height="30" />
<img src="assets/formats/audio/iamf.svg" alt="IAMF (Scene · HOA)" height="30" />

</div>

---

## Overview

**Omniphony EX** (`v1.4.0`) combines the patched `mpv` spatial audio player (`--ad=orender`, D3D11VA zero-copy GPU hardware decoding, Yaozhi English `uosc` UI, native Blu-ray BD-J & DVD ISO menus over local/HTTPS, remote ZIP64 `slice://` streaming with 1-hop Blu-ray `.clpi` `EP_map` keyframe seeking, and zero-stutter 4K DoVi/HDR10 playback), the substantially extended **AVS3-P3 / Audio Vivid (`av3a_bridge` + `avs3a-rust`)** decoder, the **Sony 360 Reality Audio / MPEG-H 3D Audio (`mpegh_bridge`)** external-rendering decoder (`ittiam-systems/libmpegh` `-DLC_LEVEL_4=ON`), the **OxideAV Dolby AC-4 / AC-4 IMS** adapter (`omnifusion_ac4_adapter.dll`), the **Harletty `0.9.0`** bridges (`dolby`, `dts`, `iamf`), and the **`bridge_api 0.8.0` `orender.dll`** spatial runtime with **Native Meta XR Audio SDK v209.0 (`1.117.0`)**, **`15.1.12` (28-speaker)** virtual cinema layout, and per-DLL multi-bridge `input_codecs()` routing for **Omniphony Studio**.

### What's New in `v1.4.0`

- **Native Meta XR Audio SDK v209.0 (`1.117.0`) & 256-Sample Real-Time FIFO:** Integrates `MetaXRAudioUnity.dll` directly into `BinauralRenderer` with a lock-free `256`-sample FIFO for `40`-sample (`0.833 ms`) TrueHD frames, per-channel source-parameter caching, `4`-block silent-channel tail gating (`124.7 µs`/frame vs `833.3 µs` real-time budget), `orender_output_latency_samples` FFI export, and zero-reverb accurate headphone rendering.
- **`15.1.12` Virtual Cinema Layout (`layouts/15.1.12.yaml`):** Full 28-speaker spatial bed (`15` ear-level + `LFE` + `12` overhead/height channels) rendered cleanly over headphones.
- **`bridge_api 0.8.0` Per-DLL Multi-Bridge Routing:** Uses per-DLL `lib_header_from_path` + `input_codecs()` matching in `orender_engine` so all 6 spatial bridges (`harletty_dolby_bridge`, `harletty_dts_bridge`, `harletty_iamf_bridge`, `omnifusion_ac4_adapter`, `av3a_bridge`, `mpegh_bridge`) co-exist and route automatically without `abi_stable` singleton collisions.
- **Zero-Stutter 4K DoVi / HDR10 Playback:** Updated `mpv.conf` (`framedrop=no`, `hr-seek-framedrop=no`, `scale/cscale/dscale=bilinear`, `hwdec-extra-frames=8`, `audio-buffer=0.5`), verified at `23.976024 fps` with `frame-drop-count: 0` and `avsync: 0.000010 s`.

![Raw DSP Verification — Meta XR Audio v1.117.0 · 256-Sample FIFO · 15.1.12 Layout](assets/sharur_verified_dsp_evidence.png)

![Omniphony Studio streaming Audio Vivid via Omniphony EX](assets/omniphony_studio_av3a.png)

![Omniphony Studio 3D Spatial Renderer](assets/omniphony-studio-3d-spatial.png)

### Live Demos (Recorded via AgenticOBS)

| Demo | Preview (Auto-Plays · Click for 1080p MP4 with Audio) | Highlights |
| --- | --- | --- |
| **Interactive Blu-ray Menu over HTTPS** | [![Interactive Blu-ray Menu Demo](assets/videos/bluray-menu-preview.gif)](assets/videos/bluray-menu-demo.mp4) | Native `libbluray` + BD-J/HDMV interactive Blu-ray menu over HTTPS (`bd://menu`, `osd_set_external2`, `libbluray-j2se-1.4.1.jar`), arrow/`Enter` navigation, `End` trailer-skip, `Home` top-menu ([MP4 with Audio, 5.5 MB](assets/videos/bluray-menu-demo.mp4) · [Poster PNG](assets/videos/bluray-menu-poster.png)) |
| **Audio Vivid (`AV3A`) + `orender.dll`** | [![Audio Vivid Spatial Demo](assets/videos/spatial-audio-preview.gif)](assets/videos/spatial-audio-demo.mp4) | Native `av3a_bridge.dll` + `orender.dll` spatial playback with `stats.lua` & `uosc` controls ([MP4, 0.4 MB](assets/videos/spatial-audio-demo.mp4) · [Poster PNG](assets/videos/spatial-audio-poster.png)) |

---

## Supported Spatial & Immersive Audio Formats

All bridges implement **`bridge_api 0.8.0`**, co-load cleanly in `orender.dll` (`av3a, mpegh, ac4, ac4_ims, ac4_stereo, ac4_ajoc, ac4_objects, dolby, dts, auro, iamf`), and render directly to WASAPI or **Omniphony Studio** without intermediate WAV conversion.

### Format Tags (Matched to `mpv` Startup & Timeline Badges)

**Spatial & Immersive Audio**

<p>
  <img src="assets/formats/audio/audio-vivid.svg" alt="Audio Vivid" height="40" />
  <img src="assets/formats/audio/mpeg-h.svg" alt="MPEG-H Audio" height="40" />
  <img src="assets/formats/audio/ac4.svg" alt="Dolby AC-4" height="40" />
  <img src="assets/formats/audio/dolby-atmos.svg" alt="Dolby Atmos" height="40" />
  <img src="assets/formats/audio/dolby-truehd.svg" alt="Dolby TrueHD" height="40" />
  <img src="assets/formats/audio/dolby-digital-plus.svg" alt="Dolby Digital Plus" height="40" />
  <img src="assets/formats/audio/dolby-digital.svg" alt="Dolby Digital" height="40" />
  <img src="assets/formats/audio/auro-3d.svg" alt="Auro-3D" height="40" />
  <img src="assets/formats/audio/dts-x.svg" alt="DTS:X" height="40" />
  <img src="assets/formats/audio/dts-hd-ma.svg" alt="DTS-HD MA" height="40" />
  <img src="assets/formats/audio/dts-hd-hra.svg" alt="DTS-HD HRA" height="40" />
  <img src="assets/formats/audio/dts.svg" alt="DTS" height="40" />
  <img src="assets/formats/audio/iamf.svg" alt="Eclipsa Audio (IAMF)" height="40" />
  <img src="assets/formats/audio/meta-xr-audio.svg" alt="Meta XR Audio SDK (SOFA HRTF)" height="40" />
</p>

**Lossless & Standard Audio**

<p>
  <img src="assets/formats/audio/flac.svg" alt="FLAC" height="36" />
  <img src="assets/formats/audio/alac.svg" alt="ALAC" height="36" />
  <img src="assets/formats/audio/pcm.svg" alt="LPCM" height="36" />
  <img src="assets/formats/audio/mlp.svg" alt="MLP" height="36" />
  <img src="assets/formats/audio/ape.svg" alt="APE" height="36" />
  <img src="assets/formats/audio/wavpack.svg" alt="WavPack" height="36" />
  <img src="assets/formats/audio/opus.svg" alt="Opus" height="36" />
  <img src="assets/formats/audio/aac.svg" alt="AAC" height="36" />
  <img src="assets/formats/audio/vorbis.svg" alt="Vorbis" height="36" />
  <img src="assets/formats/audio/mp3.svg" alt="MP3" height="36" />
  <img src="assets/formats/audio/wma.svg" alt="WMA" height="36" />
  <img src="assets/formats/audio/dra.svg" alt="DRA" height="36" />
</p>

**Video & Dynamic Range**

<p>
  <img src="assets/formats/dynamic-range/dolby-vision.svg" alt="Dolby Vision" height="40" />
  <img src="assets/formats/dynamic-range/hdr-vivid.svg" alt="HDR Vivid" height="40" />
  <img src="assets/formats/dynamic-range/hdr10-plus.svg" alt="HDR10+" height="40" />
  <img src="assets/formats/dynamic-range/hdr10.svg" alt="HDR10" height="40" />
  <img src="assets/formats/dynamic-range/hlg.svg" alt="HLG" height="40" />
  <img src="assets/formats/dynamic-range/sdr.svg" alt="SDR" height="40" />
</p>

| Format Family | Codecs & Layouts Supported | Bridge / Decoder |
| --- | --- | --- |
| **Audio Vivid (`AV3A` / `AVS3-P3`)** | Neural full-rate (`codec_id == 2`: `1.0`, `2.0`, `4.0`, `5.1`, `7.1`, `5.1.2`, `5.1.4`, `7.1.2`, `7.1.4`), `10.2`/`22.2` channel layout labels, Dynamic Objects & Hybrid Mixed Beds (`5.1.4 + Objects`, per-frame `REvent` poses/size/gain/ramp), Native `HOA1`–`HOA7` (up to 64ch ACN/SN3D + diffuse + L2 negotiation, plus 7.1.4 bed projection fallback), GY/T 363 dialogue `channel_tags` + BCP-47 (`zh`, `en`, `fr`, `es`, `pt`, `de`), presentation/complementary-group selection, T/AI 109.3-2023 §9.22 VR `AudioEffect()` (Gain, 11-band EQ, DRC), and T/UWA 009.2-2-2025 `dca3` (`Avs3AudioLLSpecificConfig`) container probe groundwork | `av3a_bridge.dll` (`avs3a-rust`, included) |
| **Sony 360 Reality Audio / MPEG-H 3D Audio** | `mhm1`/`mhm2` (MHAS), `mha1`/`mha2` (`mhaC` raw access units), and `.mhas` bitstreams via `ittiam-systems/libmpegh` (`-DLC_LEVEL_4=ON`, `extrn_rend_flag = 1`); emits unrendered channel beds, OAM dynamic objects (`REvent` Cartesian poses), and HOA metadata | `mpegh_bridge.dll` (`libmpegh`, included) |
| **Dolby AC-4** | `AC-4` 5.1 / 5.1.4 / 7.1.4, `AC-4 IMS` (Immersive Stereo), `AC-4 A-JOC`, `AC-4 Objects`, direct in-process WASAPI output | `omnifusion_ac4_adapter.dll` (`bridge_api 0.8.0`, included) |
| **Dolby TrueHD / E-AC-3 / AC-3** | `Dolby TrueHD + Dolby Atmos` (up to 7.1.4 + dynamic objects), `Dolby Digital Plus (E-AC-3 JOC)`, `Dolby Digital (AC-3)` | `harletty_dolby_bridge.dll` (`harletty 0.9.0`, `bridge_api 0.8.0`) |
| **Auro-3D** | `Auro-3D` (`9.1`, `10.1`, `11.1`, `13.1` height layers over `DTS-HD MA` or unfolded PCM carrier with `auro` sphere placement poses) | `harletty_dts_bridge.dll` (`harletty 0.9.0`, `bridge_api 0.8.0`) |
| **DTS / DTS-HD / DTS:X** | `DTS`, `DTS-HD High Resolution`, `DTS-HD Master Audio`, `DTS:X` spatial objects & beds | `harletty_dts_bridge.dll` (`harletty 0.9.0`, `bridge_api 0.8.0`) |
| **IAMF** | Immersive Audio Model and Formats (`Opus` statically linked via `libopus 1.5.2`, `AAC`, `FLAC`, `LPCM` audio elements + scene/HOA/mix presentations) | `harletty_iamf_bridge.dll` (`harletty 0.9.0`, `bridge_api 0.8.0`) |
| **Standard Lossless & PCM** | `FLAC` (up to 24-bit/192 kHz), `LPCM`, `WAV`, `ALAC`, `Opus`, `AAC`, `Vorbis` | Built-in `mpv` / `FFmpeg` + `orender.dll` |

### Explicitly Gated / Pending Normative Specs
The following remain intentionally gated until full normative specifications and conformance vectors are available:
- **Lossless & Legacy High-Rate AVS (`codec_id == 1` / `codec_id == 0`):** Container `dca3` (`Avs3AudioLLSpecificConfig`) probing is implemented; compressed payload decoding (`ll_raw_data_block()` / `ga_raw_data_block()`) remains gated pending `GB/T 33475.3-2018` Chapters 7–8 and `AVS2-P3` reference vectors. (Inspected `MOLAN-AV3A` and `Dreamello/av3a` also only implement the `audioCodecId == 2` branch.)
- **`10.2` / `22.2` Compressed Neural Profiles:** Renderer channel-layout mappings are preserved; compressed decoding remains gated pending `GB/T 46271-2025` Annex A/B verification.
- **AV3A HDMI / S/PDIF Passthrough (`IEC 61937-17:2025`):** 12-byte extended header groundwork (`0x1F` / `Pe`) is implemented in `spdif`; full passthrough remains gated pending `IEC 61937-17:2025` Tables 1–4.

### Verified Test Coverage & Container Notes
- **Sony 360RA / MPEG-H 3D Audio (`mpegh_bridge.dll` + `mpv`):** Verified `mpv.exe` WASAPI playback (`Selected decoder: orender`, `48000Hz 7.1 8ch float`, exit `0`) on Fraunhofer `mpegh-test-content` `CICP_06` (5.1) baseline & fragmented MP4, `CICP_16` (7.1.4) MP4 (including `--start=0.5` seek), `CICP_19` (7.1.4+4H) `lc_baseline_compatible` MP4, gapless `CICP_16` -> `CICP_19` transition, `TRI_Fileset_17_514H_D1_D2_D3_O1_24bit2160p50.audio.mp4` (`mhm1` 5.1.4 + objects), `sine_1khz_cicp16.mp4` / `sine_1khz_cicp19.mp4` (`mha1`), and MPEG-TS `0x2D` streams (`mpegh_cicp_16_baseline_32kbps_single.ts`, `mpegh_cicp_06_baseline_32kbps_cont_2000.ts`, `mpegh_cicp_06_baseline_32kbps_multi_5.ts`).
- **Audio Vivid (`av3a_bridge.dll` + `mpv`):** Verified compressed AV3A MPEG-TS playback & seeking (`--start=2`, exit `0`) on `playlist_761477780_1710946736.ts` alongside `.av3a` unit & HOA1–HOA7 fixtures.
- **IAMF (`harletty_iamf_bridge.dll` + `mpv`):** `mpv` routes `A_IAMF` Matroska tracks with `IAConfigurationBox` v1 `CodecPrivate` extradata to `orender`. Verified `iamf2mka.py` -> `mpv.exe` -> `harletty_iamf_bridge.dll` (`exit=0`) on `iamf-tools` `noise_1024samp_5p1_opus.iamf`, `noise_1024samp_stereo_flac.iamf`, `noise_3s_stereo_opus.iamf`, and `tones_100ms_1OA_stereo_opus.iamf` (`tones_256samp_5p1_pcm.iamf` `ipcm` currently fails bridge descriptor validation). Raw `.iamf` files are split by FFmpeg's `iamf` demuxer into elementary `opus`/`flac` streams, so mux `.iamf` to `.mka` via `iamf2mka.py` for spatial playback.
- **Native Blu-ray BD-J / HDMV & DVD Interactive Menus (`bd://menu` / `dvd://menu` over Local & HTTPS ISO):** `stream_bluray.c` and `demux_disc.c` stream UDF 2.50 Blu-ray and DVD `.iso` images over HTTP(S) (with `Content-Disposition` ISO detection and an 8 MB LRU block cache), initialize BD-J (`libbluray-j2se-1.5.1.jar` / `1.4.1` + JDK 21), reopen `demux_disc` slaves on `BD_EVENT_PLAYLIST` for 1:1 menu background + audio, reset linear stream positions for 1-frame still menus, and composite 1920×1080 BGRA overlays via `osd_set_external2`. Use `Arrow` keys + `Enter` (`discnav select`) to navigate, `Home` (`discnav menu`) to return to the Top Menu, and **`End`** (`discnav skip`) to jump past First Play promo/trailer reels straight to the interactive disc menu.
- **UHD Blu-ray 4K HEVC (`d3d11va`) + TrueHD Atmos 7.1 (`orender`):** Verified live playback of *The Warning Live From Auditorio Nacional CDMX 2025* (`00001.m2ts`, 71.1 GB) with AMD Radeon RX 5700 XT hardware decoding (`Using hardware decoding (d3d11va)`, `VO: [gpu-next] 3840x2160 d3d11[p010]`) and `harletty-dolby-bridge` TrueHD Atmos 7.1 VBAP rendering via `orender.dll`, including the `loadfile.c` `playback_initialized` guard fixing MPEG-TS `--aid=auto` startup stalls.
- **Remote ZIP64 `slice://` + 1-Hop Blu-ray `.clpi` `EP_map` Seeking (`demux_lavf.c` + `auto_iso_loader.lua`):** Automatically detects remote uncompressed (`method=0`) ZIP64 archives via HTTP Range EOCD/Central Directory scanning, streams the largest `.m2ts`/`.iso`/`.mkv`/`.mp4`/`.ts` via `slice://`, downloads the matching `BDMV/CLIPINF/<id>.clpi`, and passes `--demuxer-lavf-clpi` (`load_clpi_ep_map` + `AVSEEK_FLAG_BYTE`) for instant 1-hop IDR keyframe seeking and exact duration reporting. Verified on *Titanic (1997) 2160p UHD Blu-ray DoVi HDR10 HEVC TrueHD 7.1 Atmos* (`123.6 GB` TorBox ZIP64, `00294.m2ts` + `00294.clpi` with 6,190 keyframes / `11685.80s` duration): `2.39s` startup, `0.10s–3.36s` large back-and-forth cold seeks (`5` stream seeks total vs `538` baseline), `0` decoder frame drops, and `0` WASAPI underruns in standalone playback (plus OBS HDR10 capture verification).

---

## Repository Layout

| Path | Contents |
| --- | --- |
| `mpv-source/` | Full patched `mpv` source tree (`ad_orender` + `av3a`/`avs3a`/`mpegh_3d_audio`/`mha1`/`mha2`/`mhm1`/`mhm2`/`ac4`/`truehd`/`eac3`/`ac3`/`dts`/`iamf`/Auro-3D PCM registration) |
| `av3a_bridge/` | Native Rust `bridge_api 0.8.0` plugin for Audio Vivid (`AV3A` / `AVS3-P3`) |
| `mpegh_bridge/` | Rust + C (`libmpegh` external-rendering) `bridge_api 0.8.0` plugin for Sony 360RA / MPEG-H 3D Audio |
| `avs3a-rust/` | Native Rust `AVS3-P3` bitstream parser & neural/HOA decoder |
| `bridge_api/` | Vendored `bridge_api 0.8.0` crate so the repo builds self-contained |
| `runtime/mpv/` | Prebuilt Windows x64 `mpv.exe`, `mpv.com`, `orender.dll` (`0.8.0`), `av3a_bridge.dll`, `mpegh_bridge.dll`, `libbluray-j2se-1.5.1.jar` / `1.4.1`, FFmpeg dependencies, Yaozhi English `uosc` UI, `disc-menu.lua`, `auto_iso_loader.lua`, and `radiant_lyrics.lua` |
| `runtime/harletty/` | Prebuilt `harletty 0.9.0` bridges (`harletty_dolby_bridge.dll`, `harletty_dts_bridge.dll`, `harletty_iamf_bridge.dll`) |
| `runtime/oxideav-ac4/` | Prebuilt `omnifusion_ac4_adapter.dll` (`bridge_api 0.8.0`) for direct AC-4 / AC-4 IMS playback |
| `runtime/hrtf/` | Universal HRTF SOFA files (`48 kHz / 128-tap` and `192 kHz / 512-tap 32-bit`, derived from Meta XR Audio SDK — see `THIRD-PARTY-NOTICES.md`) |

---

## Easy Release Setup Guide (Files & URLs + Studio + SOFA + Config)

### 1. Download & Extract the Release ZIPs
Download both ZIPs from **[Releases (`v1.3.1`)](https://github.com/Cxsmo-ai/Omniphony-EX/releases/tag/v1.3.1)**:
1. **`Omniphony-EX-mpv-win64.zip`** — extract to e.g. `C:\Omniphony-EX\mpv\` (contains `runtime/mpv/`, `LICENSE`, `NOTICE`, `THIRD-PARTY-NOTICES.md`, `CITATION.cff`)
2. **`Omniphony-EX-HRTF-Bridges-win64.zip`** — extract to e.g. `C:\Omniphony-EX\` (contains `runtime/hrtf/`, `runtime/harletty/`, `runtime/oxideav-ac4/`)
3. *(Optional Studio GUI)* Install **[`mgth/Omniphony` Studio](https://github.com/mgth/Omniphony/releases)** (or grab the Studio bundle from `v1.2.0`), keeping `mpv`'s `bridge_api 0.8.0` `orender.dll` pinned with `--ad-orender-library` so Studio's `engine\orender.dll` does not downgrade your bridges.

### 2. Start Omniphony Studio (with SOFA HRTF & `config.yaml`)
1. Open `C:\Omniphony-EX\studio\` and double-click **`Start-Omniphony-Studio.bat`** (or use the latest [`mgth/Omniphony` Studio](https://github.com/mgth/Omniphony/releases) — keep `mpv`'s `bridge_api 0.8.0` `orender.dll` pinned with `--ad-orender-library` so Studio's `engine\orender.dll` does not downgrade your bridges).
   - It automatically copies the included portable `config.yaml` into `C:\ProgramData\omniphony\config.yaml` (if one does not already exist) and launches `omniphony-studio-egui.exe`.
   - `config.yaml` comes preconfigured for **`binaural`** headphone mode with **SOFA HRTF** (`.\hrtf\Meta_Universal_HRTF_48k_16384pts_128tap_Omniphony.sofa`; a 192 kHz / 512-tap 32-bit `.sofa` is also included in `hrtf\` and in `runtime/hrtf/` in this repo).
2. In **Omniphony Studio**, verify or select your Windows **Output Device** (headphones, DAC, or Voicemeeter Input).
3. *(Optional — auto-load all bridges)* In `C:\ProgramData\omniphony\config.yaml` under `render.bridge_paths`, point to the DLLs inside `C:\Omniphony-EX\mpv\bridges\` so `orender.dll` auto-detects every format (`av3a`, `mpegh`, `ac4`, `truehd`, `eac3`, `dts`, `auro`, `iamf`):
   ```yaml
   render:
     output_backend: wasapi
     bridge_paths:
       - C:\Omniphony-EX\mpv\bridges\av3a_bridge.dll
       - C:\Omniphony-EX\mpv\bridges\mpegh_bridge.dll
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

## Building `av3a_bridge` & `mpegh_bridge` from Source

```powershell
cargo +1.98.1 test --manifest-path .\av3a_bridge\Cargo.toml --lib
cargo +1.98.1 build --release --manifest-path .\av3a_bridge\Cargo.toml

# mpegh_bridge requires ittiam-systems/libmpegh built with -DLC_LEVEL_4=ON (LIBMPEGH_ROOT)
cargo test --release --manifest-path .\mpegh_bridge\Cargo.toml --lib
cargo build --release --manifest-path .\mpegh_bridge\Cargo.toml
```

## License, Attribution & Citation

`Omniphony-EX` is licensed under **GNU GPLv3 (`GPL-3.0-only`)** (see [`LICENSE`](LICENSE)) with **GPLv3 Section 7(b)–(e) Additional Terms** in [`NOTICE`](NOTICE) and third-party attributions in [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md).

### Extra Decoders & Extensions by Cxsmo-ai

Upstream [Omniphony](https://github.com/mgth/Omniphony) does **not** include the extra decoder bridges and `mpv` extensions authored for `Omniphony-EX`:

- **`av3a_bridge` & modified `avs3a-rust` (`av3a_bridge.dll`)** — Substantially modified `avs3a-rust` decoder core (on MIT-licensed `1254qwer` base) + AVS3-P3 / Audio Vivid + T/UWA 009.2-2-2025 `0xD5`/AVSA TS & DASH LL bridge.
- **`mpegh_bridge` (`mpegh_bridge.dll`)** — Sony 360 Reality Audio / MPEG-H 3D Audio (`mhm1`/`mhm2`/`mha1`/`mha2`, MPEG-TS `0x2D`/`0x2E`) external-rendering bridge on `ittiam-systems/libmpegh`.
- **`oxideav-ac4` (`omnifusion_ac4_adapter.dll`)** — In-process Dolby `AC-4` / `AC-4 IMS` decoder adapter, `ad_orender.c` routing, and format badge integration.
- **`mpv-source` Spatial & Disc Extensions** — `ad_orender.c`, MPEG-H/AV3A/AC-4/Auro-3D container routing (`demux_lavf.c`, `f_decoder_wrapper.c`), 1-hop Blu-ray `.clpi` `EP_map` keyframe seeking (`--demuxer-lavf-clpi`), HTTPS/local DVD & UDF 2.50 Blu-ray BD-J ISO menu bridge (`demux_disc.c`), and `portable_config/` UI/HDR/disc/ZIP64-`slice://` scripts.

Per **GPLv3 Section 7(b) and 7(c)** (detailed in [`NOTICE`](NOTICE)), any fork, redistribution, or binary bundle **must preserve** `NOTICE`, `THIRD-PARTY-NOTICES.md`, `CITATION.cff`, and attribution crediting **Cxsmo-ai** (`https://github.com/Cxsmo-ai/Omniphony-EX`), and **must not** misrepresent the origin of these extra decoders/extensions or strip `Cxsmo-ai` authorship.

### How to Cite

Use GitHub's **"Cite this repository"** button (backed by [`CITATION.cff`](CITATION.cff)) or:

```bibtex
@software{cxsmo_ai_omniphony_ex,
  author  = {Cxsmo-ai},
  title   = {Omniphony-EX: Extra Spatial Audio Decoders and mpv Spatial/Disc Extensions},
  url     = {https://github.com/Cxsmo-ai/Omniphony-EX},
  version = {1.3.1},
  year    = {2026},
  license = {GPL-3.0-only}
}
```
