#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

REMOTE_MODE=0
CHRONY_CONF_PATH="${SCRIPT_DIR}/config/chrony/chrony-local.conf"
VM_NAME_VAL="immich"
VM_USER_VAL="raltmeyer"
TZ_VAL="America/Sao_Paulo"
REMOTE_DIR_VAL="/opt/immich"
PGDATA_MOUNT_VAL="/opt/immich/pgdata"
NAS_IP_VAL="10.10.1.54"
NAS_DATA_EXPORT_VAL="/mnt/altmeyer_data/immich"
NAS_CACHE_EXPORT_VAL="/mnt/altmeyer_data/immich-cache"
NFS_DATA_MOUNT_VAL="/mnt/immich/data"
NFS_CACHE_MOUNT_VAL="/mnt/immich/cache"

if [[ -f "${SCRIPT_DIR}/lib.sh" ]]; then
  # shellcheck source=deploy/lib.sh
  source "${SCRIPT_DIR}/lib.sh"
  load_vm_config "${SCRIPT_DIR}"
  VM_NAME_VAL="${VM_NAME}"
  VM_USER_VAL="${VM_USER}"
  TZ_VAL="${TZ}"
  REMOTE_DIR_VAL="${REMOTE_DIR}"
  PGDATA_MOUNT_VAL="${PGDATA_MOUNT}"
  NAS_IP_VAL="${NAS_IP}"
  NAS_DATA_EXPORT_VAL="${NAS_DATA_EXPORT}"
  NAS_CACHE_EXPORT_VAL="${NAS_CACHE_EXPORT}"
  NFS_DATA_MOUNT_VAL="${NFS_DATA_MOUNT}"
  NFS_CACHE_MOUNT_VAL="${NFS_CACHE_MOUNT}"
fi

usage() {
  cat <<EOF
Usage: $(basename "$0") [--remote] [options]

Idempotent Ubuntu host bootstrap for immich (VM 303):
  - Hostname, timezone, base packages, chrony, prometheus-node-exporter
  - Root partition resize + scsi1 ext4 mount at ${PGDATA_MOUNT_VAL}
  - Docker Engine + Compose v2
  - TrueNAS NFSv4 fstab entries (${NFS_DATA_MOUNT_VAL}, ${NFS_CACHE_MOUNT_VAL})
  - systemd drop-in RequiresMountsFor on docker.service
  - ${REMOTE_DIR_VAL} directory tree

  --remote              Copy script & chrony config to ${VM_USER_VAL}@${VM_IP:-10.10.1.52} and execute via sudo.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --remote) REMOTE_MODE=1; shift ;;
    --chrony-conf) CHRONY_CONF_PATH="$2"; shift 2 ;;
    --vm-name) VM_NAME_VAL="$2"; shift 2 ;;
    --vm-user) VM_USER_VAL="$2"; shift 2 ;;
    --tz) TZ_VAL="$2"; shift 2 ;;
    --remote-dir) REMOTE_DIR_VAL="$2"; shift 2 ;;
    --pgdata-mount) PGDATA_MOUNT_VAL="$2"; shift 2 ;;
    --nas-ip) NAS_IP_VAL="$2"; shift 2 ;;
    --nas-data-export) NAS_DATA_EXPORT_VAL="$2"; shift 2 ;;
    --nas-cache-export) NAS_CACHE_EXPORT_VAL="$2"; shift 2 ;;
    --nfs-data-mount) NFS_DATA_MOUNT_VAL="$2"; shift 2 ;;
    --nfs-cache-mount) NFS_CACHE_MOUNT_VAL="$2"; shift 2 ;;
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

  REMOTE_SCRIPT="/tmp/bootstrap-vm-${$}.sh"
  REMOTE_CHRONY="/tmp/chrony-local-${$}.conf"

  echo "==> Copying bootstrap script and chrony config to ${VM_USER}@${VM_IP}..."
  scp "${SSH_OPTS[@]}" "${BASH_SOURCE[0]}" "${VM_USER}@${VM_IP}:${REMOTE_SCRIPT}"
  scp "${SSH_OPTS[@]}" "${CHRONY_CONF_PATH}" "${VM_USER}@${VM_IP}:${REMOTE_CHRONY}"

  echo "==> Executing bootstrap on ${VM_IP}..."
  ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" \
    "sudo bash '${REMOTE_SCRIPT}' \
      --chrony-conf '${REMOTE_CHRONY}' \
      --vm-name '${VM_NAME}' \
      --vm-user '${VM_USER}' \
      --tz '${TZ}' \
      --remote-dir '${REMOTE_DIR}' \
      --pgdata-mount '${PGDATA_MOUNT}' \
      --nas-ip '${NAS_IP}' \
      --nas-data-export '${NAS_DATA_EXPORT}' \
      --nas-cache-export '${NAS_CACHE_EXPORT}' \
      --nfs-data-mount '${NFS_DATA_MOUNT}' \
      --nfs-cache-mount '${NFS_CACHE_MOUNT}'; \
      rc=\$?; rm -f '${REMOTE_SCRIPT}' '${REMOTE_CHRONY}'; exit \$rc"
  exit 0
