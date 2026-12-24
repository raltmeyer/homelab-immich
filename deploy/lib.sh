#!/usr/bin/env bash
# Shared non-secret topology defaults and SSH helpers for homelab-immich deploy scripts.

load_vm_config() {
  local script_dir="$1"
  local vm_env_file="${script_dir}/vm.env"

  if [[ -f "${vm_env_file}" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "${vm_env_file}"
    set +a
  fi

  : "${PVE_HOST:=saturn.altmeyer.local}"
  : "${PVE_USER:=root}"
  : "${VM_ID:=303}"
  : "${VM_NAME:=immich}"
  : "${TEMPLATE_ID:=9005}"
  : "${OS_STORAGE_POOL:=saturn-S22SS-zfss}"
  : "${DB_STORAGE_POOL:=saturn-S10NV-zfss}"

  : "${TARGET_PVE_NODE:=jupiter}"
  : "${TARGET_OS_STORAGE_POOL:=jupiter-S22SS-zfss}"
  : "${TARGET_DB_STORAGE_POOL:=jupiter-S11NV-zfss}"

  : "${VM_CORES:=4}"
  : "${VM_MEMORY_MB:=8192}"
  : "${VM_CPU_TYPE:=x86-64-v2-AES}"
  : "${VM_OS_DISK_SIZE:=40G}"
  : "${VM_DB_DISK_SIZE:=32G}"

  : "${VM_IP:=10.10.1.52}"
  : "${VM_CIDR:=20}"
  : "${VM_GW:=10.10.1.1}"
  : "${VM_DNS:=10.10.1.1}"
  : "${VM_SEARCHDOMAIN:=altmeyer.local}"

  : "${VM_USER:=raltmeyer}"
  : "${SSH_KEY_PATH:=/Users/raltmeyer/.ssh/altmeyer.key}"
  : "${SSH_PUBKEY_PATH:=/Users/raltmeyer/.ssh/altmeyer.key.pub}"
  : "${REMOTE_DIR:=/opt/immich}"
  : "${TZ:=America/Sao_Paulo}"
  : "${VAULT_LIBRARY:=app_immich_production}"

  : "${NAS_IP:=10.10.1.54}"
  : "${NAS_DATA_EXPORT:=/mnt/altmeyer_data/immich}"
  : "${NAS_CACHE_EXPORT:=/mnt/altmeyer_data/immich-cache}"
  : "${NFS_DATA_MOUNT:=/mnt/immich/data}"
  : "${NFS_CACHE_MOUNT:=/mnt/immich/cache}"
  : "${PGDATA_MOUNT:=/opt/immich/pgdata}"

  : "${HOMELAB_UI_HOST:=10.10.1.50}"
  : "${HOMELAB_UI_USER:=raltmeyer}"
  : "${HOMELAB_UI_SSL_DIR:=/opt/homelab-ui/ssl}"
  : "${PUBLIC_FQDN:=photos.lab.altmeyer.com.br}"

  : "${MACMINI_HOST:=macmini.altmeyer.local}"
  : "${MACMINI_USER:=raltmeyer}"
  : "${MACMINI_ML_DIR:=/Users/raltmeyer/services/immich-ml}"
  : "${MACMINI_ML_PORT:=3003}"
}

load_versions_env() {
  local script_dir="$1"
  local versions_file="${script_dir}/versions.env"

  if [[ ! -f "${versions_file}" ]]; then
    echo "ERROR: Missing versions file at ${versions_file}" >&2
    exit 1
  fi

  set -a
  # shellcheck disable=SC1090
  source "${versions_file}"
  set +a
}

require_local_ssh_keys() {
  if [[ ! -f "${SSH_KEY_PATH}" ]]; then
    echo "ERROR: Private SSH key not found at ${SSH_KEY_PATH}" >&2
    exit 1
  fi
  if [[ ! -f "${SSH_PUBKEY_PATH}" ]]; then
    echo "ERROR: Public SSH key not found at ${SSH_PUBKEY_PATH}" >&2
    exit 1
  fi
}

ssh_opts_array() {
  SSH_OPTS=(
    -i "${SSH_KEY_PATH}"
    -o StrictHostKeyChecking=no
    -o UserKnownHostsFile=/dev/null
    -o ConnectTimeout=10
  )
}
