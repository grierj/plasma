# Plasma Design System (`DESIGN.md`)

Plasma is a native GPU-accelerated Matrix desktop client written in pure Blood (`wgpu-native` / Vulkan & Metal). This document is the single source of truth for Plasma's visual language, spacing, typography, radii, elevation, responsive layout, and automated UI lint guarantees.

It integrates Plasma's established visual identity (Obsidian/Alabaster & curated palettes, squircle/capsule shapes, Discord-smooth message interaction, pure-Blood E2EE clarity) with six industry layout and spacing systems:

- **Apple Human Interface Guidelines (Layout)** — **Primary tie-breaker** whenever standards conflict: content-first hierarchy, negative space & alignment over nested boxes, `1pt` hairline desktop split dividers, `10pt` absolute desktop type floor, `28pt` default / `20pt` minimum desktop pointer targets, readable prose measure, and persistent selection highlights.
- **Google Material Design 3 (Canonical Layouts)** — List-Detail, Supporting Pane (never displacing the active timeline when space allows), Feed card grids, and a hard 3-pane ceiling.
- **Microsoft Fluent 2 (4px Spacing System)** — `4pt` base ramp with `2pt` / `6pt` optical half-steps, coupled Card padding/gap tiers, `0pt` docked screen-edge radii, Dark-mode `1pt` surface strokes, and coherent workspace density modes.
- **IBM Carbon (2px–64px Spacing Scale)** — Explicit **Micro/Component (`2–16pt`)** vs **Macro/Layout (`16–64pt`)** separation (`16pt` hinge), parent-owned stacking (`gap` on containers, zero outer margins on children), breakpoint outer-padding step-downs, and vertical center-alignment of icons to text.
- **Atlassian Design (Spacing Governance)** — Single source of truth via semantic tokens (`pkg/ui/tokens.blood`), Gestalt proximity (`inner gap < container pad < outer section gap`), and automated test/lint enforcement banning ad-hoc magic numbers.
- **Ant Design (24-Column Grid)** — Fixed gutters (`16pt` dense / `24pt` spacious) with dynamic column tracks, `≤ 4` horizontal boxes per row, `200 + 8n` nav widths, `48 + 8n` top bar height, horizontal-to-vertical form stacking below `576pt`, and Instant Effect (Settings) vs. Submission Effect (Roles Studio) persistence consistency.

---

## 1. Color System & Palettes (`pkg/ui/theme.blood`)

Plasma defines a 33-token semantic `PlasmaPalette`:

- **Surfaces (6):** `rail_bg` → `sidebar_bg` → `canvas_bg` → `elevated_bg` → `code_bg` / `input_bg` (stepped luminance hierarchy so panes separate naturally without heavy borders).
- **Interactive states (3):** `hover_bg`, `active_bg`, `pressed_bg`.
- **Chrome (2):** `border` (`1pt` hairline dividers and dark-mode surface edges), `scrim` (modal backdrop).
- **Brand accent (5):** `accent`, `accent_hover`, `accent_tint`, `accent_border`, `on_accent`.
- **Semantic status (6):** `emerald` / `emerald_tint` (verified, encrypted, online), `amber` / `amber_tint` (unverified, pinned, warning), `coral` / `coral_tint` (destructive, error, blocked).
- **Typography & links (5):** `text_primary`, `text_secondary`, `text_muted`, `link`, `link_hover`.
- **Role hierarchy (6):** `role_owner`, `role_admin`, `role_moderator`, `role_trusted`, `role_member`, `role_muted`.

### Curated Presets & Desktop Theme Sync
Seven presets ship built-in: `obsidian` (default Dark), `alabaster` (Light), `tokyonight`, `catppuccin`, `gruvbox`, `matte`, plus `system` (ingests `~/.config/omarchy/current/theme/colors.toml` via `derive_system_palette`).
- **Contrast requirement (Apple HIG / WCAG AA):** Every palette must achieve **≥ 4.5:1** contrast for body/UI text (`≤ 17pt`) and **≥ 3.0:1** for large text and interactive UI graphics, verified mechanically via `ui.lint_contrast`.
- **Quiet E2EE signaling:** Never stamp a "Verified" badge on every message. Reserve timeline badges strictly for anomalies (`Unencrypted` in an encrypted room, `Blocked` sender device) and keep device trust state in the pinned Verification Shield + Settings → Encryption.

