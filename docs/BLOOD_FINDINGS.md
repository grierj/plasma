# Blood Findings (`plasma`)

Issues and workarounds encountered building Plasma on Blood `0.0.22`–`0.0.26` (Linux x86-64).

## F-001 — `ui` external `.Blood` dependency fails to compile on Linux due to `-fno-gnu-inline-asm` vs `UI_LINUX_DEP_LIB`
- **Where:** `pkg/ui/linux/ui_linux.h:75` (`UI_LINUX_DEP_LIB`) compiled as an external `.Blood` package.
- **What happened:** Blood `0.0.22` appends `-fno-gnu-inline-asm -fno-asm-blocks -fno-autolink` (`native_with_external_no_asm`) when compiling C sources in external dependencies. On Linux hosts where Wayland/XCB/xkbcommon headers are installed, `ui_linux.h` sets `UI_LINUX_HAS_SHELL=1` and emits `__asm__(".section .deplibs,\"MS\",%0x6fff4c04,1\n.asciz \"" lib "\"\n.previous")`, causing Clang to abort with `error: GNU-style inline assembly is disabled`.
- **Workaround:** Vendored Blood `0.0.22`'s `ui` and `ui.app` packages locally under `vendor/ui/` and `vendor/ui_app/` as workspace members (keeping the exact `ffi` block unmodified).
- **Upstream fix idea:** Either allow `.deplibs` emission without GNU inline asm / allowlist `ui`'s Linux host C sources, or have Blood pass explicit `-l<lib>` flags for optional probed libraries instead of inline-asm `.deplibs`.

## F-002 — `bsqlite` fork
- Plasma uses [`grierj/blood-sqlite`](https://github.com/grierj/blood-sqlite) (`master`, `pkg/bsqlite`) instead of upstream `.Blood` `bsqlite` for its latest query/write fixes and performance improvements.
