# Installing Plasma (`v0.5.4`)

> **Runbook for AI coding agents & humans.**
> This file is structured as a deterministic, step-by-step installation guide so an AI agent (Claude Code, Codex, Antigravity, Gemini CLI, Cursor, etc.) can safely install Plasma onto a local machine with minimal guesswork.

## Agent Safety & Confirmation Rules

Follow these rules before running commands:

1. **Default to user-local installation under `$HOME/.local`** — no `sudo` required.
2. **Always ask the user before:**
   - Running `sudo` to install missing system packages.
   - Installing system-wide under `/usr/local` or `/usr`.
   - Modifying shell startup files (`~/.bashrc`, `~/.zshrc`, `~/.config/fish/config.fish`).
3. **Verify checksums** (`sha256sum -c SHA256SUMS`) before executing any downloaded archive or binary.
4. **Clean up temporary directories** created during download or extraction.
5. **Run every verification check in Step 4** before telling the user installation succeeded.

---

## Step 1 — Host Preflight Checks

Run this probe to determine OS, architecture, `glibc` version, display server, and Vulkan availability:

```bash
uname -s -m
ldd --version | head -n 1
echo "WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-<unset>} DISPLAY=${DISPLAY:-<unset>}"
ls /usr/share/vulkan/icd.d/ /etc/vulkan/icd.d/ 2>/dev/null || echo "NO_VULKAN_ICD_FOUND"
command -v curl tar sha256sum gh blood clang || true
```

### Choose the Install Path

| Host Check Result | Path to Follow |
| --- | --- |
| Linux `x86_64` with **glibc >= 2.38** (Arch/Omarchy, Ubuntu 24.04+, Debian 13+, Fedora 39+, openSUSE Tumbleweed) | **Path A — Prebuilt GitHub Release** (~15 seconds, self-contained single binary with statically linked `bgpu-native`) |
| Linux `x86_64` with glibc < 2.38, Linux `aarch64`, macOS, or user asked to build from source | **Path B — Build from Source** (Blood `0.0.28` + `bgpu-native` `v0.1.5` or `wgpu-native` v29) |

*(Note: `v0.5.4` prebuilt binaries are published for Linux `x86_64` only.)*

---

## Step 2A — Path A: Install Prebuilt Release (`v0.5.4` Linux `x86_64`)

### 1. Download & verify checksums

```bash
set -euo pipefail
VERSION="v0.5.4"
ARCHIVE="plasma-${VERSION}-linux-x86_64.tar.gz"
BASE_URL="https://github.com/grierj/plasma/releases/download/${VERSION}"
TMPDIR_PLASMA="$(mktemp -d /tmp/plasma-install-XXXXXX)"
trap 'rm -rf "$TMPDIR_PLASMA"' EXIT

cd "$TMPDIR_PLASMA"
if command -v gh >/dev/null 2>&1; then
    gh release download "$VERSION" --repo grierj/plasma --pattern "$ARCHIVE" --pattern "SHA256SUMS"
else
    curl -fsSLO "${BASE_URL}/${ARCHIVE}"
    curl -fsSLO "${BASE_URL}/SHA256SUMS"
fi

# Verify archive checksum (exit non-zero if tampered or truncated)
sha256sum -c SHA256SUMS
```

*(To install a newer release later, substitute the latest tag from `https://github.com/grierj/plasma/releases/latest`.)*

### 2. Extract & verify inner file checksums

```bash
tar -xzf "$ARCHIVE"
BUNDLE_DIR="$TMPDIR_PLASMA/plasma-${VERSION}-linux-x86_64"
(cd "$BUNDLE_DIR" && sha256sum -c SHA256SUMS)
```

### 3. Install into `$HOME/.local` (no `sudo` required)

Prebuilt Linux releases statically link `bgpu-native`, so `bin/plasma` is a self-contained single binary with no `libwgpu_native.so` sidecar required.

```bash
mkdir -p \
    "$HOME/.local/bin" \
    "$HOME/.local/share/icons/hicolor/scalable/apps" \
    "$HOME/.local/share/doc/plasma"

install -m 0755 "$BUNDLE_DIR/bin/plasma" "$HOME/.local/bin/plasma"
if [ -f "$BUNDLE_DIR/lib/libwgpu_native.so" ]; then
    mkdir -p "$HOME/.local/lib"
    install -m 0755 "$BUNDLE_DIR/lib/libwgpu_native.so" "$HOME/.local/lib/libwgpu_native.so"
fi
install -m 0644 "$BUNDLE_DIR/share/icons/hicolor/scalable/apps/plasma.svg" \
    "$HOME/.local/share/icons/hicolor/scalable/apps/plasma.svg"
install -m 0644 "$BUNDLE_DIR/README.md" "$BUNDLE_DIR/LICENSE" "$BUNDLE_DIR/THIRD_PARTY_NOTICES.md" \
    "$HOME/.local/share/doc/plasma/"

# Install XDG desktop entry (~/.local/share/applications/plasma.desktop)
# Optional: append --autostart to launch Plasma on login.
"$HOME/.local/bin/plasma" --install-desktop
```

