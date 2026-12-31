#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
IOS_DIR="$ROOT_DIR/ios"
GEN_DIR="$IOS_DIR/Generated"

export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

usage() {
    cat <<'EOF'
Usage: ./scripts/build-ios.sh <command> [options]

Commands:
  sim              Build Blood staticlib + BloodApp.h for iOS Simulator (ios-sim-arm64)
  device           Build Blood staticlib + BloodApp.h for physical iOS devices (ios-arm64)
  xcframework      Build both slices and bundle ios/Generated/PlasmaBlood.xcframework
  run-sim [--demo] Build Simulator app via xcodebuild, boot iOS Simulator, install & launch
  --xcode          Invoked automatically by Xcode's "Build Blood iOS Static Library" build phase

Environment overrides:
  BLOOD_BIN        Path to Blood 0.0.28 binary (default: `blood` on PATH)
  BLOOD_PROFILE    `--dev` or `--release` (default: `--dev` for Debug, `--release` for Release)
  SIM_DEVICE       Simulator device name for `run-sim` (default: first available iPhone)
EOF
}

require_blood() {
    BLOOD_BIN="${BLOOD_BIN:-$(command -v blood || true)}"
    if [ -z "$BLOOD_BIN" ] || [ ! -x "$BLOOD_BIN" ]; then
        echo "error: blood 0.0.28 not found on PATH (set BLOOD_BIN or install to ~/.local/bin/blood)" >&2
        exit 1
    fi
}

require_xcode_sdk() {
    local sdk_name="$1"
    local env_var="$2"
    if [ -n "${!env_var:-}" ] && [ -d "${!env_var}" ]; then
        return 0
    fi
    local sdk_path
    sdk_path="$(xcrun --sdk "$sdk_name" --show-sdk-path 2>/dev/null || true)"
    if [ -z "$sdk_path" ] || [ ! -d "$sdk_path" ]; then
        echo "error: no $sdk_name SDK found. Install Xcode from the App Store, run:" >&2
        echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
        echo "  sudo xcodebuild -license accept" >&2
        echo "  sudo xcodebuild -runFirstLaunch" >&2
        exit 1
    fi
    export "$env_var=$sdk_path"
}

build_slice() {
    local target="$1"
    local platform_dir="$2"
    local profile="${3:---opt}"
    local opt_flag=""
    if [ "$profile" = "--opt" ]; then
        profile="--dev"
        opt_flag="--opt 2"
    fi
    local out_dir="$GEN_DIR/$platform_dir"

    require_blood
    if [ "$target" = "ios-sim-arm64" ]; then
        require_xcode_sdk iphonesimulator BLOOD_IOS_SIMULATOR_SDK
    else
        require_xcode_sdk iphoneos BLOOD_IOS_SDK
    fi

    mkdir -p "$out_dir"
    echo "==> Building plasma.ios ($target, $profile ${opt_flag}) -> $out_dir/libplasma_ios.a"
    (
        cd "$ROOT_DIR"
        "$BLOOD_BIN" build plasma.ios \
            "$profile" \
            $opt_flag \
            --target "$target" \
            --emit staticlib \
            --emit-header "$out_dir/BloodApp.h" \
            -o "$out_dir/libplasma_ios.a"
    )
    ls -lh "$out_dir/libplasma_ios.a" "$out_dir/BloodApp.h"
}

build_xcframework() {
    local profile="${BLOOD_PROFILE:---release}"
    build_slice "ios-sim-arm64" "iphonesimulator" "$profile"
    build_slice "ios-arm64" "iphoneos" "$profile"

    local xcfw="$GEN_DIR/PlasmaBlood.xcframework"
    rm -rf "$xcfw"
    echo "==> Packaging $xcfw"
    xcodebuild -create-xcframework \
        -library "$GEN_DIR/iphonesimulator/libplasma_ios.a" -headers "$GEN_DIR/iphonesimulator" \
        -library "$GEN_DIR/iphoneos/libplasma_ios.a" -headers "$GEN_DIR/iphoneos" \
        -output "$xcfw"
}

