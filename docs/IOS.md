# Plasma for iOS

Plasma runs natively on iOS (`17.4+`, iPhone and iPad) by compiling the shared Blood workspace (`plasma.model`, `plasma.crypto`, `plasma.matrix`, `plasma.store`, `plasma.client`, and `plasma.ui`) into an ARM64 static library (`libplasma_ios.a` + `BloodApp.h`) hosted inside a lightweight UIKit + Metal shell.

## Architecture

```text
ios/Plasma/ (UIKit + Metal App)
  ├── AppDelegate / SceneDelegate       UIWindowScene lifecycle + notification permission
  ├── PlasmaViewController              Subclasses BloodViewController; spawns Matrix worker NSThread,
  │                                     native AutoFill UITextField login overlay (1Password / Apple Passwords),
  │                                     PHPicker/UIDocumentPicker, trait dark/light, memory warning
  ├── PlasmaIosHost                     Implements plasma_ios_host_* C hooks (iOS Keychain, bundled CA roots
  │                                     cacert.pem, UNUserNotificationCenter, openURL, Application Support dir)
  ├── vendor/ui/ios/BloodViewController Dedicated 8 MB-stack Blood UI thread, Metal surface, CoreText/UIPasteboard,
  │                                     120Hz ProMotion inertial momentum scrolling (0.998/ms deceleration),
  │                                     VoiceOver, keyboard mirror + Paste/Done bar, 0.45s haptic long-press
  └── vendor/ui/mac/metal_mac.m         Shared Apple Metal GPU renderer + CoreText glyph atlas
              │
              ▼  BloodApp.h + libplasma_ios.a (blood build plasma.ios --emit staticlib --opt 2)
cmd/plasma_ios/ (Blood 0.0.28 + pure-Blood tls.Unaudited + IosTlsRoots)
  ├── lib.blood                         @export blood_ios_open/event/snapshot/close + plasma_ios_run_worker
  ├── bridge.blood                      iOS GPU texture cache (96 MiB / 128-slot cap), notifications, media fetch
  └── host.blood                        shareable extern service IosHost, PlatformBridge, and IosTlsRoots layer
              │
              ▼
pkg/{ui,client,matrix,crypto,store,model}   100% shared Matrix E2EE, SQLite v2, and mobile_mode GPU UI
```