fi

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: Local bootstrap must run as root (use sudo or --remote)." >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

echo "==> [1/7] Setting hostname (${VM_NAME_VAL}) and timezone (${TZ_VAL})..."
if [[ "$(hostnamectl --static)" != "${VM_NAME_VAL}" ]]; then
  hostnamectl set-hostname "${VM_NAME_VAL}"
fi
timedatectl set-timezone "${TZ_VAL}"

echo "==> [2/7] Installing base packages..."
apt-get update
apt-get install -y \
  ca-certificates \
  curl \
  gnupg \
  jq \
  git \
  rsync \
  openssl \
  qemu-guest-agent \
  chrony \
  nfs-common \
  cloud-guest-utils \
  prometheus-node-exporter

echo "==> [3/7] Expanding root partition and filesystem if needed..."
ROOT_SRC="$(findmnt -n -o SOURCE /)"
ROOT_PKNAME=""
if [[ "${ROOT_SRC}" == /dev/* ]]; then
  ROOT_PKNAME="$(lsblk -nr -o PKNAME "${ROOT_SRC}" | head -n1 | tr -d '[:space:]' || true)"
  PARTN="$(lsblk -nr -o PARTN "${ROOT_SRC}" | head -n1 | tr -dc '0-9' || true)"
  if [[ -n "${ROOT_PKNAME}" && "${PARTN}" =~ ^[0-9]+$ ]]; then
    GROW_OUT="$(growpart "/dev/${ROOT_PKNAME}" "${PARTN}" 2>&1)" || {
      if [[ "${GROW_OUT}" != *"NOCHANGE"* ]]; then
        echo "${GROW_OUT}" >&2
        exit 1
      fi
    }
    echo "  ${GROW_OUT}"
    resize2fs "${ROOT_SRC}" >/dev/null || true
  fi
fi

echo "==> [4/7] Preparing dedicated PostgreSQL disk (scsi1 -> ${PGDATA_MOUNT_VAL})..."
mkdir -p "${PGDATA_MOUNT_VAL}"
DB_DEV=""
if [[ -b /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1 ]]; then
  DB_DEV="$(readlink -f /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1)"
elif [[ -b /dev/sdb && "${ROOT_PKNAME}" != "sdb" ]]; then
  DB_DEV="/dev/sdb"
fi

if [[ -n "${DB_DEV}" ]]; then
  DB_FSTYPE="$(blkid -s TYPE -o value "${DB_DEV}" 2>/dev/null || true)"
  if [[ -z "${DB_FSTYPE}" ]]; then
    echo "  Formatting ${DB_DEV} as ext4 (label: immich-pgdata)..."
    mkfs.ext4 -F -L immich-pgdata "${DB_DEV}"
  else
    echo "  Existing filesystem detected on ${DB_DEV} (${DB_FSTYPE}); preserving data."
  fi
  DB_UUID="$(blkid -s UUID -o value "${DB_DEV}")"
  if ! grep -q "UUID=${DB_UUID}" /etc/fstab; then
    echo "UUID=${DB_UUID}  ${PGDATA_MOUNT_VAL}  ext4  defaults,noatime  0  2" >> /etc/fstab
  fi
  if ! mountpoint -q "${PGDATA_MOUNT_VAL}"; then
    mount "${PGDATA_MOUNT_VAL}"
  fi
  echo "  Mounted ${DB_DEV} (UUID=${DB_UUID}) at ${PGDATA_MOUNT_VAL}."
else
  echo "WARN: Secondary disk (scsi1 / /dev/sdb) not found! Skipping pgdata disk mount." >&2
fi

echo "==> [5/7] Installing Docker Engine & Compose v2..."
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc

  # shellcheck disable=SC1091
  source /etc/os-release
  DOCKER_SUITE="${VERSION_CODENAME:-noble}"
  if ! curl -fsSLI "https://download.docker.com/linux/ubuntu/dists/${DOCKER_SUITE}/Release" >/dev/null 2>&1; then
    echo "WARN: Docker apt suite '${DOCKER_SUITE}' unavailable; falling back to 'noble'."
    DOCKER_SUITE="noble"
  fi

  ARCH="$(dpkg --print-architecture)"
  cat >/etc/apt/sources.list.d/docker.list <<EOF
deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${DOCKER_SUITE} stable
EOF

  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

if id "${VM_USER_VAL}" >/dev/null 2>&1; then
  usermod -aG docker "${VM_USER_VAL}"
fi

echo "==> [6/7] Configuring chrony NTP, TrueNAS NFSv4 mounts, and docker.service RequiresMountsFor..."
mkdir -p /etc/chrony/conf.d
if [[ -f "${CHRONY_CONF_PATH}" ]]; then
  install -m 0644 "${CHRONY_CONF_PATH}" /etc/chrony/conf.d/immich-lan.conf
fi
systemctl enable --now chrony qemu-guest-agent prometheus-node-exporter
systemctl restart chrony

mkdir -p "${NFS_DATA_MOUNT_VAL}" "${NFS_CACHE_MOUNT_VAL}"
NFS_OPTS="rw,hard,noatime,rsize=1048576,wsize=1048576,_netdev,x-systemd.automount"
if ! grep -q "${NFS_DATA_MOUNT_VAL}" /etc/fstab; then
  echo "${NAS_IP_VAL}:${NAS_DATA_EXPORT_VAL}  ${NFS_DATA_MOUNT_VAL}  nfs4  ${NFS_OPTS}  0  0" >> /etc/fstab
fi
if ! grep -q "${NFS_CACHE_MOUNT_VAL}" /etc/fstab; then
  echo "${NAS_IP_VAL}:${NAS_CACHE_EXPORT_VAL}  ${NFS_CACHE_MOUNT_VAL}  nfs4  ${NFS_OPTS}  0  0" >> /etc/fstab
fi

systemctl daemon-reload
if mount -a 2>/dev/null; then
  echo "  NFS mounts active: ${NFS_DATA_MOUNT_VAL}, ${NFS_CACHE_MOUNT_VAL}"
else
  echo "WARN: mount -a returned non-zero (ensure TrueNAS NFSv4 shares from Fase 1 are exported to $(hostname -I | awk '{print $1}'))." >&2
fi

mkdir -p /etc/systemd/system/docker.service.d
cat >/etc/systemd/system/docker.service.d/10-immich-mounts.conf <<EOF
[Unit]
RequiresMountsFor=${PGDATA_MOUNT_VAL} ${NFS_DATA_MOUNT_VAL} ${NFS_CACHE_MOUNT_VAL}
EOF
systemctl daemon-reload
systemctl enable --now docker

echo "==> [7/7] Creating ${REMOTE_DIR_VAL} directory tree..."
mkdir -p \
  "${REMOTE_DIR_VAL}/config/nginx" \
  "${REMOTE_DIR_VAL}/ssl" \
  "${REMOTE_DIR_VAL}/cache" \
  "${REMOTE_DIR_VAL}/model-cache"

if id "${VM_USER_VAL}" >/dev/null 2>&1; then
  chown -R "${VM_USER_VAL}:${VM_USER_VAL}" \
    "${REMOTE_DIR_VAL}/config" \
    "${REMOTE_DIR_VAL}/ssl" \
    "${REMOTE_DIR_VAL}/cache" \
    "${REMOTE_DIR_VAL}/model-cache"
  chown "${VM_USER_VAL}:${VM_USER_VAL}" "${REMOTE_DIR_VAL}"
fi
chmod 750 "${REMOTE_DIR_VAL}/ssl"

echo "==> Host bootstrap complete on $(hostname)."