### 4. Ensure `$HOME/.local/bin` is on `PATH`

Check:

```bash
case ":$PATH:" in
    *":$HOME/.local/bin:"*) echo "OK: ~/.local/bin is on PATH" ;;
    *) echo "MISSING: add \$HOME/.local/bin to PATH" ;;
esac
```

If missing, ask the user before appending to their shell config:
- **bash / zsh:** `export PATH="$HOME/.local/bin:$PATH"` in `~/.bashrc` or `~/.zshrc`
- **fish:** `fish_add_path ~/.local/bin`

Proceed to **Step 3** (check shared libs) and **Step 4** (verify).

---

## Step 2B — Path B: Build from Source

Use this path on older glibc, non-`x86_64` Linux, or when building from source is preferred.

### 1. Ensure build prerequisites are present

- **Blood toolchain `0.0.28`** (`blood --version` should report `0.0.28`). Install or update following the official Blood toolchain instructions if missing.
- **C compiler:** `clang` (`command -v clang`).
- **`bgpu-native` `v0.1.5`** (pure-Blood WebGPU/Vulkan library, statically linked by `scripts/wgpu-cc`) installed under `$HOME/.local/bgpu-native` (or export `WGPU_NATIVE_PREFIX` to a custom `bgpu-native` or `wgpu-native` v29 prefix):

```bash
# Linux x86_64 — statically linked into bin/plasma (no runtime libwgpu_native.so needed)
mkdir -p "$HOME/.local/bgpu-native"
curl -fsSL "https://github.com/Joseluk/bgpu/releases/download/bgpu-native-v0.1.5/bgpu-native-linux-x86_64.zip" \
    -o /tmp/bgpu-native.zip
unzip -qo /tmp/bgpu-native.zip -d "$HOME/.local/bgpu-native"
rm -f /tmp/bgpu-native.zip
```

*(Building against `gfx-rs/wgpu-native` v29 under `$HOME/.local/wgpu-native` or a custom `WGPU_NATIVE_PREFIX` also remains supported; `scripts/wgpu-cc` falls back to dynamic linking automatically.)*

### 2. Clone, build, and install

```bash
git clone https://github.com/grierj/plasma.git
cd plasma
git checkout v0.5.4

PLASMA_RELEASE=1 BLOOD_CC="$PWD/scripts/wgpu-cc" blood build plasma.main -o bin/plasma

mkdir -p \
    "$HOME/.local/bin" \
    "$HOME/.local/share/icons/hicolor/scalable/apps"

install -m 0755 bin/plasma "$HOME/.local/bin/plasma"
install -m 0644 packaging/linux/plasma.svg \
    "$HOME/.local/share/icons/hicolor/scalable/apps/plasma.svg"
"$HOME/.local/bin/plasma" --install-desktop
```

*(If you built dynamically against `wgpu-native` instead of static `bgpu-native`, also copy `${WGPU_NATIVE_PREFIX:-$HOME/.local/wgpu-native}/lib/libwgpu_native.so` to `$HOME/.local/lib/libwgpu_native.so`.)*

*(Optional: Arch Linux users can inspect [`packaging/linux/PKGBUILD`](packaging/linux/PKGBUILD) as a template for `makepkg`.)*

---

## Step 3 — Runtime System Dependencies

Check linked libraries first:

```bash
ldd "$HOME/.local/bin/plasma"
```

If **every** line resolves (no `not found`), skip installing system packages!

If any library is missing or optional desktop features are absent, **ask the user before running `sudo`** and use the matching distro command:

### Required Runtime Libraries
`wayland-client`, `xkbcommon`, `xcb` / `xcb-randr`, `harfbuzz`, `fontconfig`, `freetype`, and a Vulkan loader + GPU ICD driver.

### Optional Desktop Integration Tools
- `libsecret` (`secret-tool`) — OS keyring encryption for local crypto keys at rest
- `libnotify` (`notify-send`) — desktop message notifications
- `pipewire-pulse` (`pactl`) — audio device discovery
- `xdg-utils` (`xdg-open`) — opening external links

