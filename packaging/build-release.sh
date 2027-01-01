#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${PLASMA_VERSION:-0.6.2}"
ARCH="${PLASMA_ARCH:-x86_64}"
DIST_DIR="${PLASMA_DIST_DIR:-$REPO_ROOT/dist}"
if [[ -n "${WGPU_NATIVE_PREFIX:-}" ]]; then
    WGPU_PREFIX="$WGPU_NATIVE_PREFIX"
elif [[ -d "$HOME/.local/bgpu-native" ]]; then
    WGPU_PREFIX="$HOME/.local/bgpu-native"
else
    WGPU_PREFIX="$HOME/.local/wgpu-native"
fi
WGPU_A="$WGPU_PREFIX/lib/libwgpu_native.a"
WGPU_SO="$WGPU_PREFIX/lib/libwgpu_native.so"
BUNDLE_NAME="plasma-v${VERSION}-linux-${ARCH}"
ARCHIVE_PATH="$DIST_DIR/${BUNDLE_NAME}.tar.gz"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$REPO_ROOT" log -1 --format=%ct 2>/dev/null || date -u +%s)}"

if ! command -v blood >/dev/null 2>&1; then
    echo "error: blood toolchain not found on PATH" >&2
    exit 1
fi
if ! command -v sha256sum >/dev/null 2>&1; then
    echo "error: sha256sum not found on PATH" >&2
    exit 1
fi
if ! command -v readelf >/dev/null 2>&1; then
    echo "error: readelf not found on PATH" >&2
    exit 1
fi
if [[ ! -x "$REPO_ROOT/scripts/wgpu-cc" ]]; then
    echo "error: expected executable wrapper at $REPO_ROOT/scripts/wgpu-cc" >&2
    exit 1
fi

USE_STATIC=0
case "${WGPU_STATIC:-auto}" in
    1|yes|true)
        [[ -f "$WGPU_A" ]] && USE_STATIC=1
        ;;
    0|no|false)
        USE_STATIC=0
        ;;
    *)
        if [[ -f "$WGPU_A" ]] && { [[ -f "$WGPU_PREFIX/include/webgpu/bgpu_metal.h" ]] || [[ ! -f "$WGPU_SO" ]]; }; then
            USE_STATIC=1
        fi
        ;;
esac

if [[ "$USE_STATIC" == "1" ]]; then
    if [[ ! -f "$WGPU_A" ]]; then
        echo "error: libwgpu_native.a not found at $WGPU_A (set WGPU_NATIVE_PREFIX)" >&2
        exit 1
    fi
else
    if [[ ! -f "$WGPU_SO" ]]; then
        echo "error: libwgpu_native.so not found at $WGPU_SO (set WGPU_NATIVE_PREFIX)" >&2
        exit 1
    fi
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/plasma-release-XXXXXX")"
cleanup() {
    rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

if [[ "$USE_STATIC" == "1" ]]; then
    echo "Building Plasma v${VERSION} (${ARCH}) as a self-contained static bgpu-native binary..."
else
    echo "Building Plasma v${VERSION} (${ARCH}) with portable RUNPATH..."
fi
mkdir -p "$REPO_ROOT/bin" "$DIST_DIR"
(
    cd "$REPO_ROOT"
    WGPU_NATIVE_PREFIX="$WGPU_PREFIX" \
    PLASMA_RELEASE=1 \
    BLOOD_CC="$REPO_ROOT/scripts/wgpu-cc" \
        blood build plasma.main -o "$REPO_ROOT/bin/plasma"
)

NEEDED_OUT="$(readelf -d "$REPO_ROOT/bin/plasma" | grep '(NEEDED)' || true)"
RUNPATH_OUT="$(readelf -d "$REPO_ROOT/bin/plasma" | grep -E 'RUNPATH|RPATH' || true)"
echo "Binary RUNPATH: ${RUNPATH_OUT:-<none>}"
if grep -q '/home/' <<< "$RUNPATH_OUT"; then
    echo "error: build-host /home/ path leaked into bin/plasma RUNPATH: $RUNPATH_OUT" >&2
    exit 1
fi
if [[ "$USE_STATIC" == "1" ]]; then
    if grep -q 'libwgpu_native\.so' <<< "$NEEDED_OUT"; then
        echo "error: expected static bgpu-native link, but bin/plasma still depends on libwgpu_native.so" >&2
        exit 1
    fi
else
    if ! grep -q '\$ORIGIN/\.\./lib' <<< "$RUNPATH_OUT"; then
        echo "error: expected portable \$ORIGIN/../lib RUNPATH in bin/plasma" >&2
        exit 1
    fi
fi

BUNDLE_DIR="$STAGE_DIR/$BUNDLE_NAME"
mkdir -p \
    "$BUNDLE_DIR/bin" \
    "$BUNDLE_DIR/share/applications" \
    "$BUNDLE_DIR/share/icons/hicolor/scalable/apps"

install -m 0755 "$REPO_ROOT/bin/plasma" "$BUNDLE_DIR/bin/plasma"
if [[ "$USE_STATIC" != "1" ]]; then
    mkdir -p "$BUNDLE_DIR/lib"
    install -m 0755 "$WGPU_SO" "$BUNDLE_DIR/lib/libwgpu_native.so"
fi
install -m 0644 "$REPO_ROOT/packaging/linux/plasma.desktop" "$BUNDLE_DIR/share/applications/plasma.desktop"
install -m 0644 "$REPO_ROOT/packaging/linux/plasma.svg" "$BUNDLE_DIR/share/icons/hicolor/scalable/apps/plasma.svg"
install -m 0644 "$REPO_ROOT/INSTALL.md" "$BUNDLE_DIR/INSTALL.md"
install -m 0644 "$REPO_ROOT/README.md" "$BUNDLE_DIR/README.md"
install -m 0644 "$REPO_ROOT/LICENSE" "$BUNDLE_DIR/LICENSE"
install -m 0644 "$REPO_ROOT/THIRD_PARTY_NOTICES.md" "$BUNDLE_DIR/THIRD_PARTY_NOTICES.md"

(
    cd "$BUNDLE_DIR"
    SUM_FILES=(
        INSTALL.md
        LICENSE
        README.md
        THIRD_PARTY_NOTICES.md
        bin/plasma
    )
    if [[ "$USE_STATIC" != "1" ]]; then
        SUM_FILES+=(lib/libwgpu_native.so)
    fi
    SUM_FILES+=(
        share/applications/plasma.desktop
        share/icons/hicolor/scalable/apps/plasma.svg
    )
    LC_ALL=C sha256sum "${SUM_FILES[@]}" > SHA256SUMS
    chmod 0644 SHA256SUMS
)

echo "Creating reproducible archive $ARCHIVE_PATH..."
if tar --version 2>/dev/null | grep -qi "GNU tar"; then
    tar \
        --sort=name \
        --mtime="@${SOURCE_DATE_EPOCH}" \
        --owner=0 \
        --group=0 \
        --numeric-owner \
        -C "$STAGE_DIR" \
        -cf - "$BUNDLE_NAME" \
        | gzip -n -9 > "$ARCHIVE_PATH"
else
    tar -C "$STAGE_DIR" -cf - "$BUNDLE_NAME" | gzip -n -9 > "$ARCHIVE_PATH"
fi

(
    cd "$DIST_DIR"
    LC_ALL=C sha256sum "${BUNDLE_NAME}.tar.gz" > SHA256SUMS
    chmod 0644 SHA256SUMS
)

echo "Release bundle ready: $ARCHIVE_PATH"
cat "$DIST_DIR/SHA256SUMS"
