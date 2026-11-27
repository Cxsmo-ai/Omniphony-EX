# omniphony-av3a-bridge

AVS3-P3 / Audio Vivid (`AV3A`) decoder bridge plugin (`av3a_bridge.dll`) for **Omniphony Studio** (`orender`, `bridge_api` 0.7.0) and **mpv** (`ad_orender`).

## Features
- **Channel-based beds**: Mono, Stereo, 4.0, 5.1, 5.1.2, 5.1.4, 7.1, 7.1.2, 7.1.4, 10.2, 22.2
- **Mixed (SoundBed + Dynamic Objects)**: Decodes bed channels + dynamic objects and maps AVS3-P3 ADM-compatible static & dynamic metadata (`polar`/`cartesian` coordinates, gain, spatial extent, object names, dialogue/channel tags) into Omniphony `RMetadataFrame` / `REvent` / `RObjectChannel`
- **HOA (1st, 2nd, 3rd order Ambisonics)**: Projects ACN/SN3D HOA output onto a BS.2051 System J (7.1.4) virtual speaker bed with explicit `RChannelPose` angles for Omniphony speaker & binaural rendering
- **Framing & Probing**: Supports raw AV3A elementary streams (`0x0FFF` sync + header validation) as well as container-framed access units (MP4 `av3a` / MPEG-TS)

## Build
Requires Rust 1.96+ (e.g. `1.98.1`):
```sh
cargo +1.98.1 build --release
```
The compiled plugin is `target/release/av3a_bridge.dll`.
