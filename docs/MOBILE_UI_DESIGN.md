# Plasma Mobile UI Architecture & Design (iOS + Android)

*Co-designed by Gemini Neon + Astra 6.3 · Grounded in Apple HIG (iOS 26) & Google Material Design 3 Expressive · Pure Blood `0.0.28` UI*

## 1. Why a Dedicated Mobile UI

Bolting `s.mobile_mode` onto Plasma's desktop UI (`pkg/ui/`, ~38.7k lines) exposed structural limits beyond simple responsive breakpoints:
- **Duplicate chrome:** Desktop's left Space Rail (Home, Explore, Mentions `@`, Search, Verify, Settings) duplicated every destination in the mobile bottom tab bar.
- **Desktop geometry leakage:** `pkg/ui/layout.blood` and `pkg/ui/timeline.blood` assume multi-pane desktop widths, fixed desktop node ID paths (`plasma_root/workspace/timeline`), hover chrome, and desktop-only `<430pt` hacks (which even break on 430pt iPhone Pro Max screens).
- **Tablet identity mismatch:** An iPad or Android foldable should expand the **mobile** navigation model into multi-pane adaptive layouts—never silently flip back into desktop splitters and keyboard-shortcut chrome.

**Core principle:** Build **one unified Mobile UI in Blood (`pkg/ui_mobile`)** shared across iOS and future Android, cleanly decoupled from Desktop (`pkg/ui`), while sharing Matrix protocol, E2EE, SQLite store, projections, themes, and content cards.

---

## 2. Package & State Architecture

### Target Workspace Split

| Package | Namespace | Responsibility |
| --- | --- | --- |
| `pkg/ui_core` | `plasma.ui_core` | Shared app state (`CoreState`), Matrix domain reducers, `UiAction`, semantic palette/tokens, Markdown/mention/link-preview parsing, Group/Space projections, shared content cards (poll charts, SAS emoji, code blocks, media previews). |
| `pkg/ui` | `plasma.ui` | Desktop renderer (retains existing namespace): Space rail, collapsible sidebar, resizable splitters, right drawers, hover actions, keyboard shortcuts, Permissions Studio. |
| `pkg/ui_mobile` | `plasma.ui_mobile` | Unified Mobile renderer (iOS + Android): `MobileNavState`, `MobileStyle`, `MobileEnvironment`, 4-tab shell, unified Chats list, Scope Picker, touch timeline/composer, bottom sheets, adaptive tablet/foldable layouts. |
| `pkg/ui_bridge` | `plasma.ui_bridge` | Shared action-to-`EngineCmd` mapping, `EngineEvent` application, unified `VisibilityReport` read-receipt/notification policy, and media residency planner (eliminates duplication between `cmd/plasma` and `cmd/plasma_ios`). |
| `cmd/plasma`, `cmd/plasma_ios`, `cmd/plasma_android` | platform hosts | Thin OS runner, GPU surface, worker thread lifecycle, and platform QoL shims only. |

### Route-Driven State (No Overlapping Presentation Flags)

Mobile navigation is owned by a single authoritative `MobileNavState`—never by desktop flags like `workspace_view`, `right_panel`, `show_members`, `compact_show_sidebar`, and `active_thread_root_id`:
- `active_tab: MobileTab` (`.Chats | .Mentions | .Search | .You`)
- `stacks: [Vec<MobileRoute>; 4]` (per-tab back stack; routes carry stable Matrix IDs like `.Conversation { room_id }`, `.Thread { room_id, root_event_id }`, `.RoomInfo { room_id }`, `.Pins { room_id }`, `.SpaceDetails { space_id }`, `.BrowseGroups { space_id }`)
- `chat_scope: ChatScope` (`.AllChats | .Space { space_id, group_id: Option<str> } | .PersonalCollection { id }`)
- `chat_filter: ChatFilter` (`.All | .Unread | .DirectMessages | .Favorites`)
- `active_sheet: Option<MobileSheet>` (Scope Picker, Compose/New Chat, Message Actions, Composer `+`, Emoji Picker, Confirmations)
- `scroll_anchors` & `last_group_by_space` preserved across scope switches and tab switches.

### Unified `VisibilityReport` (Fixes Premature Receipts & Notification Suppression)

Rather than firing `SendReadReceipt` inside `activate_room` (before layout) or guessing visibility from desktop pane widths, both Mobile and Desktop emit a `VisibilityReport` after layout/present:
- `app_foreground: bool`
- `account_id: str`
- `visible_surface: VisibleSurface` (`.ConversationMain | .Thread | .Other`)
- `visible_room_id: Option<str>`
- `presented_scroll_gen: u64`
- `at_bottom: bool`
- `latest_visible_event_id: Option<str>`

