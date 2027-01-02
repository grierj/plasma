# Blood Findings (`plasma`)

Issues and workarounds encountered building Plasma on Blood `0.0.22`–`0.0.26` (Linux x86-64).

## F-001 — `ui` vendoring status (resolved upstream in `0.0.26`, retained for 3 tracked UI features)
- **Original cause (`0.0.22`):** Blood `0.0.22` passed `-fno-gnu-inline-asm` to external `.Blood` C sources, which conflicted with `UI_LINUX_DEP_LIB`'s inline-asm `.deplibs` emission in `pkg/ui/linux/ui_linux.h`.
- **Upstream resolution (`0.0.26`):** Blood `0.0.26` replaced GNU inline asm with a `.blood.deplibs` data section, and also landed native right/middle-click (`v.on_right_click`), native `ui.Font.line_height`, and platform multiline field plumbing.
- **Current status:** `vendor/ui*` is synced to **Blood `0.0.26`** (with obsolete `0.0.22` right-click, `line_height`, and `.deplibs` patches dropped, and `abi`/`color`/`gpu`/`motion` sourced directly from `.Blood`). We still retain `vendor/ui*` (all `ui.*` subpackages stay together because Blood `0.0.26` enforces a single package owner per `ui.` namespace prefix) solely for three Plasma features not yet upstream:
  1. **Wrapping multiline `TextField` (`View.multiline_field`)** — tracked in [`anomalyco/blood#9219`](https://github.com/anomalyco/blood/issues/9219) and [`#2249`](https://github.com/anomalyco/blood/issues/2249).
  2. **Programmatic `View.scroll` & sticky-bottom chat scroll (`ScrollTarget`, `scroll_sticky_bottom`, `is_scrolled_up`, `Runner.is_scrolled_up`/`rect_of`)** — tracked in [`anomalyco/blood#1390`](https://github.com/anomalyco/blood/issues/1390), [`#4822`](https://github.com/anomalyco/blood/issues/4822), and [`#5881`](https://github.com/anomalyco/blood/issues/5881).
  3. **Inline wavy underlines on text fields (`View.field_squiggle`, `FieldUnderline`)** — tracked in [`anomalyco/blood#11406`](https://github.com/anomalyco/blood/issues/11406).
- **Unvendor trigger:** Once those three capabilities land in upstream Blood `pkg/ui`, drop `vendor/ui*` entirely and depend directly on `ui` / `ui.app` (`source: .Blood`).

## F-002 — `bsqlite` fork
- Plasma uses [`grierj/blood-sqlite`](https://github.com/grierj/blood-sqlite) (`v1.3.0`, `pkg/bsqlite`) instead of upstream `.Blood` `bsqlite` for its latest query/write fixes, SQL bindings, and ~3x performance improvements.

## F-003 — Linux WebGPU static linking via `bgpu-native`
- Upstream Blood `pkg/ui` on Linux currently depends on `libwgpu_native` (tracked in [`anomalyco/blood#180`](https://github.com/anomalyco/blood/issues/180) and [`#812`](https://github.com/anomalyco/blood/issues/812)).
- Plasma's Linux wrapper ([`scripts/wgpu-cc`](../scripts/wgpu-cc)) and release packager ([`packaging/build-release.sh`](../packaging/build-release.sh)) default to [`Joseluk/bgpu`](https://github.com/Joseluk/bgpu) `bgpu-native` `v0.1.5` (`$HOME/.local/bgpu-native`) and link its symbol-localized `libwgpu_native.a` statically into `bin/plasma`, producing a single self-contained Linux binary with no sibling `lib/libwgpu_native.so`. Dynamic `wgpu-native` builds remain supported via `WGPU_NATIVE_PREFIX` / `WGPU_STATIC=0`.

## F-004 — No inline rich widget / pill spans inside `ui.TextField`
- Blood's `ui.TextField` / `View.multiline_field` stores and renders plain UTF-8 text spans (with optional `FieldUnderline` squiggles), without inline rich-object / capsule-pill embedding inside the editable glyph stream.
- **Workaround:** Autocomplete inserts human-readable `@DisplayName ` into the editable text buffer, records a `plasma.ui_core.DraftMention { user_id, display_name, avatar_mxc }` alongside the draft, renders a removable `[avatar] DisplayName ×` capsule pill strip directly above the composer on both Desktop and Mobile, and resolves explicit mentions to standard Matrix `m.mentions.user_ids` + `<a href="https://matrix.to/#/@user:server">DisplayName</a>` HTML so both local echoes and received messages render inline display-name pills everywhere.
- **Remove when:** Upstream `ui.TextField` supports inline rich spans / atomic chips.

## F-005 — Multiline tap hit-testing under `NoHostText` in `vendor/ui/slab/field.blood`
- `place_field_hit` (`vendor/ui/slab/field.blood`) calls `ml_visual_hit` under `NoHostText`, estimating proportional glyph widths from the average byte advance (`char_adv`) of the first 64 bytes of the field instead of querying the host font shaper (`ui.host.HostText`).
- For proportional fonts with narrow prefix characters (such as `https://x.com/i/status/...` where `i`, `t`, `l`, `/` are narrow and trailing digits/query characters are wider), tapping directly on a wrapped line can place the caret slightly off from the tapped glyph even though rendering and end-of-buffer caret layout use exact CoreText/FreeType advances.
- **Remove when:** Upstream `ui.slab` routes `place_field_hit` through the active `ui.host.HostText` service during pointer hit-testing.

## F-006 — macOS desktop Keychain via `/usr/bin/security` instead of native Keychain Services
- Blood `std` does not yet ship a cross-platform OS keyring API, and macOS desktop releases are currently ad-hoc signed (`codesign --sign -`), which does not provide a stable designated code-signing requirement across updates for per-app `SecItemAdd` ACLs.
- **Workaround:** `pkg/platform/keyring.blood` invokes `/usr/bin/security` (`find-generic-password` and `security -i` over stdin so secrets never appear in `argv`). Note that items created by `/usr/bin/security` trust `/usr/bin/security` in their default Keychain ACL, meaning another same-user process invoking `/usr/bin/security` against an unlocked login Keychain could read the item. In addition, desktop `pkg/store` still permits unsealed storage when a keyring is unavailable (to avoid breaking headless Linux setups without D-Bus Secret Service); strict fail-closed storage mode is tracked alongside the SQLite session encryption migration.
- **Remove when:** Upstream Blood provides a native macOS `Security.framework` keyring package (or Plasma ships Developer ID–signed macOS builds with a minimal native Keychain Services bridge).

## F-007 — No `std.sys.Fs.set_mode` / `chmod` for tightening pre-existing POSIX files/directories
- Blood `0.0.30` `std.sys.Fs` provides `create_dir_mode` and `open_mode_os` for setting permissions on newly created paths and `lstat`/`stat` for inspecting `st_mode`, but does not expose a service-level `set_mode` / `chmod` operation (`std.os.fchmod` requires `std.os.Libc` FFI).
- **Workaround:** `pkg/store/store.blood` and `pkg/platform/desktop.blood` pre-create new data directories (`0700`) and SQLite files (`0600`) via `create_dir_mode`/`open_mode_os`, and only spawn `chmod 0700/0600 -- <path>` when `lstat` reveals loose group/other bits on a pre-existing directory or database/WAL/SHM file.
- **Remove when:** Upstream `std.sys.Fs` exposes `set_mode` / `set_mode_fd`.
