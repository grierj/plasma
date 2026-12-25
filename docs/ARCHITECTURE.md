# Plasma Architecture

Plasma is a from-scratch Matrix desktop client written 100% in **Blood (`0.0.22`)**, pairing a Discord-class native GPU UI (`pkg/ui` on Vulkan/`wgpu-native`) with full Matrix Client-Server API v3 + Simplified Sliding Sync (MSC3575) connectivity (`pkg/matrix`), a pure-Blood Matrix E2EE stack (`pkg/crypto`), WAL-mode SQLite Schema v2 persistence (`pkg/store` over `grierj/blood-sqlite`), and Linux desktop platform integration (`pkg/platform`).

## Security Notice

> Blood's `std.crypto` and `pkg/tls` are currently pre-alpha and unaudited. Plasma's pure-Blood E2EE (`plasma.crypto`) implements Matrix's wire formats cleanly and is validated against official NIST/RFC/Matrix test vectors as well as live Element Rust `vodozemac` interoperability tests, but should be treated as experimental until independently audited.

## Workspace Layout

Plasma is organized as an **8-package Blood workspace** (`workspace.blood`) with strict capability boundaries:

```text
                       ┌──────────────────────┐
                       │  cmd/plasma (main)   │
                       └────┬───────┬─────────┘
                            │       │
            ┌───────────────┘       └───────────────┐
            ▼                                       ▼
   ┌─────────────────┐                     ┌─────────────────┐
   │  pkg/ui (GPU)   │                     │   pkg/client    │
   └────────┬────────┘                     └──┬───┬───┬───┬──┘
            │                                 │   │   │   │
            │                ┌────────────────┘   │   │   └──────────────┐
            │                ▼                    ▼   ▼                  ▼
            │       ┌────────────────┐  ┌──────────────┐  ┌──────────┐  ┌──────────────┐
            │       │   pkg/matrix   │  │  pkg/store   │  │pkg/crypto│  │ pkg/platform │
            │       └────────┬───────┘  └──────┬───────┘  └──────────┘  └──────┬───────┘
            │                │                 │                               │
            └────────────────┴─────────────────┴───────────────┬───────────────┘
                                                               ▼
                                                      ┌─────────────────┐
                                                      │    pkg/model    │
                                                      └─────────────────┘
```

| Package | Path | Capabilities | Responsibility |
| --- | --- | --- | --- |
| `plasma.model` | `pkg/model/` | `[]` | Pure domain model: validated Matrix IDs, `PowerLevels`, Discord-style role tiers, custom roles (`CustomRole`), Space-wide role templates & diff structures, Room v12 creator metadata, audit log entries, timeline/thread/pin/search/call/push-rule models, SAS verification state, session info, and rich demo workspace fixture. |
| `plasma.crypto` | `pkg/crypto/` | `[]` (tests: `.Random`) | Pure-Blood Matrix E2EE: Unicode code-point Canonical JSON & Ed25519 JSON signing, AES-256 block/CBC-PKCS7/CTR, protobuf wire framing, Olm v3 Double Ratchet, Megolm v1 group sessions, Cross-Signing (`master`/`self_signing`/`user_signing` trust chains), SSSS (`m.secret_storage.v1.aes-hmac-sha2` + Base58 Recovery Key), Megolm Key Backup (`m.megolm_backup.v1.curve25519-aes-sha2`), Matrix v2 encrypted attachments, SAS v1 Emoji/Decimal verification, and AES-256-GCM local secret envelope (`seal_local_secret`/`open_local_secret`). |
| `plasma.matrix` | `pkg/matrix/` | `.Clock .Fs .Net .Process .Random .Scheduler` | Matrix Client-Server API v3 + Simplified Sliding Sync (MSC3575) over `http.Client`: `.well-known` discovery, capabilities, auth, `/sync` & sliding sync, rooms, spaces, threads, pins, search, presence, receipts, typing, push rules, room directory, knocking, MatrixRTC call state, cross-signing & key backup endpoints, account data, media, plus stateful in-memory `MockHomeserver` (`MockMatrixHttp` & `MockMatrixApp`). |
| `plasma.store` | `pkg/store/` | `.Clock .Fs .Stdio` | WAL-mode SQLite **Schema v2** cache and crypto store over `grierj/blood-sqlite` (`bsqlite`): core session/room/space/member/event/crypto/media tables (v1) plus cross-signing keys, account data, read receipts, custom roles, role templates, audit logs, and room search indexes (v2). |
| `plasma.platform` | `pkg/platform/` | `.Clock .Env .Fs .Process .Random .Stdio` | OS & Linux desktop integration: master keyring lookup/storage via `secret-tool` (with `PLASMA_KEYRING_KEY_HEX` env override), `notify-send` desktop notifications honoring room push rules, XDG `.desktop` entry generation/installation & `xdg-open` launcher, PipeWire/PulseAudio device discovery via `pactl`, and telemetry-free home-path-redacted diagnostics. |
| `plasma.client` | `pkg/client/` | `.Clock .Fs .Net .Process .Random .Scheduler .Stdio` | Engine orchestrator: incremental `/sync` & Simplified Sliding Sync loop, automatic OTK upload/replenishment, device & cross-signing trust tracking, Olm/Megolm encrypt/decrypt, `to_device` & SAS processing, key backup & SSSS orchestration, timeline projection (`m.replace`, `m.annotation`, `m.thread`, redactions, replies, pins, power levels), and background worker channels (`Channel<EngineCmd>` / `Channel<EngineEvent>`). |
| `plasma.ui` | `pkg/ui/` | `[]` (`allow_ffi` on `ui`) | Native GPU UI on Vulkan/`wgpu-native` with **Obsidian Dark** & **Alabaster Light** themes: login screen, space rail, collapsible channel sidebar, grouped Markdown chat timeline, Thread panel, Voice/Video call bar, role-grouped member drawer, `Ctrl+K` fuzzy Quick Switcher, `Ctrl+F` Room Search, **Roles & Permissions Studio** (custom roles, Room v12 creators, Space-wide role templates & diff preview, audit log), create room/space, E2EE/SAS verification, and settings modals. |
| `plasma` | `cmd/plasma/` | host caps | Executable entry `plasma.main`: CLI argument parsing (`--demo`, `--homeserver`, `--data-dir`, `--dark`/`--light`, `--sliding-sync`, `--diagnostics`, `--install-desktop`, `--headless-render`), platform/keyring bootstrapping, engine-to-UI bridge, and `ui.app.Runner` interactive event loop. |

