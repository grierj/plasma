# Plasma Desktop ↔ Mobile Feature Parity Matrix

*Living tracker for feature parity and intentional platform differences between **Plasma Desktop (`pkg/ui`)** and **Plasma Mobile (`pkg/ui_mobile`, iOS + Android)**.*

**Legend:**
- **Parity (v1)** — Ships in Mobile v1 with full functional equivalence.
- **Mobile-Adapted** — Ships in Mobile v1/v2 with a touch-first UX distinct from Desktop.
- **Mobile-First** — Mobile-specific capability (not applicable or optional on Desktop).
- **Desktop-Only** — Intentionally omitted on Mobile to keep phones fast, focused, and uncluttered.
- **Deferred** — Requires backend/host infrastructure not yet wired end-to-end (kept capability-gated until ready).

---

## 1. Authentication, Accounts & E2EE Security

| Feature | Desktop | Mobile Target | Notes / Intentional Differences |
| --- | --- | --- | --- |
| Homeserver `.well-known` + password/token login | Yes | **Parity (v1)** | Mobile overlays native AutoFill inputs (1Password / Apple Passwords / Android Credential Manager) until `anomalyco/blood#13261`. |
| Demo mode workspace | Yes | **Parity (v1)** | Same rich demo fixture rendered through `pkg/ui_mobile`. |
| Olm v3 / Megolm v1 E2EE & SQLite v2 crypto store | Yes | **Parity (v1)** | 100% shared `plasma.crypto` + `plasma.store`. |
| Cross-signing & SAS 7-emoji / decimal verification | Yes | **Mobile-Adapted (v1)** | Guided full-screen verification flow under **You** (with warning badge & incoming SAS prompt sheet). |
| SSSS Key Backup & Base58 Recovery Key | Yes | **Mobile-Adapted (v1)** | Guided recovery / backup sheet with copy & paste support. |
| Per-message E2EE anomaly warnings & trust shields | Yes | **Parity (v1)** | Shown contextually on unencrypted/blacklisted messages (no verbose composer E2EE footer on phone). |
| OS Keyring / Keychain / Keystore master key | Yes (`libsecret`) | **Parity (v1)** | iOS Keychain (non-iCloud-backed) / Android Keystore. |
| Biometric App Lock (Face ID / Touch ID / BiometricPrompt) | No | **Mobile-First (v2)** | Optional local unlock screen wiping visible chat preview on background. |
| Multi-account switching | Partial | **Deferred** | Currently dropped in `cmd/plasma_ios/bridge.blood`; gate UI until full multi-profile crypto/DB isolation lands. |
| Passkey / OIDC login | No | **Deferred** | Depends on homeserver MSC3861 / OIDC support. |

---

## 2. Navigation, Spaces, Groups & Discovery

| Feature | Desktop | Mobile Target | Notes / Intentional Differences |
| --- | --- | --- | --- |
| **Conversation Views (`dev.plasmahq.views`)** | Left rail Views + View Editor / Add to View | **Parity (v1)** | Unified cross-Space personal Views combining Spaces, channels, DMs, and exclusions; replaces legacy Kozachat Space Channel Groups, Favorite Groups, Personal Collections, and single-list Mobile Pins. Icons support Inherited, Emoji, and Monogram (custom encrypted image uploads deferred until arbitrary-secret SSSS lands). |
| **Space-Recommended Views (`dev.plasmahq.recommended_views`)** | Compact Space sidebar bar + modal | **Parity (v1)** | Optional starter Views published by Space admins; 1-tap adoption copies an independent user-owned View into `dev.plasmahq.views` with separate explicit "Join remaining channels" action (zero auto-joins). |
| Spaces & hierarchical Space trees | Left rail + unified channel sidebar | **Mobile-Adapted (v1)** | Raw Spaces display all joined channels cleanly (no Kozachat group splitting); accessible from `All chats ⌄` Scope Picker sheet & Space Details. |
| Space Home (featured rooms, quick links, welcome) | Full view | **Mobile-Adapted (v1)** | Opened via Space Details button in Space header; read/browse on phone (Space Home authoring stays Desktop-only initially). |
| Quick Switcher (`Ctrl+K`) | Modal | **Mobile-Adapted (v1)** | Replaced by **Search → Messages** (fuzzy joined-room matches shown first, followed by message hits). |
| Public Room Directory (Explore) & Room Knocking | Top-level view | **Mobile-Adapted (v1)** | Lives in **Search → Explore** (explicit directory query mode, keeping global bar to 4 tabs). |
| Room Invites (Accept / Decline) | Sidebar / Home | **Parity (v1)** | Compact collapsible Invites banner at top of `Chats`. |
| Create Room / Create Space / Join by alias | Modals | **Mobile-Adapted (v1)** | Guided `+` sheet & full-screen form from `Chats` header. |
| Multi-pane resizable splitters & collapsible sidebar | Yes | **Desktop-Only** | Replaced by adaptive mobile breakpoints (`<600` single pane, `840+` 2-pane, `1200+` 3-pane on tablets/foldables). |
| Keyboard shortcut customizer (`Ctrl+1..9`, `Ctrl+Tab`, etc.) | Yes | **Desktop-Only** | Not applicable to touch devices (hardware keyboard `Cmd+K` / `Esc` still works unobtrusively on iPad). |