**Rule:** Selecting a Space/Group scope, holding a backgrounded room selection, peeking a back gesture, or opening a search hit **never** marks a room read. Automatic read receipts fire only when `app_foreground && visible_surface is .ConversationMain && at_bottom` on a presented frame.

---

## 3. Navigation & Screen Hierarchy (Zero Duplicate Chrome)

### Four Permanent Root Tabs

Each global destination has **exactly one home** (aligned with Apple HIG 3–5 tab guidance and Material 3 Expressive Short Navigation Bar):

| Tab | Contents | Badge Policy |
| --- | --- | --- |
| **Chats** | Unified conversation list, Spaces & Group scopes, favorites, personal collections, invites | Total unread/mention count (coral for mentions, neutral for unreads) |
| **Mentions** | All mentions, *Just me* filter, unread filter, Mark all read, direct event/thread jumps | Unread mention count |
| **Search** | Segmented **Messages** (fuzzy joined-room quick jump first, then message hits) + **Explore** (explicit public room directory) | None |
| **You** | Profile, presence, cross-signing/device verification, key backup & recovery, appearance (`System (Auto)`), notifications, privacy & settings | Amber attention dot if device unverified or incoming SAS request |

**Removed completely on Mobile:**
- No left Space Rail.
- No `"Jump to room..."` input box at the top of `Chats` (reclaims ~48pt above the fold; `Search → Messages` provides fuzzy room lookup, and the Scope Picker adds a filter box automatically if a user has >6 scopes).
- No duplicate profile footer or standalone Explore/Verify/Settings buttons outside `You` / `Search`.
- Switching tabs **never** auto-opens the software keyboard.

### Unified `Chats` Screen (390–430pt Phone Layout)

1. **Header (`52pt` iOS / `56dp` Android):** Tappable scope title (`All chats ⌄` or `Plasma HQ ⌄`) + trailing `+` New Chat / Join button (and Space Info button when scoped to a Space).
2. **One Horizontally Scrollable Contextual Chip Row (never two rows):**

| Current Scope | Header | Single Chip Row (Mutually Exclusive) |
| --- | --- | --- |
| **Global** | `All chats ⌄` | **All** · Unread · DMs · Favorites · *[up to 3 pinned/joined Space or Favorite Group chips]* |
| **Space** | `Plasma HQ ⌄` | `← All chats` · **Home** · Engineering · Design · Community · `More` |
| **Favorite Group** | `Engineering ⌄` | `← All chats` · Home · **Engineering** · Design · `More` |

*Anti-clutter rules for Space shortcuts:*
- Auto-surface up to **3** joined Spaces for small accounts; for larger accounts, surface only explicitly pinned Spaces / Favorite Groups in stable order (never re-sorting chips on incoming messages).
- Selecting a Space or Group **never** drops you into an arbitrary room—it stays on the list and restores the last active Group for that Space.
- Tapping the header (`All chats ⌄` / `Plasma HQ ⌄`) always opens the **Scope Picker Bottom Sheet**: *All chats*, *Favorite Groups* (saved order), *Personal Collections*, *Joined Spaces* (with unread indicators), *Browse / Create Space* (plus local filter input when >6 scopes exist).

3. **Full-Width Conversation List (`≥72pt/dp` rows):**
   - Avatar + trust/encryption indicator, room/DM title, relative timestamp, draft or last-message preview, unread/mention badge, optional muted/Space attribution pill.
   - Default global order: recent activity across joined DMs and channels (deduplicated by `room_id`), with Invites surfaced in a compact collapsible banner at top.
   - Inside a Space/Group scope: collapsible category sections + explicit entry to browse unfollowed/hidden Groups (`More`).

### Pushed Screens vs. Bottom Sheets

- **Full-screen push (hides bottom tab bar on `<600pt` phones):** Conversation timeline, Thread view, Room Info & Members, Pinned Messages, Polls list, Room Search, Forum Post detail, Media Gallery / Lightbox, Events / Task details, Settings sub-pages, Guided SAS Verification / Recovery.
- **Modal bottom sheets (scrim + drag handle, `24pt` iOS / `28dp` Android top radius):** Scope Picker, New Chat / Create Room menu, Message Long-Press Action Sheet (6-emoji quick-react bar + labeled actions), Composer `+` Attachment / Poll / Event / Task sheet, Emoji Picker, Room Quick Actions, Destructive Confirmations.
- **Tab stack memory:** Each of the 4 tabs keeps its own back stack. Back from a search result returns to the search query & scroll position; back from a thread returns to its room; back from a room returns to the exact originating Chats scope & scroll offset.

### Conversation & Composer Design

