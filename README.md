<div align="center">

# Omniphony EX

**Full Spatial `mpv` Source, `AVS3-P3 / Audio Vivid (AV3A)` Native Bridge, `Dolby AC-4` Adapter & Windows Runtime for Omniphony Studio**

</div>

---

## Overview

**Omniphony EX** combines the patched `mpv` spatial audio player (`--ad=orender`), the native Rust **AVS3-P3 / Audio Vivid (`av3a_bridge` + `avs3a-rust`)** decoder, the **OxideAV Dolby AC-4** adapter (`omnifusion_ac4_adapter.dll`), and the ready-to-run **Windows x64 `mpv` + `orender.dll`** spatial runtime for **Omniphony Studio**.

![Omniphony Studio streaming Audio Vivid via Omniphony EX](assets/omniphony_studio_av3a.png)

### Key Capabilities

- **Audio Vivid (`AV3A` / `AVS3-P3`) Native Decoding (`av3a_bridge` + `avs3a-rust`)**
  - Channel-based layouts: `1.0`, `2.0`, `4.0`, `5.1`, `7.1`, `5.1.2`, `5.1.4`, `7.1.2`, `7.1.4` (plus `10.2` / `22.2` channel-label mapping).
  - Dynamic objects & hybrid beds (`ChannelBed + Objects`): Cartesian VBAP coordinates, object extent/size, gain automation, mute, jump/ramp, object names, and static bed speaker poses/gains.
  - Ambisonics (`HOA1`, `HOA2`, `HOA3`): ACN/SN3D decoding projected onto the 11-speaker `7.1.4` bed for seamless **Omniphony Studio** SOFA HRTF binaural & speaker rendering.
  - **GY/T 363—2023** dialogue `channel_tags` with BCP-47 language codes (`zh`, `en`, `fr`, `es`, `pt`, `de`), dialogue loudness (`dialogue_level`), and presentation/complementary-object-group selection (`--ad-orender` `presentation`).
- **Dolby AC-4 & AC-4 IMS Direct Playback (`omnifusion_ac4_adapter.dll` v0.1.71)**
  - Direct in-process decoding to `orender.dll` and WASAPI without intermediate WAV conversion.
  - Co-loads cleanly alongside `av3a_bridge.dll` and Harletty bridges (`dolby`, `dts`, `auro`, `iamf`, `ac4`, `av3a`).
- **Full Patched `mpv` Source (`mpv-source/`) & Ready Windows Runtime (`runtime/mpv/`)**
  - Includes `mpv.exe`, `mpv.com`, `orender.dll` (`ABI 0.15 / 0.7.0`), `av3a_bridge.dll`, FFmpeg DLLs, and `service/omnifusion_service.py`.

---

## Repository Layout

| Path | Contents |
| --- | --- |
| `mpv-source/` | Full patched `mpv` source tree (`ad_orender` + `av3a`/`avs3a` codec registration) |
| `av3a_bridge/` | Native Rust `bridge_api 0.7.0` plugin for Audio Vivid (`AV3A` / `AVS3-P3`) |
| `avs3a-rust/` | Native Rust `AVS3-P3` bitstream parser & neural/HOA decoder |
| `runtime/mpv/` | Prebuilt Windows x64 `mpv.exe`, `mpv.com`, `orender.dll`, `av3a_bridge.dll`, and FFmpeg dependencies |
| `runtime/oxideav-ac4/` | Prebuilt `omnifusion_ac4_adapter.dll` (`v0.1.71`) for direct AC-4 / AC-4 IMS playback |
| `service/` | `omnifusion_service.py` runtime launcher & bridge path configuration |

---

## Quick Start (Windows x64)

Play an Audio Vivid (`.av3a` / `.mp4`) or Dolby AC-4 stream directly through `orender.dll` into WASAPI / Omniphony Studio:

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
