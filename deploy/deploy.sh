#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/lib.sh
source "${SCRIPT_DIR}/lib.sh"
load_vm_config "${SCRIPT_DIR}"

DRY_RUN=0
PULL_IMAGES=0
SERVICES=()
PROFILES=()

usage() {
  cat <<EOF
Usage: $(basename "$0") [--service <name>]... [--profile <name>]... [--pull] [--dry-run]

Syncs Docker Compose, versions.env, and Nginx config to ${VM_USER}@${VM_IP}:${REMOTE_DIR}
and brings up the Immich stack.

  --service <name>  Deploy/recreate only the specified service(s) with --no-deps (repeatable).
  --profile <name>  Enable an optional Compose profile (e.g. local-ml-fallback).
  --pull            Pull pinned images before starting containers.
  --dry-run         Preview rsync and docker compose actions without applying changes.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pull) PULL_IMAGES=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --service)
      [[ $# -ge 2 ]] || { echo "ERROR: --service requires a service name" >&2; exit 1; }
      SERVICES+=("$2"); shift 2
      ;;
    --profile)
      [[ $# -ge 2 ]] || { echo "ERROR: --profile requires a profile name" >&2; exit 1; }
      PROFILES+=("$2"); shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

require_local_ssh_keys
ssh_opts_array

RSYNC_SSH="ssh $(printf '%q ' "${SSH_OPTS[@]}")"
RSYNC_COMMON=(
  -avz
  -e "${RSYNC_SSH}"
  --exclude '.env'
  --exclude '.env.*'
  --exclude '*.key'
  --exclude '*.crt'
  --exclude '*.pem'
  --exclude '.DS_Store'
)
if [[ "${DRY_RUN}" -eq 1 ]]; then
  RSYNC_COMMON+=(--dry-run)
fi

echo "==> Syncing Compose files, versions.env, and Nginx config to ${VM_USER}@${VM_IP}:${REMOTE_DIR}..."
rsync "${RSYNC_COMMON[@]}" \
  "${SCRIPT_DIR}/docker-compose.yml" \
  "${SCRIPT_DIR}/versions.env" \
  "${SCRIPT_DIR}/.env.example" \
  "${VM_USER}@${VM_IP}:${REMOTE_DIR}/"

rsync "${RSYNC_COMMON[@]}" \
  "${SCRIPT_DIR}/config/" \
  "${VM_USER}@${VM_IP}:${REMOTE_DIR}/config/"

COMPOSE_FLAGS="--env-file versions.env --env-file .env -f docker-compose.yml"
PROFILE_FLAGS=""
for p in "${PROFILES[@]+${PROFILES[@]}}"; do
  PROFILE_FLAGS="${PROFILE_FLAGS} --profile $(printf '%q' "${p}")"
done

SERVICE_ARGS=""
UP_EXTRA_FLAGS=" --remove-orphans"
if [[ "${#SERVICES[@]}" -gt 0 ]]; then
  UP_EXTRA_FLAGS=" --no-deps"
  for s in "${SERVICES[@]}"; do
    SERVICE_ARGS="${SERVICE_ARGS} $(printf '%q' "${s}")"
  done
fi

PULL_CMD=""
if [[ "${PULL_IMAGES}" -eq 1 ]]; then
  PULL_CMD="docker compose ${COMPOSE_FLAGS}${PROFILE_FLAGS} pull${SERVICE_ARGS} && "
fi

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[dry-run][${VM_USER}@${VM_IP}] Verify .env, /opt/immich/ssl/server.{crt,key}, pgdata mount, and NFS .immich sentinels"
  echo "[dry-run][${VM_USER}@${VM_IP}] cd ${REMOTE_DIR} && docker compose ${COMPOSE_FLAGS}${PROFILE_FLAGS} config -q && ${PULL_CMD}docker compose ${COMPOSE_FLAGS}${PROFILE_FLAGS} up -d${UP_EXTRA_FLAGS}${SERVICE_ARGS}"
  exit 0
fi

echo "==> Running pre-flight checks and updating Docker Compose stack on ${VM_IP}..."
ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" bash -s <<EOF
set -euo pipefail

if [[ ! -f '${REMOTE_DIR}/.env' ]]; then
  echo "ERROR: ${REMOTE_DIR}/.env not found. Run 'make sync-secrets' first." >&2
  exit 1
fi
if [[ ! -f '${REMOTE_DIR}/ssl/server.crt' || ! -f '${REMOTE_DIR}/ssl/server.key' ]]; then
  echo "ERROR: TLS cert/key missing in ${REMOTE_DIR}/ssl/. Run 'make sync-certs' or deploy from homelab-ui (/options/certificates)." >&2
  exit 1
fi
if ! mountpoint -q '${PGDATA_MOUNT}'; then
  echo "ERROR: ${PGDATA_MOUNT} is not a mounted local disk! Refusing to start PostgreSQL on root FS." >&2
  exit 1
fi
for sentinel in \
  '${NFS_DATA_MOUNT}/.immich' \
  '${NFS_CACHE_MOUNT}/thumbs/.immich' \
  '${NFS_CACHE_MOUNT}/encoded-video/.immich'; do
  if [[ ! -f "\${sentinel}" ]]; then
    echo "ERROR: Missing Immich sentinel file '\${sentinel}'. Verify TrueNAS NFSv4 mounts (Fase 1)." >&2
    exit 1
  fi
done

cd '${REMOTE_DIR}'
docker compose ${COMPOSE_FLAGS}${PROFILE_FLAGS} config -q
${PULL_CMD}docker compose ${COMPOSE_FLAGS}${PROFILE_FLAGS} up -d${UP_EXTRA_FLAGS}${SERVICE_ARGS}
docker compose ${COMPOSE_FLAGS} ps
EOF
