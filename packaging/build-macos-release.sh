#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${PLASMA_VERSION:-0.6.3}"
ARCH="${PLASMA_ARCH:-$(uname -m)}"
DIST_DIR="${PLASMA_DIST_DIR:-$REPO_ROOT/dist}"
SIGN_IDENTITY="${PLASMA_CODESIGN_IDENTITY:--}"
MIN_MACOS="${PLASMA_MIN_MACOS:-15.0}"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: build-macos-release.sh must be run on macOS" >&2
    exit 1
fi

# Validate environment overrides strictly (no path traversal, XML injection, or unsupported arches).
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || [[ "$VERSION" == *".."* ]]; then
    echo "error: invalid PLASMA_VERSION '$VERSION'" >&2
    exit 1
fi
case "$ARCH" in
    arm64|x86_64) ;;
    *)
        echo "error: unsupported PLASMA_ARCH '$ARCH' (expected arm64 or x86_64)" >&2
        exit 1
        ;;
esac
if [[ ! "$MIN_MACOS" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
    echo "error: invalid PLASMA_MIN_MACOS '$MIN_MACOS'" >&2
    exit 1
fi

BUNDLE_NAME="plasma-v${VERSION}-macos-${ARCH}"
ARCHIVE_PATH="$DIST_DIR/${BUNDLE_NAME}.tar.gz"

for tool in blood otool lipo plutil codesign sips iconutil shasum tar gzip; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: required tool '$tool' not found on PATH" >&2
        exit 1
    fi
done

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/plasma-macos-release-XXXXXX")"
cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

BIN_PATH="$STAGE_DIR/plasma"
echo "Building Plasma v${VERSION} (macos-${ARCH}, --release)..."
(
    cd "$REPO_ROOT"
    blood build plasma.main --release -o "$BIN_PATH"
)

# Verify executable architecture, embedded version, and deployment target match packaging metadata.
ACTUAL_ARCH="$(lipo -archs "$BIN_PATH")"
if [[ "$ACTUAL_ARCH" != "$ARCH" ]]; then
    echo "error: built binary arch '$ACTUAL_ARCH' does not match PLASMA_ARCH '$ARCH'" >&2
    exit 1
fi

ACTUAL_VER="$("$BIN_PATH" --version)"
if [[ "$ACTUAL_VER" != "plasma ${VERSION} ("* ]]; then
    echo "error: built binary --version '$ACTUAL_VER' does not match PLASMA_VERSION '${VERSION}'" >&2
    exit 1
fi

BIN_MINOS="$(otool -l "$BIN_PATH" | awk '/LC_BUILD_VERSION/{f=1} f && $1=="minos"{print $2; exit}')"
if [[ -n "$BIN_MINOS" ]]; then
    HIGHEST_MINOS="$(printf '%s\n%s\n' "$MIN_MACOS" "$BIN_MINOS" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
    if [[ "$HIGHEST_MINOS" != "$MIN_MACOS" ]]; then
        echo "error: built binary requires macOS $BIN_MINOS > PLASMA_MIN_MACOS $MIN_MACOS" >&2
        exit 1
    fi
fi

# Verify strictly Apple system framework / /usr/lib linkage (no Homebrew or build-host paths).
LINK_OUT="$(otool -L "$BIN_PATH" | tail -n +2 | awk '{print $1}')"
BAD_LINKS="$(grep -vE '^(/System/Library/|/usr/lib/)' <<< "$LINK_OUT" || true)"
if [[ -n "$BAD_LINKS" ]]; then
    echo "error: non-system dynamic libraries leaked into macOS binary:" >&2
    echo "$BAD_LINKS" >&2
    exit 1
fi

# Generate multi-resolution Plasma.icns from AppIcon.png.
SRC_ICON="$REPO_ROOT/ios/Plasma/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
ICONSET="$STAGE_DIR/Plasma.iconset"
mkdir -p "$ICONSET"
for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$SRC_ICON" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$SRC_ICON" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$STAGE_DIR/Plasma.icns"

# Assemble Plasma.app bundle + CLI symlink + docs.
BUNDLE_DIR="$STAGE_DIR/$BUNDLE_NAME"
APP_DIR="$BUNDLE_DIR/Plasma.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$BUNDLE_DIR/bin"
install -m 0755 "$BIN_PATH" "$APP_DIR/Contents/MacOS/plasma"
install -m 0644 "$STAGE_DIR/Plasma.icns" "$APP_DIR/Contents/Resources/Plasma.icns"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Plasma</string>
  <key>CFBundleExecutable</key>
  <string>plasma</string>
  <key>CFBundleIconFile</key>
  <string>Plasma</string>
  <key>CFBundleIdentifier</key>
  <string>dev.plasmahq.desktop</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Plasma</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>${MIN_MACOS}</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF
plutil -lint "$APP_DIR/Contents/Info.plist" >/dev/null

codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

ln -s "../Plasma.app/Contents/MacOS/plasma" "$BUNDLE_DIR/bin/plasma"
install -m 0644 "$REPO_ROOT/INSTALL.md" "$BUNDLE_DIR/INSTALL.md"
install -m 0644 "$REPO_ROOT/README.md" "$BUNDLE_DIR/README.md"
install -m 0644 "$REPO_ROOT/LICENSE" "$BUNDLE_DIR/LICENSE"
install -m 0644 "$REPO_ROOT/THIRD_PARTY_NOTICES.md" "$BUNDLE_DIR/THIRD_PARTY_NOTICES.md"

(
    cd "$BUNDLE_DIR"
    LC_ALL=C shasum -a 256 \
        INSTALL.md \
        LICENSE \
        README.md \
        THIRD_PARTY_NOTICES.md \
        Plasma.app/Contents/Info.plist \
        Plasma.app/Contents/MacOS/plasma \
        Plasma.app/Contents/Resources/Plasma.icns > SHA256SUMS
    chmod 0644 SHA256SUMS
)

# Normalize timestamps, ownership, and deterministic entry ordering for reproducible archives.
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$REPO_ROOT" log -1 --format=%ct 2>/dev/null || echo 1700000000)}"
TOUCH_STAMP="$(TZ=UTC date -r "$SOURCE_DATE_EPOCH" +%Y%m%d%H%M.%S)"
find "$BUNDLE_DIR" -exec touch -h -t "$TOUCH_STAMP" {} +
FILE_LIST="$STAGE_DIR/tar_files.txt"
(cd "$STAGE_DIR" && find "$BUNDLE_NAME" -print | LC_ALL=C sort) > "$FILE_LIST"

mkdir -p "$DIST_DIR"
echo "Creating archive $ARCHIVE_PATH..."
COPYFILE_DISABLE=1 tar -C "$STAGE_DIR" --no-recursion --no-mac-metadata \
    --uid 0 --gid 0 --uname root --gname wheel \
    -T "$FILE_LIST" -cf - | gzip -n -9 > "$ARCHIVE_PATH"

(
    cd "$DIST_DIR"
    LC_ALL=C shasum -a 256 "${BUNDLE_NAME}.tar.gz" > "SHA256SUMS.macos-${ARCH}"
    chmod 0644 "SHA256SUMS.macos-${ARCH}"
)

echo "macOS release bundle ready: $ARCHIVE_PATH"
cat "$DIST_DIR/SHA256SUMS.macos-${ARCH}"
