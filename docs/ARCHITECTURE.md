# Plasma Architecture

Plasma is a from-scratch Matrix desktop client written 100% in **Blood (`0.0.22`)**, pairing a modern Discord-inspired native GPU UI (`pkg/ui` + `pkg/ui/app`) with full Matrix Client-Server API v3 connectivity (`pkg/http`), pure-Blood Matrix E2EE (`std.crypto`), and local SQLite persistence (`pkg/bsqlite`).

## Security Notice

> Blood's `std.crypto` and `pkg/tls` are currently pre-alpha and unaudited. Plasma's pure-Blood E2EE (`plasma.crypto`) implements Matrix's wire formats cleanly and is validated against official NIST/RFC/Matrix test vectors, but should be treated as experimental until independently audited.

## Workspace Layout

| Package | Path | Caps | Responsibility |
| --- | --- | --- | --- |
| `plasma.model` | `pkg/model/` | `[]` | Pure domain model: validated Matrix IDs, `PowerLevels` & Discord-style role tiers, timeline events, rooms/spaces, members, devices, SAS verification state, session info, demo workspace fixture. |
| `plasma.crypto` | `pkg/crypto/` | `[]` (tests: `.Random`) | Pure-Blood Matrix E2EE: Canonical JSON & Ed25519 JSON signing, AES-256 block/CBC-PKCS7/CTR, protobuf wire framing, Olm v3 Double Ratchet, Megolm v1 group sessions, SSSS + Base58 Recovery Key, SAS v1 Emoji verification. |
| `plasma.matrix` | `pkg/matrix/` | `.Clock .Fs .Net .Process .Random .Scheduler` | Matrix Client-Server API v3 over `http.Client` (discovery, auth, `/sync`, rooms, spaces, edits, reactions, redactions, power levels, keys, sendToDevice, media) + stateful in-memory `MockHomeserver` (`http.Client` layer + `http.App` adapter). |
| `plasma.store` | `pkg/store/` | `.Clock .Fs .Stdio` | Embedded-schema SQLite cache and crypto store over `bsqlite` (WAL mode): session, sync token, rooms, space tree, members, timeline events & decrypted cache, pickled Olm/Megolm sessions, device keys, media cache. |
| `plasma.client` | `pkg/client/` | `.Clock .Fs .Net .Process .Random .Scheduler .Stdio` | Engine orchestrator: automatic OTK upload/replenishment, device key tracking, Olm/Megolm encrypt/decrypt, `to_device` & SAS processing, timeline projection (`m.replace`, `m.annotation`, redactions, replies, power levels), background worker via `Channel<EngineCmd>`/`Channel<EngineEvent>`. |
| `plasma.ui` | `pkg/ui/` | `[]` (`allow_ffi` on `ui`) | Modern Discord-inspired GPU UI ("Plasma Obsidian" dark & light palettes): login screen, space rail, collapsible channel sidebar, grouped markdown chat timeline, role-grouped member drawer, `Ctrl+K` fuzzy quick switcher, permissions/role manager, create room/space, E2EE/SAS modal, settings modal. |
| `plasma` | `cmd/plasma/` | host caps | Executable entry `plasma.main`: CLI flags, `ui.app.Runner` interactive loop, background engine worker, `--demo` and `--headless-render` modes. |

## E2EE Design

1. **Identity & Keys:** Each login generates or restores a pickled `OlmAccount` (Curve25519 identity key + Ed25519 signing key + signed Curve25519 one-time keys). Signed `device_keys` and 50 OTKs are uploaded via `/_matrix/client/v3/keys/upload`; OTKs replenish automatically when count falls below 25.
2. **Sending to Encrypted Rooms:** `e2ee_manager` manages one `OutboundGroupSession` per room (rotated after 100 messages, 7 days, or membership leave). Missing member device keys are fetched via `/keys/query` and verified; devices without an Olm session claim an OTK via `/keys/claim` and receive an Olm v3 PreKey `m.room_key` via `/sendToDevice/m.room.encrypted/{txnId}`. Event payloads are encrypted with Megolm v1 (`m.megolm.v1.aes-sha2`).
3. **Receiving:** Incoming `to_device` envelopes are decrypted via Olm v3 (creating inbound sessions for PreKey type-0 messages), ingesting `m.room_key` into `InboundGroupSession` and persisting pickled state. Timeline events referencing a newly arrived session are automatically retried.
4. **Verification & Backup:** `sas.blood` implements `m.sas.v1` commitment, X25519 agreement, HKDF-SHA-256 7-emoji / 3-decimal derivation, and MAC calculation. `ssss.blood` implements `m.secret_storage.v1.aes-hmac-sha2` and Bitcoin Base58 recovery keys.

## Permissions & Room Management Model

Matrix stores room authorization in `m.room.power_levels` (numeric thresholds and per-user levels). Plasma layers a Discord-friendly role abstraction directly over standard Matrix state events:

- **Owner** (`100`)
- **Admin** (`75..99`)
- **Moderator** (`50..74`)
- **Trusted** (`25..49`)
- **Member** (`0..24`)
- **Muted** (`< 0`)

Users can inspect and edit both human-readable role presets (Send Messages, Invite, Kick, Ban, Redact, Change Room Settings, Edit Permissions) and per-member role tiers without losing full interoperability with Element or any Matrix homeserver.

## Element-Desktop Parity Roadmap

- **Implemented Foundation:** Multi-space rail, categories/channels/DMs, login & `.well-known` discovery, incremental `/sync`, send/edit/reply/react/redact, pagination, typing, unread/highlight counts, Markdown rendering, member list & roles, power-level editor, fuzzy `Ctrl+K` quick switcher, pure-Blood Olm/Megolm/SSSS/SAS crypto, persistent SQLite store, live & mock server testing.
- **Next Iterations:** Cross-signing bootstrapping & full SSSS backup sync with live homeservers, sliding sync (MSC4186), threads drawer, rich media uploads/drag-and-drop/encrypted attachment previews, push notifications & system tray, voice/video calls (MatrixRTC / LiveKit), SSO/OIDC login, and custom Space-level role inheritance policies.
