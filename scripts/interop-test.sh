#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PEER_SCRIPT="$REPO_ROOT/scripts/interop/vodozemac_peer.py"
IMAGE="${SYNAPSE_IMAGE:-docker.io/matrixdotorg/synapse:latest}"
CONTAINER_NAME="plasma-interop-synapse-$$"
PORT="${PLASMA_INTEROP_PORT:-18009}"

ALICE_USER="${PLASMA_INTEROP_ALICE:-plasma_alice}"
ALICE_PASS="${PLASMA_INTEROP_ALICE_PASS:-alice-pass-123}"
PEER_USER="${PLASMA_INTEROP_PEER_LOCALPART:-vodo_bob}"
PEER_PASS="${PLASMA_INTEROP_PEER_PASS:-vodo-pass-123}"

# Deterministic interop test vectors shared with Wave 2B (`pkg/client/interop_live_tests.blood`).
EXPECTED_TEXT="${PLASMA_INTEROP_EXPECTED_TEXT:-Hello vodozemac from Plasma pure-Blood E2EE!}"
EXPECTED_ATTACHMENT_TEXT="${PLASMA_INTEROP_EXPECTED_ATTACHMENT_TEXT:-Plasma v2 AES-256-CTR attachment payload -> vodozemac}"
REPLY_TEXT="${PLASMA_INTEROP_REPLY_TEXT:-Hello Plasma from Element Rust vodozemac!}"
REPLY_ATTACHMENT_TEXT="${PLASMA_INTEROP_REPLY_ATTACHMENT_TEXT:-Vodozemac v2 AES-256-CTR attachment payload -> Plasma}"
PEER_TIMEOUT="${PLASMA_INTEROP_PEER_TIMEOUT:-120}"

# Verified with Python 3.14.10 + uv 0.13.12 (`vodozemac 0.10.0` wheel installs natively).
# Set PLASMA_INTEROP_PYTHON=3.12 if running on a host without a wheel for the default Python.
UV_RUN_ARGS=(--with vodozemac --with requests --with cryptography)
if [[ -n "${PLASMA_INTEROP_PYTHON:-}" ]]; then
    UV_RUN_ARGS=(--python "$PLASMA_INTEROP_PYTHON" "${UV_RUN_ARGS[@]}")
fi

if ! command -v podman >/dev/null 2>&1; then
    echo "error: podman is required to run local Synapse interop tests" >&2
    exit 1
fi
if ! command -v uv >/dev/null 2>&1; then
    echo "error: uv is required to run the vodozemac peer harness" >&2
    exit 1
fi

DATA_DIR="$(mktemp -d /tmp/plasma-interop-synapse-XXXXXX)"
WORK_DIR="$(mktemp -d /tmp/plasma-interop-work-XXXXXX)"
STATE_FILE="$WORK_DIR/vodo_state.json"
RESULT_FILE="$WORK_DIR/vodo_result.json"
BACKUP_FILE="$WORK_DIR/plasma_backup.json"
PEER_LOG="$WORK_DIR/vodo_peer.log"

PEER_PID=""
TEST_FAILED=0