---

## 2. Spacing Scale & Proximity Governance (`pkg/ui/tokens.blood`)

All gaps and padding derive from a **4pt core grid** with explicit **2pt** and **6pt** optical half-steps for micro chat/icon alignment (Fluent 2 / Carbon / Atlassian):

| Token | Value | Tier | Canonical Usage |
| :--- | ---: | :--- | :--- |
| `SPACE_0` | `0pt` | Micro | Flush edges, compact feed gap |
| `SPACE_2` | `2pt` | Micro (half-step) | Hairline micro-gaps, tight badge vertical pad, compact continuation row pad |
| `SPACE_4` | `4pt` | Micro | Tightest sibling gap (reaction chips, icon-to-badge, sender→body in normal density) |
| `SPACE_6` | `6pt` | Micro (optical nudge) | Icon-to-label gap in controls, inline metadata pairs, dense card sub-gaps |
| `SPACE_8` | `8pt` | Micro (Base unit) | Standard sibling gap, compact card pad/gap, modal button gap, sidebar item rhythm |
| `SPACE_12` | `12pt` | Micro | Default card/embed pad & gap, avatar→body gap, button horizontal pad, compact drawer pad |
| `SPACE_16` | `16pt` | **Bridge (Micro ↔ Macro)** | Standard container/card/header horizontal pad, dense grid gutter, form row gap |
| `SPACE_20` | `20pt` | Macro | Medium section separation |
| `SPACE_24` | `24pt` | Macro | Modal outer padding, full-canvas outer padding, Settings card-to-card gap, spacious grid gutter |
| `SPACE_32` | `32pt` | Macro | Major section breaks, wide view horizontal breathing room |
| `SPACE_40` | `40pt` | Macro | Avatar/rail-button structural step, transitional band spacing |
| `SPACE_48` | `48pt` | Macro | Modal content bottom margin / empty-state separation |
| `SPACE_64` | `64pt` | Macro | Rail width, major empty-state/hero breathing room |

### Core Spacing Rules
1. **Proximity invariant:** `inner element gap < container padding <= inter-section gap`.
2. **No nested boxes inside boxes (Apple HIG):** Inside a card or grouped container, separate sub-groups with padding (`SPACE_12`–`SPACE_16`) and alignment rather than wrapping cards inside cards.
3. **Parent-owned stacking (Carbon):** Reusable rows, pills, and cards carry zero outer margins; enclosing `col`/`row` containers own spacing via `gap`.
4. **No fractional or odd magic numbers:** Do not introduce `1.5`, `2.5`, `3`, `5`, `7`, `9`, `11`, or `14` literals in UI layout code.

### Message Density Presets (`ChatMetrics` in `pkg/ui/theme.blood`)
All three user densities snap strictly onto the token scale:

| Metric | `compact` | `normal` (default) | `cozy` |
| :--- | ---: | ---: | ---: |
| `feed_gap` | `0pt` | `2pt` | `4pt` |
| `head_pad_y` | `2pt` | `4pt` | `8pt` |
| `cont_pad_y` | `2pt` | `2pt` | `4pt` |
| `group_gap` | `4pt` | `8pt` | `12pt` |
| `body_gap` | `2pt` | `4pt` | `8pt` |
| `block_gap` | `4pt` | `6pt` | `8pt` |
| `avatar_gap` | `8pt` | `12pt` | `16pt` |

---

## 3. Shape, Concentric Radii & Elevation