- **Header:** Back affordance (`<` + unread count pill on iOS; `←` arrow on Android), tappable avatar + room title + E2EE/trust indicator (opens Room Info), single overflow (`⋯`) or Pins button.
- **Timeline:** Grouped messages, `34pt` avatars, `16pt`/`16dp` outer margins (or `12pt` on compact `<390pt` phones), clear amber highlight + inline `@Mention` pills on self-mentions, contextual E2EE anomaly shields only (no redundant lock spam).
- **Composer:** Circular `+` button (permission-filtered attachment/poll/event/task sheet) + expanding multiline pill input + circular accent Send button (`↑`). Reply/edit/attachment/link-preview context strips anchor cleanly directly above the input.
- **Keyboard discipline:** No navigation transition, tab switch, back action, or message send ever summons the keyboard without an explicit tap inside an input box (enforced by formal `verify` proof).

---

## 4. Unified iOS + Android Expression (`MobileStyle` & `MobileEnvironment`)

~95% of `pkg/ui_mobile` is identical between iOS and Android. Platform-native feel comes from two small structs:

### `MobileStyle` (Static Platform Conventions)

| Token | iOS (Apple HIG) | Android (Material 3 Expressive) |
| --- | --- | --- |
| Minimum touch target | `44pt` | `48dp` |
| Body text base | `17pt` (compact option `15pt`) | `16sp` |
| Secondary / meta text | `13pt` | `14sp` |
| Conversation row height | `≥ 72pt` | `≥ 72dp` |
| Top app bar | `52pt`, centered title | `56dp`, start-aligned title |
| Back affordance | `<` chevron + optional unread pill | `←` directional arrow |
| Bottom navigation bar | `56pt` + bottom safe inset | `64dp` + bottom safe inset |
| Active tab indicator | Accent tint + filled icon | `56×32dp` tonal pill + filled icon |
| Bottom sheet top radius | `24pt` | `28dp` |
| Press feedback | Subtle tint + micro-scale | Tonal state layer |
| Navigation transition | Horizontal slide push | Predictive-back-compatible slide/fade |
| Haptics | Selection / light impact | Semantic Android `HapticFeedbackConstants` |

*Visual surfaces:* Use crisp solid elevated surfaces and `1pt` hairlines across both platforms (respecting `System (Auto)` Obsidian Dark / Alabaster Light) rather than simulating Liquid Glass blurs until Blood's `ui` package supports native backdrop effects (`anomalyco/blood#13257`).

### `MobileEnvironment` (Dynamic Runtime Signals)

- `safe_insets: Insets` (all 4 edges—top, bottom, left, right—for edge-to-edge drawing; bottom collapses to `0` when keyboard is open so occlusion is accounted for exactly once)
- `viewport_w: f32`, `viewport_h: f32`, `hinge_rect: Option<Rect>`
- `system_is_dark: bool`, `text_scale: f32`, `reduced_motion: bool`
- `back_gesture_progress: f32` (0.0–1.0 interactive swipe/predictive-back progress)

### Adaptive Window Breakpoints (Phones, Foldables, Tablets)

| Available Logical Width | Layout |
| --- | --- |
| `< 600` (Phone portrait) | Single pane + 4-tab bottom bar (hidden inside conversations/full-screen pushes) |
| `600 – 839` (Large phone landscape / small foldable) | Compact 4-item navigation rail + single detail pane with readable max prose width |
| `840 – 1199` (iPad / Android tablet / unfolded) | 4-item navigation rail + Chats list + active Conversation side-by-side |
| `≥ 1200` (Large iPad Pro / DeX) | Optional 3rd pane for Thread or Room Info when minimum pane widths fit |

---

## 5. Blood-First Boundary & Small Native QoL Shims

All screens, layout, navigation state, theme rendering, and accessibility trees stay **100% in Blood**. Thin native shims (iOS UIKit/Metal, Android View/Vulkan) are strictly budgeted for OS capabilities that yield major mobile QoL wins:

| Capability | Blood (`pkg/ui_mobile` + `ui_core`) | Thin Native Host Shim (iOS / Android) |
| --- | --- | --- |
| **Rendering & Layout** | 100% of screens, lists, sheets, cards, animations | Surface, Metal/Vulkan GPU upload, font rasterizer, memory warning |
| **Navigation & Gestures** | Route stack, interactive transition state, cancel/commit | Edge-swipe pan (iOS) / `OnBackAnimationCallback` predictive back (Android) |
| **Text Input & AutoFill** | Drafts, selection, mentions, slash commands, send | Multiline hidden IME (`UITextView` / Android `InputConnection`), compact Paste/Done bar, iOS/Android Password AutoFill overlays (until `anomalyco/blood#13261`) |
| **Media & Sharing** | Encryption (Matrix v2), upload/download, bounded GPU cache | `PHPicker` / Android Photo Picker, document picker, native Share Sheet (export/share to Plasma) |
| **Device Security** | Session lock state, cross-signing, SAS, SSSS recovery | iOS Keychain / Android Keystore + Face ID / Touch ID / `BiometricPrompt` |
| **Haptics & System Signals** | When to trigger semantic haptics; safe-inset & theme math | `UIImpactFeedbackGenerator` / Android haptics, safe-area insets, Dark/Light trait, Dynamic Type / fontScale, reduced motion |
| **Push Notifications** | Push rules, room mute, deep-link routing | APNs (`UNNotificationServiceExtension`) / FCM push registration & delivery |