cleanup() {
    local status=$?
    if [[ -n "$PEER_PID" ]] && kill -0 "$PEER_PID" 2>/dev/null; then
        kill "$PEER_PID" 2>/dev/null || true
        wait "$PEER_PID" 2>/dev/null || true
    fi
    if [[ "$TEST_FAILED" -ne 0 || "$status" -ne 0 ]]; then
        if [[ -f "$PEER_LOG" ]]; then
            echo "--- vodozemac_peer.py logs ---" >&2
            cat "$PEER_LOG" >&2 || true
            echo "--- end vodozemac_peer.py logs ---" >&2
        fi
        echo "--- Synapse container logs ---" >&2
        podman logs "$CONTAINER_NAME" 2>&1 | tail -n 120 >&2 || true
        echo "--- end Synapse logs ---" >&2
    fi
    podman rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
    podman unshare rm -rf "$DATA_DIR" 2>/dev/null || rm -rf "$DATA_DIR" 2>/dev/null || true
    rm -rf "$WORK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

echo "Pulling $IMAGE (if not cached)..."
podman pull --quiet "$IMAGE" >/dev/null

echo "Generating Synapse configuration in $DATA_DIR..."
podman run --rm \
    -e SYNAPSE_SERVER_NAME=localhost \
    -e SYNAPSE_REPORT_STATS=no \
    -v "$DATA_DIR:/data:Z" \
    "$IMAGE" generate >/dev/null

# Override defaults for fast, deterministic local testing while keeping default HTTP listener behavior.
podman unshare python3 - "$DATA_DIR/homeserver.yaml" <<'PY'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    content = f.read()

overrides = """
enable_registration: true
enable_registration_without_verification: true
registration_shared_secret: "plasma_dev_secret"
suppress_key_server_warning: true
trusted_key_servers: []
rc_message:
  per_second: 1000
  burst_count: 1000
rc_registration:
  per_second: 1000
  burst_count: 1000
rc_login:
  address:
    per_second: 1000
    burst_count: 1000
  account:
    per_second: 1000
    burst_count: 1000
  failed_attempts:
    per_second: 1000
    burst_count: 1000
rc_joins:
  local:
    per_second: 1000
    burst_count: 1000
  remote:
    per_second: 1000
    burst_count: 1000
rc_invites:
  per_room:
    per_second: 1000
    burst_count: 1000
  per_user:
    per_second: 1000
    burst_count: 1000
  per_issuer:
    per_second: 1000
    burst_count: 1000
"""

override_keys = {
    "enable_registration",
    "enable_registration_without_verification",
    "registration_shared_secret",
    "suppress_key_server_warning",
    "trusted_key_servers",
    "rc_message",
    "rc_registration",
    "rc_login",
    "rc_joins",
    "rc_invites",
}
filtered_lines = []
skip_indented = False
for line in content.splitlines():
    stripped = line.lstrip()
    is_top = line and not line[0].isspace() and not stripped.startswith("#")
    if is_top:
        key = line.split(":", 1)[0].strip()
        skip_indented = key in override_keys
    if not skip_indented:
        filtered_lines.append(line)

with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(filtered_lines).rstrip() + "\n" + overrides)
PY

echo "Starting Synapse on http://127.0.0.1:${PORT}..."
podman run -d --rm \
    --name "$CONTAINER_NAME" \
    -p "127.0.0.1:${PORT}:8008" \
    -v "$DATA_DIR:/data:Z" \
    "$IMAGE" >/dev/null

echo "Waiting for Synapse readiness..."
READY=0
for _ in $(seq 1 90); do
    if curl -sf "http://127.0.0.1:${PORT}/_matrix/client/versions" >/dev/null 2>&1; then
        READY=1
        break
    fi
    sleep 1
done
if [[ "$READY" -ne 1 ]]; then
    echo "error: Synapse did not become ready in time" >&2
    TEST_FAILED=1
    exit 1
fi

echo "Registering interop users ($ALICE_USER, $PEER_USER)..."
podman exec "$CONTAINER_NAME" register_new_matrix_user \
    -u "$ALICE_USER" -p "$ALICE_PASS" --no-admin \
    -c /data/homeserver.yaml http://localhost:8008
podman exec "$CONTAINER_NAME" register_new_matrix_user \
    -u "$PEER_USER" -p "$PEER_PASS" --no-admin \
    -c /data/homeserver.yaml http://localhost:8008

echo "Setting up Element Rust vodozemac peer ($PEER_USER)..."
uv run "${UV_RUN_ARGS[@]}" python3 "$PEER_SCRIPT" setup \
    --homeserver "http://127.0.0.1:${PORT}" \
    --user "$PEER_USER" \
    --password "$PEER_PASS" \
    --state-file "$STATE_FILE"

PEER_USER_ID="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["user_id"])' "$STATE_FILE")"
PEER_DEVICE_ID="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["device_id"])' "$STATE_FILE")"
PEER_CURVE25519="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["curve25519"])' "$STATE_FILE")"
PEER_ED25519="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["ed25519"])' "$STATE_FILE")"
echo "vodozemac peer ready: user=$PEER_USER_ID device=$PEER_DEVICE_ID"