| Distro | Install Command (ask user before running `sudo`) |
| --- | --- |
| **Arch / Omarchy** | `sudo pacman -S --needed wayland libxkbcommon libxcb harfbuzz fontconfig freetype2 vulkan-icd-loader libsecret libnotify pipewire-pulse xdg-utils` |
| **Ubuntu / Debian** | `sudo apt-get update && sudo apt-get install -y libwayland-client0 libxkbcommon0 libxcb1 libxcb-randr0 libharfbuzz0b libfontconfig1 libfreetype6 libvulkan1 libsecret-tools libnotify-bin pulseaudio-utils xdg-utils` |
| **Fedora** | `sudo dnf install -y wayland-libs libxkbcommon libxcb harfbuzz fontconfig freetype vulkan-loader libsecret libnotify pulseaudio-utils xdg-utils` |
| **openSUSE** | `sudo zypper install -y libwayland-client0 libxkbcommon0 libxcb1 libxcb-randr0 libharfbuzz0 libfontconfig1 libfreetype6 libvulkan1 libsecret-tools libnotify-tools pulseaudio-utils xdg-utils` |

*(You also need a Vulkan GPU driver for your hardware, e.g., `mesa` / `vulkan-radeon` / `vulkan-intel` / `nvidia-utils` on Arch, or `mesa-vulkan-drivers` on Debian/Ubuntu/Fedora.)*

---

## Step 4 — Mandatory Post-Install Verification Checklist

Run **all 4 checks** and report their output to the user:

```bash
# 1. Confirm binary executes and reports v0.5.4
"$HOME/.local/bin/plasma" --version
# Expected: plasma 0.5.4 (blood 0.0.28)

# 2. Confirm zero missing shared libraries
! ldd "$HOME/.local/bin/plasma" | grep "not found"
# Expected: exit 0 (no "not found" lines; static bgpu-native releases need no libwgpu_native.so)

# 3. Confirm redacted diagnostics run cleanly
"$HOME/.local/bin/plasma" --diagnostics
# Expected: exit 0, telemetry-free summary showing keyring_backend and ~/.local/share/plasma

# 4. Confirm real Vulkan rendering works offscreen
"$HOME/.local/bin/plasma" --headless-render /tmp/plasma-install-check.png --demo \
    && test -s /tmp/plasma-install-check.png \
    && rm -f /tmp/plasma-install-check.png \
    && echo "VULKAN_RENDER_OK"
```

After verification, tell the user they can launch Plasma with:

```bash
plasma --demo                          # Try the built-in demo workspace
plasma --homeserver https://matrix.org # Connect to a live Matrix homeserver
```

*(Note: Remind the user of the Security Notice in `README.md` — Plasma's pure-Blood E2EE stack is experimental and unaudited.)*

---

## Step 5 — Troubleshooting & Uninstall

### Common Issues

| Symptom | Cause & Fix |
| --- | --- |
| `GLIBC_2.38 not found` | Host OS has glibc < 2.38. Switch to **Path B — Build from Source**. |
| `libwgpu_native.so: cannot open shared object file` | Only applies to dynamic `wgpu-native` builds: keep `bin/plasma` and `lib/libwgpu_native.so` under the same prefix (`~/.local`), or rebuild statically with `bgpu-native`. |
| `failed to open headless Vulkan window` | Missing Vulkan ICD loader or GPU driver. Check `/usr/share/vulkan/icd.d/` and install `mesa-vulkan-drivers` (or `vulkan-radeon` / `vulkan-intel` / `nvidia-utils`). |
| `keyring_backend: none` in `--diagnostics` | No unlocked Secret Service daemon (e.g., headless SSH). Install `libsecret` / `gnome-keyring` or pass a 64-char hex key via `PLASMA_KEYRING_KEY_HEX`. |
| `plasma: command not found` | `$HOME/.local/bin` is not in `PATH` yet. Add it to your shell rc or invoke `~/.local/bin/plasma`. |

### Clean Uninstall

```bash
rm -f \
    "$HOME/.local/bin/plasma" \
    "$HOME/.local/lib/libwgpu_native.so" \
    "$HOME/.local/share/applications/plasma.desktop" \
    "$HOME/.config/autostart/plasma.desktop" \
    "$HOME/.local/share/icons/hicolor/scalable/apps/plasma.svg"
rm -rf "$HOME/.local/share/doc/plasma"

# Optional — deletes your local Matrix session, keys, and SQLite cache:
# rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/plasma"
```