### Priority Native QoL Improvements (Ordered)
1. **Multiline native IME** (`UITextView` on iOS, `InputConnection` on Android) + full 4-edge safe insets + system text scale reporting.
2. **Interactive Back Gesture callbacks** (progress / commit / cancel) for iOS edge-swipe and Android predictive back.
3. **Native Share Sheet, semantic haptics, and Biometric App Lock.**
4. **Background Push** (Sygnal APNs/FCM + E2EE decryption extension).
5. **Android Surface Validation** (verify upstream Blood `ui.android` rendering/IME/accessibility readiness before starting `cmd/plasma_android`; log any gaps in `docs/BLOOD_FINDINGS.md`).

---

## 6. Formal Verification Plan (`verify.Model` + `verify.Sut` + `verify.breaks`)

Per `AGENTS.md` Rule #3, every mobile state-machine invariant will be proved exhaustively against the production mobile reducer:

1. **Navigation Stack Model:** Exactly one root tab active; committed Back pops one layer (sheet → pushed route → Chats root); cancelled back gesture leaves state unchanged; per-tab stack isolation.
2. **Scope Switching Model:** Space/Group selection never opens an arbitrary room; deleted/archived scopes fall back cleanly to `All chats`; last Group per Space is preserved.
3. **Keyboard Focus Model:** Navigation, tab switches, back actions, snapshot refreshes, resizes, and sending messages **never** request keyboard focus without explicit input intent.
4. **Read-Receipt & Visibility Model:** Automatic receipts require `app_foreground && ConversationMain && at_bottom` on a presented frame; deduplicated per account & room; scope switches/search peeks never clear unreads prematurely.
5. **Draft & Attachment Isolation Model:** Room drafts, thread drafts, edit states, and staged attachments never leak across rooms, failed sends, or async picker callbacks.
6. **Deep-Link & Jump Model:** Mention, Search, and Notification jumps preserve return origin, reject stale `EventContextResult`, and verify active account/session identity.
7. **Security & Lifecycle Model:** Logout, account switch, or biometric lock immediately wipes sensitive UI state (recovery keys, SAS, drafts, active sheets) and invalidates in-flight callbacks.
8. **Adaptive Breakpoint Model:** Rotation, iPad split-view, and foldable transitions preserve active route, draft, and scroll anchors with zero duplicate navigation controls.

---

## 7. Phased Rollout Plan (Fastest Path to iPhone, Zero Desktop Risk)

| Phase | Scope | Deliverable |
| --- | --- | --- |
| **Phase 1: New Mobile Shell First** | Create `pkg/ui_mobile` (`MobileNavState`, `MobileStyle`, `MobileEnvironment`, 4-tab bar, unified `Chats` list, Scope Picker, single contextual chip row, `VisibilityReport`). Wire into `cmd/plasma_ios` via a thin temporary adapter reusing existing conversation/thread/settings/login renderers (`View.scope` / `Cmds.scope`). | Ship the clean 4-tab, zero-duplication Mobile UI directly to iPhone while Desktop `pkg/ui` stays **100% untouched**. |
| **Phase 2: Native-Feel Mobile Screens** | Replace adapted desktop timeline, composer, thread, Room Info, Search/Explore, Mentions, and You/Settings views inside `pkg/ui_mobile` with dedicated mobile views (eliminates `<430pt` width hacks & desktop node-ID path coupling; tests `390pt` and `430pt` explicitly). | Full mobile-native UX across every core flow + multiline IME & edge-swipe back. |
| **Phase 3: Extract `ui_core` & `ui_bridge`, Clean Desktop** | Extract shared state/reducers/content cards into `pkg/ui_core` and bridge/visibility/media logic into `pkg/ui_bridge` in vertical slices; delete all legacy `s.mobile_mode` branches from desktop `pkg/ui/`. | Zero code duplication, cleaner Desktop codebase, full `verify` formal proof suite green + before/after frame/memory benchmarks. |
| **Phase 4: Android Bring-Up** | Validate upstream Blood `ui.android`, build minimal `cmd/plasma_android` host (Keystore, Photo Picker, predictive back, FCM) reusing `pkg/ui_mobile` with `MobileStyle.android()`. | Unified iOS + Android Plasma Mobile from one Blood UI codebase. |