echo "Starting background vodozemac verify-and-reply peer..."
uv run "${UV_RUN_ARGS[@]}" python3 "$PEER_SCRIPT" verify-and-reply \
    --state-file "$STATE_FILE" \
    --expected-sender "@${ALICE_USER}:localhost" \
    --expected-text "$EXPECTED_TEXT" \
    --expected-attachment-text "$EXPECTED_ATTACHMENT_TEXT" \
    --reply-text "$REPLY_TEXT" \
    --reply-attachment-text "$REPLY_ATTACHMENT_TEXT" \
    --result-file "$RESULT_FILE" \
    --backup-file "$BACKUP_FILE" \
    --timeout "$PEER_TIMEOUT" \
    >"$PEER_LOG" 2>&1 &
PEER_PID=$!

echo "Running Plasma <-> vodozemac live E2EE interoperability test..."
BLOOD_STATUS=0
BLOOD_CC="$REPO_ROOT/scripts/wgpu-cc" \
BLOOD_NO_VERDICT_CACHE=1 \
PLASMA_INTEROP_URL="http://127.0.0.1:${PORT}" \
PLASMA_INTEROP_ALICE="$ALICE_USER" \
PLASMA_INTEROP_ALICE_PASS="$ALICE_PASS" \
PLASMA_INTEROP_PEER_USER="$PEER_USER_ID" \
PLASMA_INTEROP_PEER_DEVICE="$PEER_DEVICE_ID" \
PLASMA_INTEROP_PEER_CURVE25519="$PEER_CURVE25519" \
PLASMA_INTEROP_PEER_ED25519="$PEER_ED25519" \
PLASMA_INTEROP_PEER_RESULT="$RESULT_FILE" \
PLASMA_INTEROP_BACKUP_FILE="$BACKUP_FILE" \
PLASMA_INTEROP_EXPECTED_TEXT="$EXPECTED_TEXT" \
PLASMA_INTEROP_EXPECTED_ATTACHMENT_TEXT="$EXPECTED_ATTACHMENT_TEXT" \
PLASMA_INTEROP_REPLY_TEXT="$REPLY_TEXT" \
PLASMA_INTEROP_REPLY_ATTACHMENT_TEXT="$REPLY_ATTACHMENT_TEXT" \
blood test --show-output -k 'vodozemac interop' "$REPO_ROOT/pkg/client/" || BLOOD_STATUS=$?

PEER_STATUS=0
if [[ "$BLOOD_STATUS" -ne 0 ]]; then
    # Give peer a short moment to finish logging any error, then stop it so we don't block on timeout.
    for _ in $(seq 1 10); do
        if ! kill -0 "$PEER_PID" 2>/dev/null; then
            break
        fi
        sleep 0.2
    done
    if kill -0 "$PEER_PID" 2>/dev/null; then
        kill "$PEER_PID" 2>/dev/null || true
    fi
    wait "$PEER_PID" || PEER_STATUS=$?
    PEER_PID=""
    echo "error: Plasma blood test failed (exit $BLOOD_STATUS; peer exit $PEER_STATUS)" >&2
    TEST_FAILED=1
    exit 1
fi

wait "$PEER_PID" || PEER_STATUS=$?
PEER_PID=""

echo "--- vodozemac_peer.py output ---"
cat "$PEER_LOG"
echo "--- end vodozemac_peer.py output ---"

if [[ "$PEER_STATUS" -ne 0 ]]; then
    echo "error: vodozemac_peer.py exited with status $PEER_STATUS" >&2
    TEST_FAILED=1
    exit 1
fi

if [[ ! -f "$RESULT_FILE" ]]; then
    echo "error: vodozemac_peer.py did not produce result file $RESULT_FILE" >&2
    TEST_FAILED=1
    exit 1
fi

if ! python3 -c 'import json, sys; r = json.load(open(sys.argv[1])); assert r.get("ok") is True, r' "$RESULT_FILE"; then
    echo "error: vodozemac_peer.py result did not report ok=true:" >&2
    cat "$RESULT_FILE" >&2
    TEST_FAILED=1
    exit 1
fi

echo "vodozemac result summary:"
cat "$RESULT_FILE"
echo ""
echo "Plasma <-> Element Rust vodozemac E2EE interoperability test PASSED!"