---

## 3. Messaging, Timeline & Rich Media

| Feature | Desktop | Mobile Target | Notes / Intentional Differences |
| --- | --- | --- | --- |
| Markdown chat timeline, replies, edits, redactions, reactions | Yes | **Parity (v1)** | Touch-first `34pt` avatars, `16–17pt` body, amber self-mention row highlight, long-press Bottom Action Sheet + accessible tap menu. |
| Threads (`m.thread`) with isolated drafts | Right drawer | **Mobile-Adapted (v1)** | Full-screen pushed Thread view on phone (`<1200`), 3rd pane on large tablets. |
| Mentions Inbox (`All` / `Just me` / Mark all read / Jump) | Modal | **Mobile-Adapted (v1)** | Dedicated **Mentions** root tab with direct jump to room or thread. |
| Pinned Messages (View, Jump to event, Unpin) | Modal | **Mobile-Adapted (v1)** | Pushed screen from Room Info / header overflow; tap jumps directly to message. |
| Room Search & jump-to-event context loading | Full view / `Ctrl+F` | **Parity (v1)** | Global **Search → Messages** + contextual **Room Info → Search in conversation**. |
| Unread divider, Jump to Latest & read-receipt timing | Yes | **Parity (v1)** | Backed by unified `VisibilityReport` (never marks read before layout or while scrolled up). |
| Draft persistence, optimistic send, failed-send retry/discard | Yes | **Parity (v1)** | Sending dismisses software keyboard cleanly on mobile. |
| Encrypted attachments (Matrix v2) & Image Lightbox | File dialog + Lightbox | **Mobile-Adapted (v1)** | Native `PHPicker` / Android Photo Picker & Document Picker; full-screen pinch-to-zoom lightbox + native Share/Save. |
| Link previews & per-room privacy overrides | Yes | **Parity (v1)** | Shared preview cards & privacy settings. |
| Stickers & Emoji picker | Popover modal | **Mobile-Adapted (v1)** | Bottom sheet (never auto-pops keyboard on open). |
| Inline spellcheck wavy underlines | Yes | **Desktop-Only** | Native iOS/Android OS keyboard autocorrect & spellcheck handle this natively. |
| Hover-only floating message action bars & GIF hover-play | Yes | **Desktop-Only** | Touch devices have no hover; replaced by long-press action sheet + tap-to-play / autoplay setting. |

---

## 4. Structured Room Views & Collaboration