run_xcode_phase() {
    local platform="${PLATFORM_NAME:-iphonesimulator}"
    local cfg="${CONFIGURATION:-Debug}"
    local profile="${BLOOD_PROFILE:-}"
    if [ -z "$profile" ]; then
        if [ "$cfg" = "Release" ]; then
            profile="--release"
        else
            profile="--opt"
        fi
    fi

    if [ "$platform" = "iphonesimulator" ]; then
        if [ -n "${SDKROOT:-}" ] && [ -d "$SDKROOT" ]; then
            export BLOOD_IOS_SIMULATOR_SDK="$SDKROOT"
        fi
        build_slice "ios-sim-arm64" "iphonesimulator" "$profile"
    elif [ "$platform" = "iphoneos" ]; then
        if [ -n "${SDKROOT:-}" ] && [ -d "$SDKROOT" ]; then
            export BLOOD_IOS_SDK="$SDKROOT"
        fi
        build_slice "ios-arm64" "iphoneos" "$profile"
    else
        echo "error: unsupported Xcode PLATFORM_NAME='$platform' (expected iphonesimulator or iphoneos)" >&2
        exit 1
    fi
}

run_simulator() {
    local launch_args=()
    if [ "${1:-}" = "--demo" ]; then
        launch_args+=("--demo")
    fi

    build_slice "ios-sim-arm64" "iphonesimulator" "${BLOOD_PROFILE:---opt}"

    local derived="$GEN_DIR/DerivedData"
    local scheme="Plasma"
    if [ "${1:-}" = "--demo" ]; then
        scheme="Plasma (Demo)"
    fi

    echo "==> Building iOS Simulator app ($scheme)"
    xcodebuild \
        -project "$IOS_DIR/Plasma.xcodeproj" \
        -scheme "$scheme" \
        -sdk iphonesimulator \
        -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "$derived" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        build

    local app_path="$derived/Build/Products/Debug-iphonesimulator/Plasma.app"
    if [ ! -d "$app_path" ]; then
        echo "error: built app not found at $app_path" >&2
        exit 1
    fi

    local udid
    udid="$(xcrun simctl list devices booted -j | python3 -c '
import json, sys
data = json.load(sys.stdin)
for runtime, devs in data.get("devices", {}).items():
    for d in devs:
        if d.get("state") == "Booted":
            print(d["udid"])
            sys.exit(0)
' || true)"

    if [ -z "$udid" ]; then
        udid="$(xcrun simctl list devices available -j | python3 -c '
import json, os, sys
want = os.environ.get("SIM_DEVICE", "")
data = json.load(sys.stdin)
fallback = ""
for runtime, devs in sorted(data.get("devices", {}).items(), reverse=True):
    if "iOS" not in runtime:
        continue
    for d in devs:
        if not d.get("isAvailable"):
            continue
        if want and d.get("name") == want:
            print(d["udid"])
            sys.exit(0)
        if not fallback and "iPhone" in d.get("name", ""):
            fallback = d["udid"]
if fallback:
    print(fallback)
')"
        if [ -z "$udid" ]; then
            echo "error: no available iPhone Simulator runtime found in Xcode" >&2
            exit 1
        fi
        echo "==> Booting Simulator $udid"
        xcrun simctl boot "$udid"
        open -a Simulator
    fi

    local bundle_id
    bundle_id="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app_path/Info.plist" 2>/dev/null || echo "dev.plasmahq.ios")"
    echo "==> Installing and launching $bundle_id on Simulator $udid"
    xcrun simctl install "$udid" "$app_path"
    xcrun simctl launch "$udid" "$bundle_id" "${launch_args[@]}"
}

cmd="${1:-}"
case "$cmd" in
    sim)
        build_slice "ios-sim-arm64" "iphonesimulator" "${BLOOD_PROFILE:---opt}"
        ;;
    device)
        build_slice "ios-arm64" "iphoneos" "${BLOOD_PROFILE:---release}"
        ;;
    xcframework)
        build_xcframework
        ;;
    run-sim)
        shift
        run_simulator "${1:-}"
        ;;
    --xcode)
        run_xcode_phase
        ;;
    -h|--help|"")
        usage
        ;;
    *)
        echo "error: unknown command '$cmd'" >&2
        usage
        exit 1
        ;;
esac
