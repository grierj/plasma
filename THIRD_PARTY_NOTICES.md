# Third-Party Notices

Plasma is licensed under the MIT License (see `LICENSE`). Release bundles and
source builds incorporate or link against the following third-party components:

## bgpu-native (`v0.1.5`)
- **Source:** https://github.com/Joseluk/bgpu
- **License:** MIT (includes work ported from `gfx-rs/wgpu` & `naga`, and Vulkan bindings generated from `ash-rs/ash` / Khronos Vulkan-Docs, used under MIT)
- **Usage:** Statically linked via `libwgpu_native.a` into prebuilt Linux release binaries to provide pure-Blood WebGPU/Vulkan GPU rendering with no external `libwgpu_native.so` runtime dependency.

## wgpu-native (`v29.0.1.1`, optional dynamic fallback)
- **Source:** https://github.com/gfx-rs/wgpu-native
- **License:** MIT OR Apache-2.0
- **Usage:** Optional alternative dynamic WebGPU backend when building against a system or local `wgpu-native` prefix (`WGPU_NATIVE_PREFIX`).

## blood-sqlite (`v1.1.0`, `pkg/bsqlite`)
- **Source:** https://github.com/grierj/blood-sqlite
- **License:** See upstream repository license
- **Usage:** Embedded SQLite bindings for Plasma's local WAL-mode Schema v2 store.

## Blood Standard & Workspace Libraries (`0.0.26`)
- **Source:** Blood toolchain (`0.0.26`) and Blood package registry (`http`, `md`, `fuzzy`, `image`, `ui` family)
- **License:** See upstream Blood toolchain and package licenses
- **Usage:** Compiled into Plasma; `vendor/ui*` carries a local workspace copy synced to Blood `0.0.26` with three tracked UI patches (see `docs/BLOOD_FINDINGS.md`).