## E2EE Design (`plasma.crypto` + `plasma.client`)

1. **Identity, Canonical JSON & Device Keys:** Each login generates or restores a pickled `OlmAccount` (Curve25519 identity key + Ed25519 signing key + signed Curve25519 one-time keys and fallback key). Canonical JSON strictly orders object keys by Unicode code point (UTF-8 lexicographical byte order, e.g. `U+E000 < U+1F600`) for Ed25519 signatures. Signed `device_keys` and 50 OTKs are uploaded via `/_matrix/client/v3/keys/upload` and replenished automatically when server counts drop below 25.
2. **Sending to Encrypted Rooms (Olm v3 + Megolm v1):** `e2ee_manager` manages one `OutboundGroupSession` per encrypted room (rotated after 100 messages, 7 days, or membership leave). Missing member device keys are queried via `/keys/query` and verified; devices without an active Olm session claim an OTK via `/keys/claim` and receive an Olm v3 PreKey `m.room_key` via `/sendToDevice/m.room.encrypted/{txnId}`. Room events are encrypted with Megolm v1 (`m.megolm.v1.aes-sha2`).
3. **Receiving & Replay Handling:** Incoming `to_device` envelopes are decrypted via Olm v3 (consuming the matching OTK on successful PreKey type-0 session creation), ingesting `m.room_key` into `InboundGroupSession` and persisting pickled state. Timeline events referencing a newly arrived session are automatically retried.
4. **Cross-Signing & SAS v1 Verification:** `cross_signing.blood` implements `master`, `self_signing`, and `user_signing` Ed25519 keypairs, device signing, peer master-key signing, and full multi-hop trust verification (`verify_self_signed_device` and `verify_user_device_via_cross_signing`). `sas.blood` implements `m.sas.v1` commitment, X25519 agreement, HKDF-SHA-256 7-emoji / 3-decimal derivation, and constant-time MAC verification (`std.crypto.ct_eq`).
5. **SSSS, Key Backup & Encrypted Media:**
   - `ssss.blood` implements `m.secret_storage.v1.aes-hmac-sha2` and Bitcoin Base58 recovery keys.
   - `backup.blood` implements `m.megolm_backup.v1.curve25519-aes-sha2` (X25519 → HKDF-SHA256 → AES-256-CBC PKCS#7 + 8-byte truncated HMAC-SHA256) with low-order Curve25519 rejection and secret zeroization.
   - Matrix v2 encrypted attachments use AES-256-CTR with zeroed low 64-bit IV bytes (`iv[8..16]`) and SHA-256 hash verification prior to decryption.
6. **Local At-Rest Protection:** `envelope.blood` provides `seal_local_secret` / `open_local_secret` (AES-256-GCM with domain-separated AAD and fresh 12-byte nonces), keyed by the 32-byte master key managed by `plasma.platform` (`secret-tool` OS keyring or `PLASMA_KEYRING_KEY_HEX`).

## Local Persistence (`plasma.store` Schema v2)

`plasma.store` opens `plasma.db` via `grierj/blood-sqlite` in `WAL` journal mode (`PRAGMA synchronous = NORMAL`) and runs transactional schema migrations tracked by `PRAGMA user_version`:

- **Schema v1 (Core & Crypto):**
  - `kv_meta` — session metadata, sync tokens, and local configuration
  - `rooms`, `space_children`, `room_members` — room directory, Space hierarchy, membership, and serialized `m.room.power_levels`
  - `events` — raw and decrypted timeline events indexed by `(room_id, seq)`
  - `device_keys`, `olm_sessions`, `inbound_group_sessions`, `outbound_group_sessions` — E2EE identity/ratchet state
  - `media_cache` — cached `mxc://` blobs and MIME types
- **Schema v2 (Cross-Signing, Roles Studio, Search & Audit):**
  - `cross_signing_keys` — per-user `master`/`self_signing`/`user_signing` public keys and verification flags
  - `account_data` — global and room-scoped account data (including SSSS metadata and push rules)
  - `read_receipts` — per-room user read-receipt markers
  - `custom_roles` — per-room custom role definitions (colors, badges, hoisting, power levels)
  - `role_templates` — reusable Space-wide role templates
  - `audit_log` — room-indexed moderation and permission change history (`idx_audit_room_ts`)
  - `room_search_index` — lowercased message body search index (`idx_search_room_ts`)

## Permissions & Room Management Model

Matrix encodes room authorization in numeric `m.room.power_levels` thresholds and per-user levels (plus Room v12 privileged creators). Plasma layers a Discord-class **Roles & Permissions Studio** directly over standard Matrix state events without sacrificing interoperability with Element or any Matrix homeserver:

- **Default Role Tiers:**
  - **Owner** (`100`)
  - **Admin** (`75..99`)
  - **Moderator** (`50..74`)
  - **Trusted** (`25..49`)
  - **Member** (`0..24`)
  - **Muted** (`< 0`)
- **Custom Roles & Room v12 Creators:** Define custom role names, colors, badges, hoisting behavior, and power-level mappings while honoring immutable Room v12 creators.
- **Space-Wide Role Templates & Diff Preview:** Author reusable role/permission templates at the Space level, preview the exact per-room power-level diff before applying, and push updates cleanly across child rooms.
- **Audit Log:** Moderation and permission mutations are persisted in `audit_log` for quick inspection inside the Roles & Permissions Studio.

## Verification & Testing Architecture

Plasma enforces correctness across three complementary test layers:

1. **Offline Unit & Integration Suite (`blood test pkg/ cmd/`):**
   - Pure cryptographic test vectors (NIST AES-256, RFC/Matrix Canonical JSON, Olm v3, Megolm v1, Cross-Signing, SSSS, Megolm Backup, Matrix v2 attachments, SAS, AES-GCM envelopes).
   - Full Matrix Client-Server v3 and Sliding Sync protocol coverage using the stateful in-memory `MockHomeserver` (`MockMatrixHttp` / `MockMatrixApp`).
   - SQLite Schema v2 migration & query tests, platform unit tests (keyring parsing, notification formatting, `pactl` parsing, desktop entry rendering, diagnostics redaction), and offscreen UI state/layout/shortcut tests.
2. **Live Local Matrix Synapse Harness (`scripts/synapse-test.sh`):**
   - Spins up an ephemeral containerized Matrix Synapse instance via `podman` on loopback HTTP (`127.0.0.1:18008`) with deterministic test configuration and lifted rate limits.
   - Registers local test users (`alice`, `bob`) and executes `blood test --show-output -k 'live Synapse' pkg/client/` against the real homeserver, tearing down containers and temp data on exit.
3. **Live Bidirectional Rust `vodozemac` Interop Harness (`scripts/interop-test.sh` + `scripts/interop/vodozemac_peer.py`):**
   - Spins up an ephemeral local Matrix Synapse instance via `podman` (`127.0.0.1:18009`) and registers both a Plasma user (`plasma_alice`) and a Rust `vodozemac` peer (`vodo_bob`).
   - Launches `scripts/interop/vodozemac_peer.py` via `uv` (`vodozemac`, `requests`, `cryptography`) — exercising the exact Rust cryptographic library that powers Element — in a background verify-and-reply loop while running `blood test --show-output -k 'vodozemac interop' pkg/client/`.
   - Validates bidirectional Olm v3 PreKey/normal sessions, Megolm v1 room message encryption/decryption, Matrix v2 AES-256-CTR encrypted attachments, verification, and encrypted key backup round-trips between Plasma's pure-Blood E2EE and Element's `vodozemac`, asserting `ok: true` in the peer result artifact.
