# Agent Guidelines

Follow these rules whenever working in `plasma`:

1. **Read the Blood `SKILL.md` before considering any change.**
   Read the upstream Blood skill guide at [skills/blood/SKILL.md](https://github.com/anomalyco/blood/blob/dev/skills/blood/SKILL.md) (or the matching offline copy shipped with the pinned toolchain under `~/.blood/toolchains/v<version>/share/skill/SKILL.md` or `~/.local/blood-<version>/share/skill/SKILL.md`) before planning or writing code. Reuse upstream `std` and built-in packages (`ui`, `http`, `tls`, `verify`, etc.) and current Blood idioms rather than hand-rolling duplicates.

2. **Keep Plasma in Blood—and minimize platform glue.**
   Write all application logic, Matrix protocol, E2EE, storage, and UI in Blood (`pkg/`, `cmd/`). Keep host/platform shims (such as the UIKit/Metal host under `ios/` and `vendor/ui/ios/`) strictly minimal, and avoid introducing third-party C/Rust dependencies. Whenever a Blood stdlib or `ui` gap forces a workaround or vendored patch, record it in [`docs/BLOOD_FINDINGS.md`](docs/BLOOD_FINDINGS.md) or [`docs/IOS.md`](docs/IOS.md) so it can be removed once upstream catches up.

3. **Prefer formal proofs over unit tests unless there is no significant benefit.**
   Use Blood's `verify` package (`verify.Model` + `verify.Sut` state-machine conformance, `verify.breaks` mutation checks, `verify.property` / `verify.compare` with `verify.ReachTracker`) for stateful protocols, E2EE ratchets/key state, sync/permissions/roles, caches, bounds/orderings, concurrency, and UI state invariants. Reserve plain unit tests for trivial wiring, exact Matrix/crypto test vectors, or UI layout/regression fixtures where a formal model or property test adds no meaningful coverage.

4. **Benchmark before and after—and push performance forward on every major change.**
   Capture before/after benchmarks on every major change (sync, crypto, SQLite storage, or UI layout/rendering). Do not settle for merely avoiding regressions: actively look for ways to make Plasma faster and leaner, unless doing so would compromise security, correctness, or functionality.

5. **Preserve desktop and iOS parity across shared packages.**
   When changing shared packages (`pkg/*`, `vendor/ui/*`), verify that desktop and iOS both stay green—run `blood test` (and `blood check` / `blood lint`), keep mobile layout lint clean (`pkg/ui/ui_tests.blood`), and verify the iOS staticlib build (`./scripts/build-ios.sh sim`) when touching UI or iOS bridge code.
