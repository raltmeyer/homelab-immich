#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

MODE="local"
DRY_RUN=0
VERSION_OVERRIDE=""
ML_DIR_VAL="${HOME}/services/immich-ml"
ML_PORT_VAL="3003"
MACMINI_HOST_VAL="macmini.altmeyer.local"
MACMINI_USER_VAL="raltmeyer"

if [[ -f "${REPO_ROOT}/deploy/lib.sh" ]]; then
  # shellcheck source=deploy/lib.sh
  source "${REPO_ROOT}/deploy/lib.sh"
  load_vm_config "${REPO_ROOT}/deploy"
  load_versions_env "${REPO_ROOT}/deploy"
  ML_DIR_VAL="${MACMINI_ML_DIR}"
  ML_PORT_VAL="${MACMINI_ML_PORT}"
  MACMINI_HOST_VAL="${MACMINI_HOST}"
  MACMINI_USER_VAL="${MACMINI_USER}"
elif [[ -f "${SCRIPT_DIR}/versions.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/versions.env"
  set +a
fi

usage() {
  cat <<EOF
Usage: $(basename "$0") [--local | --remote] [--version <tag>] [--dry-run]

Deploys or upgrades native Apple Silicon CoreML immich-machine-learning on rogerios-mac-mini.
Always pins to IMMICH_VERSION from deploy/versions.env (currently: ${IMMICH_VERSION:-unset}).

  --local          Execute directly on this macOS host (default).
  --remote         Sync mac-mini-ml/ + versions.env to ${MACMINI_USER_VAL}@${MACMINI_HOST_VAL} and execute via SSH.
  --version <tag>  Override IMMICH_VERSION tag (e.g. v4.0.1).
  --dry-run        Print exact actions without modifying files or LaunchAgents.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local) MODE="local"; shift ;;
    --remote) MODE="remote"; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --version)
      [[ $# -ge 2 ]] || { echo "ERROR: --version requires a tag" >&2; exit 1; }
      VERSION_OVERRIDE="$2"; shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

TARGET_VERSION="${VERSION_OVERRIDE:-${IMMICH_VERSION:-}}"
if [[ -z "${TARGET_VERSION}" ]]; then
  echo "ERROR: IMMICH_VERSION is not set (check deploy/versions.env or pass --version)." >&2
  exit 1
fi

if [[ "${MODE}" == "remote" ]]; then
  if [[ ! -f "${REPO_ROOT}/deploy/lib.sh" ]]; then
    echo "ERROR: --remote must be executed from inside the homelab-immich repository." >&2
    exit 1
  fi
  require_local_ssh_keys
  ssh_opts_array

  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] Target host: ${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}"
    echo "[dry-run] Target dir:  ${ML_DIR_VAL}"
    echo "[dry-run] Version:     ${TARGET_VERSION} (from deploy/versions.env)"
    echo "[dry-run] Sync mac-mini-ml/ and deploy/versions.env -> ${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}:${ML_DIR_VAL}/bundle/"
    echo "[dry-run][${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}] bash '${ML_DIR_VAL}/bundle/deploy-ml.sh' --local --version '${TARGET_VERSION}'"
    exit 0
  fi

  echo "==> Syncing mac-mini-ml bundle (version ${TARGET_VERSION}) to ${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}..."
  ssh "${SSH_OPTS[@]}" "${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}" "mkdir -p '${ML_DIR_VAL}/bundle'"
  tar -C "${SCRIPT_DIR}" -cf - deploy-ml.sh run-immich-ml.sh verify-ml.sh com.altmeyer.immich-ml.plist.tmpl | \
    ssh "${SSH_OPTS[@]}" "${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}" "tar -C '${ML_DIR_VAL}/bundle' -xf -"
  scp "${SSH_OPTS[@]}" "${REPO_ROOT}/deploy/versions.env" "${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}:${ML_DIR_VAL}/bundle/versions.env"

  echo "==> Executing native macOS CoreML deploy on ${MACMINI_HOST_VAL}..."
  ssh "${SSH_OPTS[@]}" "${MACMINI_USER_VAL}@${MACMINI_HOST_VAL}" \
    "bash '${ML_DIR_VAL}/bundle/deploy-ml.sh' --local --version '${TARGET_VERSION}'"
  exit 0
fi

# --- Local native macOS execution ---
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[dry-run][local] OS=$(uname -s) ARCH=$(uname -m)"
  echo "[dry-run][local] Sparse checkout immich-app/immich@${TARGET_VERSION} (machine-learning) into ${ML_DIR_VAL}/repo"
  echo "[dry-run][local] uv sync --extra cpu --no-dev"
  echo "[dry-run][local] Install ${ML_DIR_VAL}/run-immich-ml.sh and ~/Library/LaunchAgents/com.altmeyer.immich-ml.plist"
  echo "[dry-run][local] launchctl bootout/bootstrap/kickstart com.altmeyer.immich-ml"
  echo "[dry-run][local] Run verify-ml.sh --local"
  exit 0
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: mac-mini-ml must run natively on macOS (never inside Linux Docker)." >&2
  exit 1
fi

if ! command -v uv >/dev/null 2>&1; then
  echo "ERROR: 'uv' is not installed on $(hostname). Install it with: brew install uv" >&2
  exit 1
fi

mkdir -p "${ML_DIR_VAL}" "${HOME}/Library/LaunchAgents" "${HOME}/Library/Logs"

echo "==> [1/4] Checking out immich-app/immich (${TARGET_VERSION}, sparse: machine-learning)..."
if [[ ! -d "${ML_DIR_VAL}/repo/.git" ]]; then
  git clone --depth 1 --branch "${TARGET_VERSION}" --filter=blob:none --sparse \
    https://github.com/immich-app/immich.git "${ML_DIR_VAL}/repo"
  git -C "${ML_DIR_VAL}/repo" sparse-checkout set machine-learning
else
  git -C "${ML_DIR_VAL}/repo" fetch --depth 1 origin "refs/tags/${TARGET_VERSION}:refs/tags/${TARGET_VERSION}"
  git -C "${ML_DIR_VAL}/repo" sparse-checkout set machine-learning
  git -C "${ML_DIR_VAL}/repo" checkout --force "tags/${TARGET_VERSION}"
fi

echo "==> [2/4] Syncing Python venv via uv (native CoreML on arm64)..."
(cd "${ML_DIR_VAL}/repo/machine-learning" && uv sync --extra cpu --no-dev)

echo "==> [3/4] Installing wrapper script and LaunchAgent plist..."
install -m 755 "${SCRIPT_DIR}/run-immich-ml.sh" "${ML_DIR_VAL}/run-immich-ml.sh"
install -m 755 "${SCRIPT_DIR}/verify-ml.sh" "${ML_DIR_VAL}/verify-ml.sh"

PLIST_PATH="${HOME}/Library/LaunchAgents/com.altmeyer.immich-ml.plist"
sed \
  -e "s|__ML_DIR__|${ML_DIR_VAL}|g" \
  -e "s|__ML_PORT__|${ML_PORT_VAL}|g" \
  -e "s|__HOME__|${HOME}|g" \
  "${SCRIPT_DIR}/com.altmeyer.immich-ml.plist.tmpl" > "${PLIST_PATH}"
chmod 644 "${PLIST_PATH}"

echo "==> [4/4] Reloading LaunchAgent com.altmeyer.immich-ml..."
GUI_DOMAIN="gui/$(id -u)"
launchctl bootout "${GUI_DOMAIN}/com.altmeyer.immich-ml" 2>/dev/null || true
launchctl bootstrap "${GUI_DOMAIN}" "${PLIST_PATH}"
launchctl kickstart -k "${GUI_DOMAIN}/com.altmeyer.immich-ml"

echo "${TARGET_VERSION}" > "${ML_DIR_VAL}/VERSION"

echo "==> Verifying service readiness..."
bash "${ML_DIR_VAL}/verify-ml.sh" --local --wait 45
