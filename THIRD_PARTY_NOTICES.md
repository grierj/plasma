# Third-Party Notices

Plasma is licensed under the MIT License (see `LICENSE`). Release bundles and
source builds incorporate or link against the following third-party components:

## wgpu-native (`v29.0.1.1`)
- **Source:** https://github.com/gfx-rs/wgpu-native
- **License:** MIT OR Apache-2.0
- **Usage:** Bundled as `lib/libwgpu_native.so` in prebuilt Linux release archives to provide Vulkan GPU rendering via WebGPU.

## blood-sqlite (`pkg/bsqlite`)
- **Source:** https://github.com/grierj/blood-sqlite
- **License:** See upstream repository license
- **Usage:** Embedded SQLite bindings for Plasma's local WAL-mode Schema v2 store.

## Blood Standard & Workspace Libraries (`0.0.26`)
- **Source:** Blood toolchain (`0.0.26`) and Blood package registry (`http`, `md`, `fuzzy`, `image`, `ui` family)
- **License:** See upstream Blood toolchain and package licenses
- **Usage:** Compiled into Plasma; `vendor/ui*` carries a local workspace copy originally vendored from Blood `0.0.22`'s `ui` packages for Linux build compatibility (see `docs/BLOOD_FINDINGS.md`).
