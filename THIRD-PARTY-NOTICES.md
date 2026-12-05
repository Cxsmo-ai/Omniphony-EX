# Third-Party Notices & Licensing

This repository and its release bundles include or reference the following third-party software and assets alongside original work by **Cxsmo-ai** (see `NOTICE` and `CITATION.cff`):

| Component | Version / Details | License / Upstream |
| --- | --- | --- |
| **Omniphony-EX Extra Decoders & Extensions** | `av3a_bridge`, `mpegh_bridge`, `oxideav-ac4` integration, `mpv-source` spatial/disc/ISO extensions, `portable_config` integration | Copyright (c) 2026 **Cxsmo-ai** — `GPL-3.0-only` + GPLv3 §7(b)–(e) notices (`NOTICE`, `CITATION.cff`) |
| **mpv** | `v0.41.0` (patched source included in `mpv-source/`) | `GPL-2.0-or-later` / `LGPL-2.1-or-later` (`mpv-source/Copyright`, `mpv-source/LICENSE.GPL`, `mpv-source/LICENSE.LGPL`) — https://mpv.io/ |
| **FFmpeg** | `8.1.1` (`libavcodec 62.28.101`, `libavdevice 62.3.101`, `libavfilter 11.14.101`, `avformat-62`, `avutil-60`, `swresample-6`, `swscale-9`) | `LGPL-2.1-or-later` / `GPL-2.0-or-later` — https://ffmpeg.org/ |
| **libplacebo** | `v7.360.1` | `LGPL-2.1-or-later` — https://libplacebo.org/ |
| **avs3a-rust** | Native Rust `AVS3-P3` / Audio Vivid decoder (`avs3a-rust/`, extended by **Cxsmo-ai**) | `MIT`, Copyright (c) 2026 `1254qwer` & Copyright (c) 2026 `Cxsmo-ai` (`avs3a-rust/LICENSE`) |
| **libmpegh** | MPEG-H 3D Audio Low Complexity decoder library linked by `mpegh_bridge` | `BSD-3-Clause-Clear` (see upstream `LICENSE` & `LICENSE2` patent non-grant / third-party patent disclaimer) — https://github.com/ittiam-systems/libmpegh |
| **Omniphony / `orender`** | `0.7.0` (`ABI 0.15`, `orender.dll`) | `GPL-3.0-or-later` — https://github.com/mgth/Omniphony |
| **`bridge_api`** | `0.8.0` (`bridge_api/`) | `MIT` (`bridge_api/Cargo.toml`) — https://github.com/mgth/Omniphony |
| **Harletty Bridges** | `v0.9.0` (`harletty_dolby_bridge.dll`, `harletty_dts_bridge.dll`, `harletty_iamf_bridge.dll`) | `Apache-2.0` / `LGPL-2.1-or-later` (`dca`), compiled bridges `GPL-3.0-or-later` — https://github.com/harletty/harletty-bridge |
| **OxideAV AC-4 Adapter** | `v0.1.70` / `v0.1.71` (`omnifusion_ac4_adapter.dll`, `oxideavSource 0.0.8`) | Bundled in `runtime/oxideav-ac4/` for in-process `AC-4` / `AC-4 IMS` decoding |
| **HRTF SOFA Files** | `Meta_Universal_HRTF_48k_16384pts_128tap_Omniphony.sofa`, `Meta_Universal_HRTF_192k_16384pts_512tap_32bit_Omniphony.sofa` | Derived from **Meta XR Audio SDK** (Meta Quest Audio SDK Universal HRTF) — subject to Meta XR SDK License Terms (proprietary external data assets, not `CC-BY-4.0`; for an open `CC-BY-4.0` HRTF dataset see https://github.com/facebookresearch/SS2_HRTF) |