| Token | Value | Usage |
| :--- | ---: | :--- |
| `R_NONE` | `0pt` | Screen-edge docked panes (rail, sidebar, header bars, inline drawers) |
| `R_XS` | `4pt` | Micro indicators, compact tags |
| `R_SM` | `6pt` | Message hover/selection rows, small icon buttons, tight inline chips |
| `R_MD` | `8pt` | Buttons, inputs, list items, search rows, inline media frames, floating message action pill |
| `R_LG` | `12pt` | Cards, composer box, welcome/verification cards, settings sections, popovers, context menus |
| `R_XL` | `16pt` | Modals, studio dialogs, Login card |
| `R_SQUIRCLE` | `14pt` | Rail Space/Home orbs (`squircle: true`) |
| `R_PILL` | `999pt` | Capsules (`corners: .Capsule`): unread badges, role badges, filter chips, Jump-to-Latest |

### Shape & Elevation Rules
- **Concentric nesting (`LINT_CONCENTRIC_RADIUS`):** Nested rounded containers obey `inner_radius ≈ outer_radius - padding` (e.g., `R_LG=12` card with `SPACE_4`–`SPACE_8` pad holds `R_MD=8` or `R_SM=6` controls; `R_XL=16` modal holds `R_LG=12` sub-cards and `R_MD=8` inputs/buttons).
- **Squircle image safety (`SquircleClip`):** Monogram avatars and rail orbs use `squircle: true`; whenever an avatar renders a raster image (`clip_children: true`), `draw_clipped_avatar` automatically switches to rounded-rect (`squircle: false`) with proportional radius `avatar_radius(size)`.
- **Flat dark borders & restrained shadows (Fluent 2 / Apple HIG):** Docked panes separate via `1pt` `border` hairlines and surface tone steps (no shadows). Cards/popovers/modals always include a `1pt` `border` (essential in Obsidian Dark), pairing elevation strictly by tier: floating action pill/popovers (`shadow_blur: 16`), modal dialogs (`shadow_blur: 32`, `shadow_dy: 12`, `scrim`).

---

## 4. Typography Scale (Apple HIG 10pt Desktop Floor)

Twenty ad-hoc font sizes collapse into an **8-step semantic scale** (never below `10pt` on desktop):

| Token | Size | Weight | Usage |
| :--- | ---: | :--- | :--- |
| `TYPE_MICRO` | `10pt` | Bold / Mono | Role badges, `via` tags, unread counts, timestamps in continuation gutter |
| `TYPE_CAPTION` | `11pt` | Regular / Semibold / Bold | Uppercase section headers (`CHANNELS`, `SETTINGS`), message timestamps, secondary metadata, helper hints |
| `TYPE_UI` | `12pt` | Regular / Semibold / Bold | Buttons, chips, sidebar subtitles, modal descriptions, compact inputs |
| `TYPE_BODY` | `13.5pt` | Regular / Medium | Default message body (`ChatMetrics.body_pt`, user-configurable `11–20pt`), sidebar room names, form labels |
| `TYPE_HEADER` | `14pt` | Bold / Semibold | Pane header titles (`sb_header`, `tl_header`, `members_header`, `thread_header`, view top bars) |
| `TYPE_MODAL_TITLE` | `16pt` | Bold | Unified modal & studio dialog headers (`draw_modal_header`) |
| `TYPE_VIEW_TITLE` | `18pt` | Bold | Full-canvas section titles (Settings, Search, Explore) |
| `TYPE_DISPLAY` | `22pt` | Bold | Login brand title / hero headers |

- **Leading rule (Apple HIG):** Multi-line message prose (3+ lines) defaults to `1.15x`–`1.35x` (configurable `1.0x–1.6x`) and never clips vertically.
- **Icons beside text (Carbon):** Always vertically center-align icons with adjacent text (never baseline-align).

---

## 5. Control Heights, Hit Targets & Modal Tiers

