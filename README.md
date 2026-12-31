# Plasma

**Plasma** is a native Matrix desktop client written 100% in **Blood (`0.0.28`)** — combining a Discord-class GPU-accelerated user interface, pure-Blood Matrix end-to-end encryption, full Matrix Client-Server v3 + Simplified Sliding Sync connectivity, and first-class roles and permissions management.

> **Security Notice:** Blood's `std.crypto` and `pkg/tls` are currently pre-alpha and unaudited. Plasma's pure-Blood E2EE stack (`plasma.crypto`) implements Matrix's wire formats cleanly and is verified against official test vectors and live Element Rust `vodozemac` interoperability tests, but should be treated as experimental until independently audited.

---

## Installation

**Recommended: Install with your AI agent**

Tell your coding agent:

```text
Read https://raw.githubusercontent.com/grierj/plasma/master/INSTALL.md and install Plasma to my local system.
```

*(If you already cloned this repository: `"Read INSTALL.md and install Plasma to my local system."`)*

Prefer to install manually or inspect every step first? See [`INSTALL.md`](INSTALL.md) for the full prebuilt and build-from-source runbook, or download the latest archive from [GitHub Releases](https://github.com/grierj/plasma/releases).

---

## Features

### 1. Pure-Blood Matrix End-to-End Encryption (`pkg/crypto`)
Zero C/Rust crypto dependencies — the entire Matrix cryptographic stack is implemented directly in Blood:
- **Olm v3 Double Ratchet** — Curve25519 identity/one-time/fallback keys, PreKey & normal messages, receive chain management, and skipped message key caching.
- **Megolm v1 Group Sessions** — outbound/inbound room ratchet sessions with automatic rotation (message count, age, and membership changes) and session export/import.
- **Unicode Code-Point Canonical JSON** — strict UTF-8 lexicographical key ordering (`U+E000 < U+1F600`) and Ed25519 JSON signing/verification per the Matrix specification.
- **Cross-Signing** — Master, Self-Signing (SSK), and User-Signing (USK) Ed25519 keypairs with full trust-chain verification (`master → SSK → device` and `own_master → own_USK → peer_master → peer_SSK → peer_device`).
- **SSSS (Secret Storage)** — `m.secret_storage.v1.aes-hmac-sha2` encryption/decryption and Bitcoin Base58 Recovery Key encoding/decoding.
- **Megolm Key Backup** — `m.megolm_backup.v1.curve25519-aes-sha2` encrypted session backups with constant-time MAC verification and low-order Curve25519 rejection.
- **Matrix v2 Encrypted Attachments** — AES-256-CTR media encryption with zeroed low 64-bit counter and SHA-256 integrity verification before decryption.
- **SAS v1 Verification** — X25519 key agreement, commitment verification, HKDF-SHA-256 **7-emoji** and **3-decimal** Short Authentication Strings, and MAC validation.
- **Local Secret Envelope** — AES-256-GCM (`seal_local_secret` / `open_local_secret`) with domain-separated AAD and fresh 12-byte nonces for protecting local keys and secrets at rest.

### 2. Matrix Protocol & Sync (`pkg/matrix`, `pkg/client`)
- **Matrix Client-Server API v3** — `.well-known` homeserver discovery, password & token login, incremental `/sync`, room creation/joining/leaving, message sending/editing (`m.replace`), reactions (`m.annotation`), replies, redactions, media upload/download, and device/key management.
- **Simplified Sliding Sync (MSC3575)** — low-latency windowed room list synchronization via `--sliding-sync`.
- **Spaces & Rich Messaging** — hierarchical Space trees (`m.space.child`), **Threads** (`m.thread`), **Pinned Messages** (`m.room.pinned_events`), and full **Room Search**.
- **Realtime State & Discovery** — **Presence**, **Read Receipts**, **Typing Indicators**, per-room **Push Rules** (`All`, `MentionsOnly`, `Muted`), **Public Room Directory**, and **Room Knocking**.
- **MatrixRTC Call State** — MatrixRTC membership and voice/video call state management.

### 3. Discord-Class Native GPU UI (`pkg/ui`)
- **Native Vulkan Rendering (`bgpu-native`)** — fast, crisp desktop UI built on Blood's `ui` and `ui.app` stack without Electron or webviews, statically linked via pure-Blood [`bgpu-native`](https://github.com/Joseluk/bgpu) for single-binary Linux releases.
- **Themes** — **Obsidian Dark** (`--dark`, default) and **Alabaster Light** (`--light`), switchable on the fly via `Ctrl+Shift+D`.
- **Roles & Permissions Studio** — Discord-style role management backed directly by standard Matrix `m.room.power_levels` for full Element/homeserver interoperability:
  - Custom roles with colors, badges, hoisting, and power levels
  - **Room v12 creators** support
  - **Space-wide role templates** with live **diff preview** before applying across child rooms
  - Persistent **moderation & permission audit log**
- **Workspace Panels** — Space rail, collapsible category/channel sidebar, grouped Markdown chat timeline, **Thread panel**, **Voice/Video call bar**, role-grouped member drawer, fuzzy **Quick Switcher** (`Ctrl+K`), and **Room Search** (`Ctrl+F`).

### 4. Local Storage, Desktop Integration & Operations (`pkg/store`, `pkg/platform`)
- **SQLite Persistence (Schema v2)** — embedded WAL-mode local database powered by [`grierj/blood-sqlite`](https://github.com/grierj/blood-sqlite) storing rooms, space trees, timeline & decrypted events, Olm/Megolm pickles, cross-signing keys, account data, read receipts, custom roles, role templates, audit logs, and room search indexes.
- **OS Keyring Integration** — automatic master key storage and lookup via `secret-tool` (`libsecret`), with `PLASMA_KEYRING_KEY_HEX` environment override for headless/CI environments.
- **Desktop Notifications** — native Linux notifications via `notify-send` respecting room push levels and mention rules.
- **Audio & XDG Integration** — PipeWire/PulseAudio device discovery (`pactl`), XDG `.desktop` installation (`--install-desktop`), and external link opening (`xdg-open`).
- **Redacted Diagnostics** — telemetry-free `--diagnostics` output with automatic home-directory path redaction.

---

## Prerequisites

- **Blood toolchain:** `0.0.28` (`blood` on `PATH`)
- **C compiler:** `clang`
- **`bgpu-native` `v0.1.5`:** installed under `$HOME/.local/bgpu-native` (statically linked by `scripts/wgpu-cc` into a single binary; `gfx-rs/wgpu-native` v29 under `$HOME/.local/wgpu-native` or `WGPU_NATIVE_PREFIX=/path/to/prefix` also remains supported)
- **Linux runtime libraries & tools:**
  - Vulkan ICD loader (`vulkan-icd-loader`) + GPU Vulkan driver
  - `libsecret` (`secret-tool`) for OS keyring support
  - `libnotify` (`notify-send`) for desktop notifications
  - `pipewire-pulse` (`pactl`) for audio device discovery
- **Optional (for live integration & interop tests):** `podman`, `curl`, `python3`, and `uv`

---

## Building & Running

Build the Plasma desktop binary using the GPU linker wrapper (auto-detects `$HOME/.local/bgpu-native` for static linking, falling back to `$HOME/.local/wgpu-native`):

```bash
BLOOD_CC="$PWD/scripts/wgpu-cc" blood build plasma.main -o bin/plasma
```

To use a custom `bgpu-native` or `wgpu-native` v29 installation, export `WGPU_NATIVE_PREFIX` (and optionally `WGPU_STATIC=0` to force dynamic linking):

```bash
WGPU_NATIVE_PREFIX=/opt/bgpu-native BLOOD_CC="$PWD/scripts/wgpu-cc" blood build plasma.main -o bin/plasma
```

### Quick Start

```bash
# Explore the built-in interactive demo workspace (no homeserver required)
./bin/plasma --demo

# Connect to a Matrix homeserver with Simplified Sliding Sync enabled
./bin/plasma --homeserver https://matrix.org --sliding-sync

# Launch with the Alabaster Light theme and a custom profile directory
./bin/plasma --light --data-dir ~/.local/share/plasma-work
```

### CLI Flags

| Flag | Description |
| --- | --- |
| `--demo` | Open directly into the built-in rich demo workspace. |
| `--homeserver <url>` | Set the default Matrix homeserver URL (default: `https://matrix.org`). |
| `--data-dir <path>` | Directory for `plasma.db` and local session state. |
| `--dark` | Use the **Obsidian Dark** theme (default). |
| `--light` | Use the **Alabaster Light** theme. |
| `--sliding-sync` | Use Simplified Sliding Sync (MSC3575) instead of standard `/sync`. |
| `--diagnostics` | Print telemetry-free, home-path-redacted diagnostics and exit. |
| `--install-desktop` | Install the XDG `plasma.desktop` application entry and exit. |
| `--headless-render <path>` | Render offscreen via Vulkan/`bgpu-native` to a PNG image and exit. |
| `--login-screen` | Start directly on the login screen. |
| `--frames <n>` | Number of frames to step during `--headless-render` (default: `4`). |
| `--width <px>` | Window width in points (default: `1440`, minimum `320`). |
| `--height <px>` | Window height in points (default: `900`, minimum `240`). |
| `-V`, `--version` | Print version information and exit. |
| `-h`, `--help` | Print CLI usage help and exit. |

---

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| `Ctrl+K` | Open Quick Switcher (fuzzy search across rooms, channels, and DMs) |
| `Ctrl+F` | Open Room Search |
| `Ctrl+M` | Toggle the Member Drawer |
| `Ctrl+Shift+D` | Toggle between Obsidian Dark and Alabaster Light themes |
| `Escape` | Close active modal/panel or cancel active reply, edit, or selection |

---

## Testing

### 1. Offline Unit & Integration Suite

Runs all package unit tests, in-memory `MockHomeserver` Matrix protocol tests, pure-Blood E2EE test vectors, SQLite v2 store tests, platform tests, and offscreen UI tests:

```bash
BLOOD_CC="$PWD/scripts/wgpu-cc" blood test pkg/ cmd/
```

*(If `wgpu-cc` is already configured via `BLOOD_CC` in your environment, `blood test pkg/ cmd/` runs the full suite directly.)*

### 2. Live Local Matrix Synapse Integration Test

Spins up an ephemeral local Matrix Synapse homeserver in `podman`, registers test accounts, and runs Plasma's end-to-end encrypted room & sync tests against a real homeserver:

```bash
./scripts/synapse-test.sh
```

### 3. Live Bidirectional Element Rust `vodozemac` Interop Test

Spins up a local Matrix Synapse container and runs a real Rust `vodozemac` peer (the cryptographic engine used by Element) via `uv` to verify live bidirectional Olm v3 / Megolm v1 messaging, Matrix v2 encrypted attachments, verification, and key backup interoperability with Plasma's pure-Blood crypto stack:

```bash
./scripts/interop-test.sh
```

---

## Packaging

- **Agent-First Install Guide:** [`INSTALL.md`](INSTALL.md)
- **iOS App (iOS 17.4+, UIKit + Metal):** [`docs/IOS.md`](docs/IOS.md), [`ios/Plasma.xcodeproj`](ios/Plasma.xcodeproj), [`scripts/build-ios.sh`](scripts/build-ios.sh)
- **Freedesktop Entry & Icon:** [`packaging/linux/plasma.desktop`](packaging/linux/plasma.desktop), [`packaging/linux/plasma.svg`](packaging/linux/plasma.svg)
- **Arch Linux PKGBUILD:** [`packaging/linux/PKGBUILD`](packaging/linux/PKGBUILD)
- **Reproducible Portable Linux Release Tarball:**

```bash
./packaging/build-release.sh
# Produces dist/plasma-v0.6.1-linux-x86_64.tar.gz and dist/SHA256SUMS
# Bundle layout (static bgpu-native): bin/plasma, share/applications/plasma.desktop,
#                share/icons/hicolor/scalable/apps/plasma.svg, INSTALL.md, README.md,
#                LICENSE, THIRD_PARTY_NOTICES.md, and inner SHA256SUMS
```

---

## Architecture & License

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for a detailed overview of the 8-package workspace architecture, E2EE design, SQLite Schema v2, permissions model, and verification harnesses.

Licensed under the [MIT License](LICENSE).
