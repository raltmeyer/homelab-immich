#!/usr/bin/env bash
# Manual secret-sync helper (Mac -> immich VM 303) for initial bootstrap or out-of-band sync.
#
# Mandatory flow:
#   ~/.mysecrets/my_secrets.sh -> homelab-secrets-provisioner (libraries.yaml: app_immich_production)
#   -> HashiCorp Vault (secret/app_immich_production) -> /opt/immich/.env (chmod 600).
#
# Production deploys triggered via Jenkins (branch 'production' in Jenkinsfile) automatically
# render /opt/immich/.env directly from HashiCorp Vault.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/lib.sh
source "${SCRIPT_DIR}/lib.sh"
load_vm_config "${SCRIPT_DIR}"

FROM_ENV=0
PROVISIONER_DIR="${HOME}/dev/raltmeyer/homelab-secrets-provisioner"

usage() {
  cat <<EOF
Usage: $(basename "$0") [--from-env]

Renders ${REMOTE_DIR}/.env directly on ${VM_USER}@${VM_IP} (chmod 600) with fail-fast validation.
  --from-env  Read secrets from the current shell environment instead of homelab-secrets-provisioner.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-env) FROM_ENV=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

require_local_ssh_keys
ssh_opts_array

if [[ "${FROM_ENV}" -eq 0 ]]; then
  if [[ ! -f "${PROVISIONER_DIR}/venv/bin/activate" || ! -f "${PROVISIONER_DIR}/load_env.sh" ]]; then
    echo "ERROR: homelab-secrets-provisioner not found at ${PROVISIONER_DIR}." >&2
    echo "       Ensure ~/.mysecrets/my_secrets.sh + homelab-secrets-provisioner are configured, or pass --from-env." >&2
    exit 1
  fi
  # shellcheck disable=SC1091
  source "${PROVISIONER_DIR}/venv/bin/activate"
  # shellcheck disable=SC1091
  source "${PROVISIONER_DIR}/load_env.sh" "${VAULT_LIBRARY}"
  load_vm_config "${SCRIPT_DIR}"
fi

REQUIRED_VARS=(TZ DB_USERNAME DB_DATABASE_NAME DB_PASSWORD)
MISSING_VARS=()
for var_name in "${REQUIRED_VARS[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    MISSING_VARS+=("${var_name}")
  fi
done

if [[ "${#MISSING_VARS[@]}" -gt 0 ]]; then
  echo "ERROR: Missing required variable(s): ${MISSING_VARS[*]}" >&2
  echo "       Ensure they are mapped in ${VAULT_LIBRARY} (libraries.yaml + ~/.mysecrets/my_secrets.sh)." >&2
  exit 1
fi

if [[ ! "${DB_PASSWORD}" =~ ^[A-Za-z0-9]+$ ]]; then
  echo "ERROR: DB_PASSWORD must contain ONLY alphanumeric characters (A-Za-z0-9) per Immich requirements." >&2
  exit 1
fi

{
  printf 'TZ=%s\n' "${TZ}"
  printf 'UPLOAD_LOCATION=%s\n' "${NFS_DATA_MOUNT}"
  printf 'THUMB_LOCATION=%s/thumbs\n' "${NFS_CACHE_MOUNT}"
  printf 'ENCODED_VIDEO_LOCATION=%s/encoded-video\n' "${NFS_CACHE_MOUNT}"
  printf 'DB_DATA_LOCATION=%s\n' "${PGDATA_MOUNT}"
  printf 'DB_USERNAME=%s\n' "${DB_USERNAME}"
  printf 'DB_DATABASE_NAME=%s\n' "${DB_DATABASE_NAME}"
  printf 'DB_PASSWORD=%s\n' "${DB_PASSWORD}"
} | ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" \
  "umask 077 && mkdir -p '${REMOTE_DIR}' && cat > '${REMOTE_DIR}/.env' && chmod 600 '${REMOTE_DIR}/.env'"

echo "==> Synced ${REMOTE_DIR}/.env (chmod 600) to ${VM_USER}@${VM_IP}."