### Control Height Tiers
| Token | Height | Usage |
| :--- | ---: | :--- |
| `CTRL_SM` | `28pt` | Compact buttons, toolbar icons, close `"X"` buttons (`28×28`), segmented pills, inline actions |
| `CTRL_MD` | `32pt` | Default buttons, sidebar room rows (`34–36pt` single-line), standard modal inputs |
| `CTRL_LG` | `40pt` | Primary search/explore inputs, login inputs, hero CTAs, rail bottom buttons (`40×40`) |

- **Desktop hit targets (Apple HIG):** Default interactive buttons are `28–32pt` tall; compact icon buttons stay `≥ 24pt` (with the floating message hover action bar kept at exact `24pt` total height to preserve `0.0pt` continuation-row hover shift).

### Unified Modal Tiers (Viewport-Clamped)
All modals use `modal_card_style` (`R_XL = 16`, `pad: SPACE_24`, `1pt` border, unified `draw_modal_header`) and clamp to `clamp_modal_w(viewport_w, tier_w) = min(tier_w, max(300, viewport_w - 48))`:

| Token | Width | Modals |
| :--- | ---: | :--- |
| `MODAL_SM` | `440pt` | Login, Member Card, Invite, Create Room / Space, Emoji Picker |
| `MODAL_MD` | `540pt` | Quick Switcher, Attach File, Pins, Search modal, Audit Log, Settings modal |
| `MODAL_LG` | `720pt` | Roles & Permissions Studio, Security & Device Studio, Directory modal |

---

## 6. Workspace Architecture, Responsive Layout & Canonical Patterns (`pkg/ui/layout.blood`)

### Structural Chrome Constants (8pt Grid)
- **`RAIL_W = 64pt`** (Spaces + Home + Explore/Search + pinned Verification Shield & machined 6-tooth Settings cog)
- **`SIDEBAR_W = 256pt`** (`SIDEBAR_MIN_W = 192pt` .. `SIDEBAR_MAX_W = 420pt`, default `256pt`; user-resizable via a Discord-style draggable sidebar divider with double-click to reset to `256pt`, and user-collapsible via `ToggleSidebarCollapsed` / `Ctrl+B` or the sidebar-panel icon buttons in both the sidebar header (`sb_collapse_btn`) and timeline header (`hdr_sidebar_btn`), persisted in `UiPrefs`; max 2 hierarchy levels: collapsible sections → room rows; clean profile bar with identity + quick Dark/Light toggle only)
- **`DRAWER_W = 320pt`** (Trailing inspector: mutually exclusive Room Info/Members or Thread panel)
- **`MIN_CONVERSATION_W = 420pt`** (Guaranteed minimum readable timeline width whenever timeline is shown; `clamp_sidebar_width` clamps any custom sidebar width so `timeline_w >= MIN_CONVERSATION_W` always holds)
- **`HEADER_H = 56pt`** (Unified top bar height + `1pt` bottom border across **every** workspace view: Sidebar, Timeline, Members, Threads, Settings, Search, and Explore)
- **`SETTINGS_NAV_W = 208pt`** (`200 + 8×1`; collapses to a top horizontal tab strip below `750pt`)
- **`READABLE_PROSE_MAX_W = 820pt`** (Leading-edge aligned avatars & full-width Discord hover rows, with message paragraph/markdown prose capped at `820pt` so long messages stay scannable on wide/ultrawide displays)

### Responsive Tiers & Hard 3-Pane Ceiling
`Wide ≥ 1064pt` · `Medium 742–1063pt` · `Narrow 485–741pt` · `Compact < 485pt`

Tier breakpoints are always classified using canonical `SIDEBAR_W (256pt)` so dragging the sidebar never triggers abrupt layout-tier flips.

