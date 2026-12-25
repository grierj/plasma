#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${SYNAPSE_IMAGE:-docker.io/matrixdotorg/synapse:latest}"
CONTAINER_NAME="plasma-synapse-test-$$"
PORT="${PLASMA_SYNAPSE_PORT:-18008}"
ALICE_USER="${PLASMA_SYNAPSE_ALICE:-alice}"
ALICE_PASS="${PLASMA_SYNAPSE_ALICE_PASS:-alice-pass-123}"
BOB_USER="${PLASMA_SYNAPSE_BOB:-bob}"
BOB_PASS="${PLASMA_SYNAPSE_BOB_PASS:-bob-pass-123}"

if ! command -v podman >/dev/null 2>&1; then
    echo "error: podman is required to run local Synapse tests" >&2
    exit 1
fi

DATA_DIR="$(mktemp -d /tmp/plasma-synapse-XXXXXX)"
TEST_FAILED=0

cleanup() {
    local status=$?
    if [[ "$TEST_FAILED" -ne 0 || "$status" -ne 0 ]]; then
        echo "--- Synapse container logs ---" >&2
        podman logs "$CONTAINER_NAME" 2>&1 | tail -n 120 >&2 || true
        echo "--- end Synapse logs ---" >&2
    fi
    podman rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
    podman unshare rm -rf "$DATA_DIR" 2>/dev/null || rm -rf "$DATA_DIR" 2>/dev/null || true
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

# Avoid duplicating keys if upstream template already defines them.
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

echo "Synapse version info:"
curl -sf "http://127.0.0.1:${PORT}/_matrix/client/versions" && echo ""

echo "Registering test users ($ALICE_USER, $BOB_USER)..."
podman exec "$CONTAINER_NAME" register_new_matrix_user \
    -u "$ALICE_USER" -p "$ALICE_PASS" --no-admin \
    -c /data/homeserver.yaml http://localhost:8008
podman exec "$CONTAINER_NAME" register_new_matrix_user \
    -u "$BOB_USER" -p "$BOB_PASS" --no-admin \
    -c /data/homeserver.yaml http://localhost:8008

echo "Running Plasma live Synapse integration test..."
if ! BLOOD_CC="$REPO_ROOT/scripts/wgpu-cc" \
    BLOOD_NO_VERDICT_CACHE=1 \
    PLASMA_SYNAPSE_URL="http://127.0.0.1:${PORT}" \
    PLASMA_SYNAPSE_ALICE="$ALICE_USER" \
    PLASMA_SYNAPSE_ALICE_PASS="$ALICE_PASS" \
    PLASMA_SYNAPSE_BOB="$BOB_USER" \
    PLASMA_SYNAPSE_BOB_PASS="$BOB_PASS" \
    blood test --show-output -k 'live Synapse' "$REPO_ROOT/pkg/client/"; then
    TEST_FAILED=1
    exit 1
fi

echo "Live Synapse integration test PASSED!"
