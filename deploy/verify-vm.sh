#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

REMOTE_MODE=0
REMOTE_DIR_VAL="/opt/immich"
PGDATA_MOUNT_VAL="/opt/immich/pgdata"
NFS_DATA_MOUNT_VAL="/mnt/immich/data"
NFS_CACHE_MOUNT_VAL="/mnt/immich/cache"
PUBLIC_FQDN_VAL="photos.lab.altmeyer.com.br"
MACMINI_HOST_VAL="macmini.altmeyer.local"
MACMINI_ML_PORT_VAL="3003"

if [[ -n "${SCRIPT_DIR}" && -f "${SCRIPT_DIR}/lib.sh" ]]; then
  # shellcheck source=deploy/lib.sh
  source "${SCRIPT_DIR}/lib.sh"
  load_vm_config "${SCRIPT_DIR}"
  REMOTE_DIR_VAL="${REMOTE_DIR}"
  PGDATA_MOUNT_VAL="${PGDATA_MOUNT}"
  NFS_DATA_MOUNT_VAL="${NFS_DATA_MOUNT}"
  NFS_CACHE_MOUNT_VAL="${NFS_CACHE_MOUNT}"
  PUBLIC_FQDN_VAL="${PUBLIC_FQDN}"
  MACMINI_HOST_VAL="${MACMINI_HOST}"
  MACMINI_ML_PORT_VAL="${MACMINI_ML_PORT}"
fi

usage() {
  cat <<EOF
Usage: $(basename "$0") [--remote] [--remote-dir <dir>]

Verifies host services, local NVMe pgdata & TrueNAS NFS mounts, Docker Compose stack,
Immich API (:2283), Nginx HTTPS TLS (${PUBLIC_FQDN_VAL}), and Mac mini CoreML (${MACMINI_HOST_VAL}:${MACMINI_ML_PORT_VAL}).
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --remote) REMOTE_MODE=1; shift ;;
    --remote-dir) REMOTE_DIR_VAL="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

if [[ "${REMOTE_MODE}" -eq 1 ]]; then
  if [[ ! -f "${SCRIPT_DIR}/lib.sh" ]]; then
    echo "ERROR: --remote must be executed from the repository deploy/ directory." >&2
    exit 1
  fi
  require_local_ssh_keys
  ssh_opts_array
  echo "==> Running verification on ${VM_USER}@${VM_IP}..."
  ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" "bash -s -- --remote-dir '${REMOTE_DIR}'" < "${BASH_SOURCE[0]}"
  exit 0
fi

echo "==> [1/6] Host resources and system services"
hostname
df -h / "${PGDATA_MOUNT_VAL}" "${NFS_DATA_MOUNT_VAL}" "${NFS_CACHE_MOUNT_VAL}"
free -h
for svc in docker chrony qemu-guest-agent prometheus-node-exporter; do
  STATUS="$(systemctl is-active "${svc}" || true)"
  echo "  service ${svc}: ${STATUS}"
  if [[ "${STATUS}" != "active" ]]; then
    echo "ERROR: Service ${svc} is not active" >&2
    exit 1
  fi
done

echo "==> [2/6] Mount points & .immich sentinels"
for mp in "${PGDATA_MOUNT_VAL}" "${NFS_DATA_MOUNT_VAL}" "${NFS_CACHE_MOUNT_VAL}"; do
  if ! mountpoint -q "${mp}"; then
    echo "ERROR: ${mp} is not mounted" >&2
    exit 1
  fi
  echo "  mountpoint ${mp}: OK"
done
for sentinel in \
  "${NFS_DATA_MOUNT_VAL}/.immich" \
  "${NFS_DATA_MOUNT_VAL}/library/.immich" \
  "${NFS_DATA_MOUNT_VAL}/backups/.immich" \
  "${NFS_CACHE_MOUNT_VAL}/thumbs/.immich" \
  "${NFS_CACHE_MOUNT_VAL}/encoded-video/.immich"; do
  if [[ ! -f "${sentinel}" ]]; then
    echo "ERROR: Missing sentinel ${sentinel}" >&2
    exit 1
  fi
done
echo "  .immich sentinels: OK"

echo "==> [3/6] Docker Compose status (${REMOTE_DIR_VAL})"
cd "${REMOTE_DIR_VAL}"
docker compose --env-file versions.env --env-file .env ps

echo "==> [4/6] Immich API (:2283) & Prometheus metrics (:8081/:8082)"
PING_OUT="$(curl -sf http://127.0.0.1:2283/api/server/ping)"
echo "  Immich :2283 ping: ${PING_OUT}"
echo "${PING_OUT}" | grep -q '"pong"' || { echo "ERROR: Unexpected ping response" >&2; exit 1; }
curl -sf http://127.0.0.1:8081/metrics >/dev/null && echo "  Metrics API (:8081): OK"
curl -sf http://127.0.0.1:8082/metrics >/dev/null && echo "  Metrics Microservices (:8082): OK"

echo "==> [5/6] Nginx Reverse Proxy & HTTPS TLS (${PUBLIC_FQDN_VAL})"
curl -sf http://127.0.0.1/nginx-health | grep -qx 'ok' && echo "  Nginx :80 health: OK"
HTTPS_PING="$(curl -sf --resolve "${PUBLIC_FQDN_VAL}:443:127.0.0.1" "https://${PUBLIC_FQDN_VAL}/api/server/ping")"
echo "  HTTPS ${PUBLIC_FQDN_VAL} ping: ${HTTPS_PING}"
echo "${HTTPS_PING}" | grep -q '"pong"' || { echo "ERROR: Unexpected HTTPS ping response" >&2; exit 1; }
CERT_END="$(openssl x509 -in "${REMOTE_DIR_VAL}/ssl/server.crt" -noout -enddate | cut -d= -f2)"
echo "  TLS certificate expires: ${CERT_END}"

echo "==> [6/6] Mac mini CoreML connectivity (${MACMINI_HOST_VAL}:${MACMINI_ML_PORT_VAL})"
if ML_PING="$(curl -sf --max-time 5 "http://${MACMINI_HOST_VAL}:${MACMINI_ML_PORT_VAL}/ping" 2>/dev/null)"; then
  echo "  Mac mini CoreML (${MACMINI_HOST_VAL}:${MACMINI_ML_PORT_VAL}): ${ML_PING}"
else
  echo "  WARN: Mac mini CoreML (${MACMINI_HOST_VAL}:${MACMINI_ML_PORT_VAL}) unreachable (non-fatal; ML jobs queue until Mac mini is online)."
fi

echo "==> All required VM checks passed."