1. **`Wide` (`≥ 1064pt`):** `Rail (64) + Sidebar (192–420, collapsible to 0 via Ctrl+B / header toggle) + Timeline (fluid ≥ 420) + optional Drawer (320)`.
2. **`Medium` (`742–1063pt`) — M3 Supporting Pane + Apple HIG Focus Priority:**
   - When drawer is closed: `Rail (64) + Sidebar (192–420 clamped, collapsible to 0) + Timeline (fluid ≥ 420)`.
   - When drawer opens and `viewport_w ≥ 806pt` (`64 + 420 + 320 + 2`): **auto-collapse (or keep user-collapsed) the room sidebar** so `Rail (64) + Timeline (≥ 420) + Drawer (320)` stay side-by-side — never hiding the active conversation the user is inspecting!
   - Between `742–805pt`: drawer takes the full detail slot cleanly with a Back button (`drawer_replaces_timeline = true`).
3. **`Narrow` (`485–741pt`):** `Rail (64)` + single active pane (Timeline, Sidebar toggle via `"Rooms"`, or Drawer with Back).
4. **`Compact` (`< 485pt`):** Single active pane (Rail hidden only below `64pt`).

### Canonical View Patterns (Ant Design 24-Col Grid + M3)
- **Timeline (`pkg/ui/timeline.blood`):**
  - Zero-shift Discord-style interaction: `0.0pt` vertical & horizontal shift on hover, selection, and jump-to-event flash (`border_w: 0.0` across states, floating `24pt` top-right action pill via `v.stack_at`, hover-only continuation timestamp inside the reserved `40pt` left gutter).
  - Fixed-size `(iw × ih)` placeholders for unloaded inline images (`0.0pt` vertical feed shift), `720px` HiDPI inline thumbnails with off-screen-first GPU eviction, and dedicated on-click `≤ 2048px` full-resolution lightbox texture freed on close.
- **Settings (`pkg/ui/views.blood`):** Instant Effect mode across all 6 sections (Appearance, Messages, Account, Notifications, Encryption, About). `56pt` top bar, `208pt` left nav (collapses to top pill tabs below `750pt`), `max_w: 720pt` content column (`24pt` outer pad), Appearance swatches in a responsive 1/2/3-col grid (`gutter: 16`, no orphan spacers).
- **Explore Public Directory (`pkg/ui/views.blood`):** M3 Feed / Ant Design Card Grid — `56pt` top bar, `max_w: 1152pt` canvas (`24pt` outer pad), responsive **1 → 2 → 3-column** equal-height room cards (`gutter: 16`).
- **Global Search (`pkg/ui/views.blood`):** Clean linear reading column (`56pt` top bar, `max_w: 760pt`, `24pt` outer pad, inline scope chips & transparent encrypted-vs-server stats).
- **Encryption Verification (`pkg/ui/verification.blood`):** 4-stat overview wraps **4-up → 2×2** below `640pt`; 7-symbol SAS emoji comparison uses a **4 + 3 centered two-row grid** below `720pt` so labels never clip.
- **Roles & Permissions Studio (`pkg/ui/modals_studio.blood`):** Submission Effect mode (`Cancel` + `Save Permissions`) inside `MODAL_LG (720pt)`, clamped to viewport width.

---

## 7. Automated Design System Enforcement

Every change to `pkg/ui/` is guarded by:
1. **`ui.lint_layout` (0 findings across the 42-frame theme × view × drawer × breakpoint matrix):** Enforces `ContentOverflow`, `ClipSlice`, `ZeroSizeInteractive`, `TinyHitTarget`, `SiblingOverlap`, `DuplicateSiblingKey`, `TextBelow6pt`, `SquircleClip`, `RedundantOverdraw`, `CanvasOverflow`, and **`LINT_CONCENTRIC_RADIUS`**.
2. **`ui.lint_contrast` (WCAG AA across all 7 palettes):** Verifies `≥ 4.5:1` text contrast and `≥ 3.0:1` UI graphics contrast.
3. **Zero-shift invariants:** Automated regression tests asserting `0.0pt` height/position delta on message hover/selection and inline image loading.
4. **Native Blood formal proofs (`verify.Model` + `verify.breaks`):** Exhaustive state-space proofs for layout invariants, GPU cache anti-thrash/off-screen eviction, send delivery lifecycle, and workspace navigation.