### Mobile UI & Touch Adaptations (Apple HIG + Material 3 Expressive, 100% Blood UI)
- **Dedicated Mobile Shell (`pkg/ui_mobile/` + `pkg/ui_core/` + `pkg/ui_bridge/`)**: On iPhone portrait widths (`< 600pt`), top-level root screens show a persistent 4-tab bottom bar (**Chats**, **Mentions**, **Search**, **You**) with live unread/mention badges and E2EE verification dot. Tablets/foldables (`>= 600pt`) adapt automatically to a side navigation rail and 2-pane/3-pane master-detail layouts. Pushed conversations hide the bottom bar so the timeline and composer claim 100% screen height.
- **Unified Conversation Views (`dev.plasmahq.views` + `dev.plasmahq.recommended_views`)**: Users organize any mix of Spaces, channels, DMs, and channel exclusions into arbitrarily named personal **Views** (synced across Desktop and Mobile via Matrix account data), accessible via the `All chats ⌄` Scope Picker sheet and bounded top-bar shortcut chips. Raw Spaces show all joined channels cleanly with optional 1-tap Space-Recommended Views.
- **Apple HIG Chat Header & Cozy Timeline (`pkg/ui_mobile/conversation.blood`)**: `44×44pt` `<` back button with cross-room unread count badge; tapping the room header opens native Mobile Room Info (including Mentionable `@role` management); `34pt` inline avatars, `16–17pt` body text, hoisted per-frame style tables, and `0.45s` haptic long-press opening a full-width **Bottom Action Sheet** with a 6-emoji quick-react bar.
- **Streamlined Mobile Composer (`pkg/ui_mobile/conversation.blood`)**: Flat top-hairline bar with a circular `+` sheet (**Photo or File**, **Create Poll**, **Schedule Event**), expanding multiline input with touch-friendly `@` autocomplete (`@role` + `@member` + `@room`) and image paste, and circular accent `↑` Send button that cleanly dismisses the software keyboard on send.
- **Inertial Momentum Scrolling & Overscroll (`vendor/ui/ios/BloodViewController.m`)**: Touch velocity tracking drives 120Hz ProMotion `CADisplayLink` momentum coasting using Apple's exact `UIScrollViewDecelerationRateNormal` (`0.998`/ms analytical integral), interruptible catch-to-stop on tap, and Blood `Overscroll.Stretch` rubber-band feedback at scroll boundaries.
- **iOS TLS Root Certificates (`IosTlsRoots`)**: Because Blood's default macOS `std.sys.TlsRoots.Live` calls macOS-only `SecTrustSettingsCopyCertificates` (`ENOSYS` on iOS), `plasma.ios` provides an `IosTlsRoots` layer backed by Apple's curated CA root bundle (`ios/Plasma/cacert.pem`) paired with pure-Blood `tls.Unaudited` (so `libplasma_ios.a` remains a single self-contained static archive for Xcode).
- **iOS Platform Integration**:
  - **1Password / Apple Passwords AutoFill**: Three aligned `UITextField` overlays (`UITextContentTypeURL`, `UITextContentTypeUsername`, `UITextContentTypePassword` + `secureTextEntry`) sit directly over Plasma's Blood login card so iOS AutoFill and native Paste work seamlessly.
  - **Keychain**: 32-byte local E2EE master key stored in iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`); `Application Support/Plasma` is excluded from iCloud backup.
  - **Attachments**: Native `PHPickerViewController` (Photos/Videos) and `UIDocumentPickerViewController` (Files).
  - **Notifications**: Local notifications via `UNUserNotificationCenter` honoring Plasma room push rules.
  - **Memory Pressure**: `UIApplicationDidReceiveMemoryWarningNotification` evicts resident Metal image textures cleanly.

### Blood-Only HIG Compromises (Tracked Upstream in `anomalyco/blood`)
To keep Plasma's UI 100% in Blood rather than rewriting views in SwiftUI/UIKit, the following iOS HIG polish items are intentionally deferred and tracked upstream:
1. **No frosted backdrop blur on floating bars / no iOS Reduced Transparency reporting** — Blood renders crisp solid/elevated surfaces + `1pt` hairlines. Tracked in [`anomalyco/blood#13257`](https://github.com/anomalyco/blood/issues/13257) (related: [`#8753`](https://github.com/anomalyco/blood/issues/8753), [`#8755`](https://github.com/anomalyco/blood/issues/8755), [`#8745`](https://github.com/anomalyco/blood/issues/8745)).
2. **No native `UIContextMenuInteraction` lifted-message blur preview or swipe-right-on-message to reply** — replaced by `0.45s` haptic long-press → Blood iOS Bottom Action Sheet (with quick-react row) and tap-to-reveal inline `Reply / React / More…` bar. Tracked in [`anomalyco/blood#13258`](https://github.com/anomalyco/blood/issues/13258) (related: [`#8432`](https://github.com/anomalyco/blood/issues/8432), [`#8742`](https://github.com/anomalyco/blood/issues/8742)).
3. **No interactive 1:1 downward-drag keyboard dismissal (`keyboardDismissMode = .interactive`)** — keyboard dismisses via the accessory bar's **Done** button or tapping outside the field. Tracked in [`anomalyco/blood#13259`](https://github.com/anomalyco/blood/issues/13259).
4. **No interactive left-edge swipe-back transition animation (`UIScreenEdgePanGestureRecognizer`)** — replaced by the `44×44pt` `<` back button in the chat header. Tracked in [`anomalyco/blood#13260`](https://github.com/anomalyco/blood/issues/13260).
5. **No Dynamic Type system font-size subscription yet** — uses a fixed mobile-optimized scale (`15pt` body, `16–17pt` headers, `12pt` captions) alongside Plasma's in-app density/text-scale preferences. Already tracked upstream in [`anomalyco/blood#520`](https://github.com/anomalyco/blood/issues/520).
6. **Login AutoFill uses 3 lightweight `UITextField` overlays** over Blood's login card solely because iOS AutoFill requires real `UITextInput` views with `UITextContentType` in the view hierarchy. Tracked in [`anomalyco/blood#13261`](https://github.com/anomalyco/blood/issues/13261) (related: [`#4314`](https://github.com/anomalyco/blood/issues/4314), [`#3952`](https://github.com/anomalyco/blood/issues/3952), [`#7532`](https://github.com/anomalyco/blood/issues/7532)).

*(Other iOS platform workarounds already tracked upstream: inertial scroll momentum in [`#519`](https://github.com/anomalyco/blood/issues/519), iOS light/dark reporting in [`#522`](https://github.com/anomalyco/blood/issues/522), iOS paste menu & newlines in [`#3952`](https://github.com/anomalyco/blood/issues/3952), and iOS `TrustStore.system()` TLS roots in [`#7888`](https://github.com/anomalyco/blood/issues/7888).)*

## Prerequisites

1. **macOS (Apple Silicon)** with **Blood `0.0.28`** installed (`blood --version` -> `0.0.28`).
2. **Xcode 16+** installed from the Mac App Store (includes `iPhoneOS.sdk`, `iPhoneSimulator.sdk`, and iOS Simulator):
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   sudo xcodebuild -runFirstLaunch
   ```

## Quick Start

### Option 1: One-command iOS Simulator launch

```bash
# Launch directly into Plasma's built-in interactive Demo workspace on iPhone Simulator
./scripts/build-ios.sh run-sim --demo

# Launch in live Matrix login/sync mode on iPhone Simulator
./scripts/build-ios.sh run-sim
```

### Option 2: Open in Xcode (Simulator or physical iPhone/iPad)

1. Open `ios/Plasma.xcodeproj` in Xcode.
2. Select either the **`Plasma`** (live Matrix) or **`Plasma (Demo)`** scheme.
3. For a physical iPhone/iPad, select your Apple Development Team under **Signing & Capabilities**.
4. Press **Cmd+R** — Xcode's *"Build Blood iOS Static Library"* build phase automatically invokes `scripts/build-ios.sh --xcode` for the selected destination (`ios-sim-arm64` or `ios-arm64`).

### Option 3: Build static libraries only

```bash
./scripts/build-ios.sh sim          # ios/Generated/iphonesimulator/libplasma_ios.a + BloodApp.h
./scripts/build-ios.sh device       # ios/Generated/iphoneos/libplasma_ios.a + BloodApp.h
./scripts/build-ios.sh xcframework  # ios/Generated/PlasmaBlood.xcframework
```

*(If you prefer XcodeGen, `ios/project.yml` is kept in sync with `ios/Plasma.xcodeproj`.)*

## Known Next Steps for App Store / Production iOS
- **Background Push Notifications**: Current notifications fire while the app/worker is active via `UNUserNotificationCenter`. Full background delivery when suspended requires registering an APNs Push Gateway (Sygnal) pusher via `/_matrix/client/v3/pushers/set` plus a `UNNotificationServiceExtension` for E2EE payload decryption.
- **MatrixRTC Audio/Video**: Calls currently manage MatrixRTC room call state; live WebRTC media transport uses a future native `AVAudioSession` / WebRTC bridge.
- **Multiline iOS keyboard proxy (`vendor/ui/ios/BloodViewController.m`, `vendor/ui/ios/surface.blood`)**: Upstream `ui.ios` used a single-line `UITextField` with `UIReturnKeySend` and `flags: 0`, which stripped `\n` and duplicated the Send button on the keyboard. Vendored `ui.ios` now exposes `flags & 4` for multiline fields and uses an invisible `UITextView` with `UIReturnKeyDefault` so Return inserts newlines in composers while single-line fields (Search, View/Role creation) still submit on Return.
- **Single-line run expansion (`cmd/plasma_ios/lib.blood`)**: iOS frames present via `Surface.frame_single_line_with(..., 4096.0, 4096u64, ...)` so Metal paints the exact same wrapped lines computed by Blood's `HostText.wrap` and `ml_next_visual_line`, preventing CoreText URL punctuation breaks (`/`, `?`, `=`) from clipping trailing characters or misaligning the caret in multiline composers.
