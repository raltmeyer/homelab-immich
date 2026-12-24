#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

MODE="local"
WAIT_SECONDS=5
ML_PORT_VAL="3003"
MACMINI_HOST_VAL="macmini.altmeyer.local"
MACMINI_USER_VAL="raltmeyer"

if [[ -f "${REPO_ROOT}/deploy/lib.sh" ]]; then
  # shellcheck source=deploy/lib.sh
  source "${REPO_ROOT}/deploy/lib.sh"
  load_vm_config "${REPO_ROOT}/deploy"
  ML_PORT_VAL="${MACMINI_ML_PORT}"
  MACMINI_HOST_VAL="${MACMINI_HOST}"
  MACMINI_USER_VAL="${MACMINI_USER}"
fi

usage() {
  cat <<EOF
Usage: $(basename "$0") [--local | --remote] [--wait <seconds>]

Verifies native immich-machine-learning LaunchAgent, HTTP :${ML_PORT_VAL}/ping, and CoreML provider logs.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local) MODE="local"; shift ;;
    --remote) MODE="remote"; shift ;;
    --wait) WAIT_SECONDS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

if [[ "${MODE}" == "remote" ]]; then
  require_local_ssh_keys
  ssh_opts_array
  echo "==> Running Mac mini CoreML verification on ${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}..."
  ssh "${SSH_OPTS[@]}" "${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}" \
    "bash -s -- --local --wait '${WAIT_SECONDS}'" < "${BASH_SOURCE[0]}"
  exit 0
fi

GUI_DOMAIN="gui/$(id -u)"
echo "==> [1/3] Checking LaunchAgent com.altmeyer.immich-ml on $(hostname) ($(uname -m))"
if launchctl print "${GUI_DOMAIN}/com.altmeyer.immich-ml" >/dev/null 2>&1; then
  echo "  LaunchAgent loaded: OK"
else
  echo "ERROR: LaunchAgent com.altmeyer.immich-ml is not loaded." >&2
  exit 1
fi

echo "==> [2/3] Checking HTTP http://127.0.0.1:${ML_PORT_VAL}/ping (timeout ${WAIT_SECONDS}s)"
DEADLINE=$((SECONDS + WAIT_SECONDS))
PING_OUT=""
while true; do
  if PING_OUT="$(curl -sf --max-time 3 "http://127.0.0.1:${ML_PORT_VAL}/ping" 2>/dev/null)"; then
    break
  fi
  if [[ "${SECONDS}" -ge "${DEADLINE}" ]]; then
    echo "ERROR: Timed out waiting for http://127.0.0.1:${ML_PORT_VAL}/ping" >&2
    tail -n 30 "${HOME}/Library/Logs/immich-ml.err.log" 2>/dev/null || true
    exit 1
  fi
  sleep 2
done
echo "  /ping response: ${PING_OUT}"

echo "==> [3/3] Checking installed version & CoreML log hints"
if [[ -f "${HOME}/services/immich-ml/VERSION" ]]; then
  echo "  Installed version: $(cat "${HOME}/services/immich-ml/VERSION")"
fi
if grep -qi "CoreMLExecutionProvider" "${HOME}/Library/Logs/immich-ml.out.log" "${HOME}/Library/Logs/immich-ml.err.log" 2>/dev/null; then
  echo "  CoreMLExecutionProvider detected in logs: OK"
else
  echo "  Note: CoreMLExecutionProvider appears in logs on first inference request."
fi

echo "==> Mac mini CoreML verification passed."
