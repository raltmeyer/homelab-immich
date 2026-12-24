#!/usr/bin/env bash
# Syncs the active *.lab.altmeyer.com.br wildcard TLS certificate from homelab-ui (10.10.1.50)
# to immich VM 303 (10.10.1.52:/opt/immich/ssl/) and reloads immich_nginx if running.
#
# Ongoing renewals can also be pushed directly from homelab-ui (/options/certificates -> Deploy To -> Immich).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/lib.sh
source "${SCRIPT_DIR}/lib.sh"
load_vm_config "${SCRIPT_DIR}"

usage() {
  cat <<EOF
Usage: $(basename "$0")

Pulls ${HOMELAB_UI_SSL_DIR}/server.{crt,key} from ${HOMELAB_UI_USER}@${HOMELAB_UI_HOST},
validates the certificate, installs it on ${VM_USER}@${VM_IP}:${REMOTE_DIR}/ssl/,
and reloads immich_nginx if running.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

require_local_ssh_keys
ssh_opts_array

TMP_DIR="$(mktemp -d)"
chmod 700 "${TMP_DIR}"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "==> Fetching wildcard certificate from ${HOMELAB_UI_USER}@${HOMELAB_UI_HOST}:${HOMELAB_UI_SSL_DIR}/..."
scp "${SSH_OPTS[@]}" "${HOMELAB_UI_USER}@${HOMELAB_UI_HOST}:${HOMELAB_UI_SSL_DIR}/server.crt" "${TMP_DIR}/server.crt"
scp "${SSH_OPTS[@]}" "${HOMELAB_UI_USER}@${HOMELAB_UI_HOST}:${HOMELAB_UI_SSL_DIR}/server.key" "${TMP_DIR}/server.key"

echo "==> Validating fetched certificate..."
openssl x509 -in "${TMP_DIR}/server.crt" -noout -subject -dates

echo "==> Installing certificate on ${VM_USER}@${VM_IP}:${REMOTE_DIR}/ssl/..."
ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" "mkdir -p '${REMOTE_DIR}/ssl' && chmod 750 '${REMOTE_DIR}/ssl'"
scp "${SSH_OPTS[@]}" "${TMP_DIR}/server.crt" "${VM_USER}@${VM_IP}:${REMOTE_DIR}/ssl/server.crt.tmp"
scp "${SSH_OPTS[@]}" "${TMP_DIR}/server.key" "${VM_USER}@${VM_IP}:${REMOTE_DIR}/ssl/server.key.tmp"

ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" bash -s <<EOF
set -euo pipefail
mv -f '${REMOTE_DIR}/ssl/server.crt.tmp' '${REMOTE_DIR}/ssl/server.crt'
mv -f '${REMOTE_DIR}/ssl/server.key.tmp' '${REMOTE_DIR}/ssl/server.key'
chmod 644 '${REMOTE_DIR}/ssl/server.crt'
chmod 600 '${REMOTE_DIR}/ssl/server.key'
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'immich_nginx'; then
  docker exec immich_nginx nginx -t
  docker exec immich_nginx nginx -s reload
  echo "==> Reloaded immich_nginx with updated certificate."
else
  echo "==> immich_nginx is not running yet; certificate is ready for next deploy."
fi
EOF

echo "==> Wildcard TLS certificate synced to ${VM_IP}:${REMOTE_DIR}/ssl/."