| Feature | Desktop | Mobile Target | Notes / Intentional Differences |
| --- | --- | --- | --- |
| Polls (Create, Vote, Withdraw, End, Results) | Yes | **Parity (v1)** | Inline poll cards in timeline; creation via composer `+` sheet. |
| Forum channels (Post list + threaded replies) | Yes | **Mobile-Adapted (v1)** | Full-width post list pushing into dedicated post + thread view. |
| Gallery / Media channels | Yes | **Mobile-Adapted (v1)** | Responsive 2–3 column photo grid + full-screen viewer. |
| Announcement channels | Yes | **Parity (v1)** | Elevated card timeline with permission-aware composer visibility. |
| Calendar Events & Availability Scheduling | Yes | **Mobile-Adapted (v2)** | Compact Events list, RSVP buttons, compact time-slot picker, and `.ics` export via native Share Sheet. |
| Kanban / Task List channels | Multi-column board | **Mobile-Adapted (v2)** | Status-filtered vertical task list (instead of horizontal multi-column drag board) with tap-to-update status. |

---

## 5. Roles, Permissions & Moderation

| Feature | Desktop | Mobile Target | Notes / Intentional Differences |
| --- | --- | --- | --- |
| Room Info (name, topic, members, role badges, invite, leave) | Right drawer | **Mobile-Adapted (v1)** | Pushed screen from tapping room header; tap member for Member Sheet. |
| Day-to-day moderation (Invite, Kick, Ban, Redact, Knock approve/deny) | Yes | **Parity (v1)** | Permission-checked actions in Member Sheet & Room Info. |
| Mentionable Custom Roles (`@role`) & `@` autocomplete | Roles Studio + Composer popup | **Parity (v1)** | Social role rosters (`dev.plasmahq.role_members`) decoupled from Matrix PLs, hydrated `m.mentions` expansion, Room Info role sheets, and touch-friendly `@` autocomplete on both Mobile & Desktop. |
| Power-levels authoring | Roles Studio | **Desktop-Only (initially)** | Complex Matrix PL matrix editing belongs on desktop; mobile displays role badges & manages mentionable `@role` rosters cleanly. |
| Space-wide Role Templates & multi-room Diff Preview | Roles Studio | **Desktop-Only (initially)** | High-density diff tables are desktop-first workflows. |
| Bulk Group restructuring & advanced Moderation Audit Log | Studio / Modals | **Desktop-Only (initially)** | Read-only basic audit log may be added later; bulk administration stays on desktop. |

---

## 6. Notifications, Appearance & Platform Integration

| Feature | Desktop | Mobile Target | Notes / Intentional Differences |
| --- | --- | --- | --- |
| Themes (`System (Auto)` Obsidian/Alabaster + all 7 presets + desaturation) | Yes | **Parity (v1)** | Live OS Light/Dark auto-switching via `System (Auto)` on iOS, Android, macOS, and Linux. |
| Per-room Push Rules (`All` / `Mentions` / `Muted`), Timed Mute, DND | Yes | **Parity (v1)** | Accessible from Room Info & Room Long-Press Sheet. |
| Active-session local notifications | `notify-send` | **Parity (v1)** | `UNUserNotificationCenter` (iOS) / `NotificationManager` (Android). |
| Background push notifications (app suspended/killed) | N/A | **Mobile-First / Deferred** | Requires Sygnal APNs/FCM pusher registration + E2EE decryption extension. |
| Native Share Sheet (share photos/links *into* and *out of* Plasma) | N/A | **Mobile-First (v2)** | Share Extension (iOS) / `ACTION_SEND` intent (Android). |
| Edge-swipe back (iOS) & Predictive Back gesture (Android) | N/A | **Mobile-First (v2)** | Thin host gesture callbacks driving Blood transition progress/cancel/commit. |
| System Dynamic Type / Android `fontScale` scaling | In-app slider | **Mobile-First (v2)** | Subscribe to OS text scale alongside in-app density preference (`anomalyco/blood#520`). |
| MatrixRTC live audio/video calls | State UI only | **Deferred** | Gate live call controls until native WebRTC + `AVAudioSession` / `AudioManager` media bridge is built. |
| Voice messages (record & audio playback) | UI stub | **Deferred** | Gate until native audio capture/decode pipeline lands. |
| Slop Mode / Alt+Konami Easter egg | Yes | **Desktop-Only** | Intentionally omitted on mobile. |
| Linux XDG `.desktop` installer, `pactl` audio probe, desktop updater | Yes | **Desktop-Only** | App Store / TestFlight / Play Store handle distribution and updates on mobile. |
