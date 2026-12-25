#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/lib.sh
source "${SCRIPT_DIR}/lib.sh"
load_vm_config "${SCRIPT_DIR}"

DRY_RUN=0
RECONFIGURE=0
MIGRATE_TARGET=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [--dry-run] [--reconfigure] [--migrate-target]

Provisions VM ${VM_ID} (${VM_NAME}) on ${PVE_HOST} from template ${TEMPLATE_ID}
(2 disks: scsi0 OS on ${OS_STORAGE_POOL} + scsi1 DB cache=none on ${DB_STORAGE_POOL}),
and optionally migrates it to ${TARGET_PVE_NODE} (${TARGET_OS_STORAGE_POOL} + ${TARGET_DB_STORAGE_POOL}).

  --dry-run         Print exact commands without opening SSH connections or mutating Proxmox.
  --reconfigure     Update CPU/RAM/disk I/O/Cloud-Init on existing VM ${VM_ID} without cloning.
  --migrate-target  Migrate VM ${VM_ID} from ${PVE_HOST} to ${TARGET_PVE_NODE} with per-disk targetstorage.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --reconfigure)
      RECONFIGURE=1
      shift
      ;;
    --migrate-target)
      MIGRATE_TARGET=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

require_local_ssh_keys
ssh_opts_array

OS_DISK_IO_OPTS="aio=io_uring,discard=on,ssd=1,iothread=1,cache=writeback,mbps_rd=500,mbps_rd_max=2000,mbps_wr=80,mbps_wr_max=1000,iops_rd=1500,iops_rd_max=3000,iops_wr=800,iops_wr_max=2000"
DB_DISK_IO_OPTS="aio=io_uring,discard=on,ssd=1,iothread=1,cache=none,mbps_rd=500,mbps_rd_max=2000,mbps_wr=80,mbps_wr_max=1000,iops_rd=3000,iops_rd_max=6000,iops_wr=2000,iops_wr_max=4000"
DB_DISK_GB="${VM_DB_DISK_SIZE%[Gg]}"
REMOTE_PUBKEY_TMP="/tmp/immich-sshkey-${VM_ID}.pub"
VM_DESCRIPTION="Immich Photos Platform (${VM_IP} / ${PUBLIC_FQDN})"

run_pve() {
  local cmd="$1"
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run][${PVE_USER}@${PVE_HOST}] ${cmd}"
  else
    ssh "${SSH_OPTS[@]}" "${PVE_USER}@${PVE_HOST}" "${cmd}"
  fi
}

# --- Migration mode: saturn -> jupiter (source_storage:target_storage mapping) ---
if [[ "${MIGRATE_TARGET}" -eq 1 ]]; then
  TARGET_STORAGE_MAP="${OS_STORAGE_POOL}:${TARGET_OS_STORAGE_POOL},${DB_STORAGE_POOL}:${TARGET_DB_STORAGE_POOL}"
  if [[ "${DRY_RUN}" -eq 1 ]]; then
    echo "[dry-run] Verified local SSH keys: ${SSH_KEY_PATH} and ${SSH_PUBKEY_PATH}"
    run_pve "qm status ${VM_ID}"
    run_pve "qm migrate ${VM_ID} ${TARGET_PVE_NODE} --online --with-local-disks --targetstorage '${TARGET_STORAGE_MAP}'"
    echo "[dry-run] (Note: if VM ${VM_ID} is stopped, --online is omitted automatically.)"
    exit 0
  fi

  echo "==> Checking VM ${VM_ID} status on ${PVE_HOST}..."
  VM_STATE="$(run_pve "qm status ${VM_ID}")"
  ONLINE_FLAG=""
  if [[ "${VM_STATE}" == *"status: running"* ]]; then
    ONLINE_FLAG="--online"
    echo "==> VM ${VM_ID} is running; performing live migration to ${TARGET_PVE_NODE}..."
  else
    echo "==> VM ${VM_ID} is stopped; performing offline migration to ${TARGET_PVE_NODE}..."
  fi

  run_pve "qm migrate ${VM_ID} '${TARGET_PVE_NODE}' ${ONLINE_FLAG} --with-local-disks --targetstorage '${TARGET_STORAGE_MAP}'"
  echo "==> Migration complete: VM ${VM_ID} (${VM_NAME}) is now on ${TARGET_PVE_NODE}."
  exit 0
fi

# --- Provision / Reconfigure mode on saturn ---
if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[dry-run] Verified local SSH keys: ${SSH_KEY_PATH} and ${SSH_PUBKEY_PATH}"
  run_pve "qm config ${TEMPLATE_ID} >/dev/null"
  run_pve "pvesm status --storage ${OS_STORAGE_POOL} | awk 'NR>1 && \$3==\"active\" {found=1} END{exit !found}'"
  run_pve "pvesm status --storage ${DB_STORAGE_POOL} | awk 'NR>1 && \$3==\"active\" {found=1} END{exit !found}'"
  if [[ "${RECONFIGURE}" -eq 0 ]]; then
    run_pve "! qm status ${VM_ID} >/dev/null 2>&1"
    run_pve "qm clone ${TEMPLATE_ID} ${VM_ID} --name ${VM_NAME} --full 1 --storage ${OS_STORAGE_POOL}"
    run_pve "qm resize ${VM_ID} scsi0 ${VM_OS_DISK_SIZE}"
    run_pve "qm set ${VM_ID} --scsihw virtio-scsi-single --scsi1 '${DB_STORAGE_POOL}:${DB_DISK_GB},${DB_DISK_IO_OPTS}'"
  fi
  SCSI0_VOL_EXAMPLE="${OS_STORAGE_POOL}:vm-${VM_ID}-disk-0"
  SCSI1_VOL_EXAMPLE="${DB_STORAGE_POOL}:vm-${VM_ID}-disk-0"
  run_pve "qm set ${VM_ID} --scsi0 '${SCSI0_VOL_EXAMPLE},${OS_DISK_IO_OPTS}'"
  if [[ "${RECONFIGURE}" -eq 1 ]]; then
    run_pve "qm set ${VM_ID} --scsi1 '${SCSI1_VOL_EXAMPLE},${DB_DISK_IO_OPTS}'"
  fi
  echo "[dry-run] scp ${SSH_PUBKEY_PATH} -> ${PVE_USER}@${PVE_HOST}:${REMOTE_PUBKEY_TMP}"
  run_pve "qm set ${VM_ID} --scsihw virtio-scsi-single --cores ${VM_CORES} --memory ${VM_MEMORY_MB} --cpu ${VM_CPU_TYPE} --ostype l26 --onboot 1 --startup 'order=3,up=30' --agent 1 --ciuser ${VM_USER} --sshkeys ${REMOTE_PUBKEY_TMP} --ipconfig0 'ip=${VM_IP}/${VM_CIDR},gw=${VM_GW}' --nameserver ${VM_DNS} --searchdomain ${VM_SEARCHDOMAIN} --description '${VM_DESCRIPTION}' && rm -f ${REMOTE_PUBKEY_TMP}"
  run_pve "qm status ${VM_ID} | grep -q 'status: running' || qm start ${VM_ID}"
  echo "[dry-run] Wait up to 180s for SSH port 22 on ${VM_IP}"
  echo "[dry-run][${VM_USER}@${VM_IP}] cloud-init status --wait"
  exit 0
fi

echo "==> Checking template ${TEMPLATE_ID} and storage pools (${OS_STORAGE_POOL}, ${DB_STORAGE_POOL}) on ${PVE_HOST}..."
run_pve "qm config ${TEMPLATE_ID} >/dev/null"
run_pve "pvesm status --storage '${OS_STORAGE_POOL}' | awk 'NR>1 && \$3==\"active\" {found=1} END{exit !found}'"
run_pve "pvesm status --storage '${DB_STORAGE_POOL}' | awk 'NR>1 && \$3==\"active\" {found=1} END{exit !found}'"

if [[ "${RECONFIGURE}" -eq 0 ]]; then
  if run_pve "qm status ${VM_ID} >/dev/null 2>&1"; then
    echo "ERROR: VM ${VM_ID} already exists on ${PVE_HOST}. Re-run with --reconfigure to update it." >&2
    exit 1
  fi
  echo "==> Cloning template ${TEMPLATE_ID} -> VM ${VM_ID} (${VM_NAME}) on ${OS_STORAGE_POOL}..."
  run_pve "qm clone ${TEMPLATE_ID} ${VM_ID} --name '${VM_NAME}' --full 1 --storage '${OS_STORAGE_POOL}'"
  echo "==> Resizing scsi0 to ${VM_OS_DISK_SIZE}..."
  run_pve "qm resize ${VM_ID} scsi0 '${VM_OS_DISK_SIZE}'"
  echo "==> Creating dedicated ACID PostgreSQL disk scsi1 (${DB_DISK_GB}G, cache=none) on ${DB_STORAGE_POOL}..."
  run_pve "qm set ${VM_ID} --scsihw virtio-scsi-single --scsi1 '${DB_STORAGE_POOL}:${DB_DISK_GB},${DB_DISK_IO_OPTS}'"
else
  if ! run_pve "qm status ${VM_ID} >/dev/null 2>&1"; then
    echo "ERROR: VM ${VM_ID} does not exist on ${PVE_HOST}; cannot --reconfigure." >&2
    exit 1
  fi
fi

SCSI0_VOL="$(run_pve "qm config ${VM_ID} | awk -F': ' '/^scsi0:/{print \$2}' | cut -d',' -f1")"
if [[ -z "${SCSI0_VOL}" ]]; then
  echo "ERROR: Could not detect scsi0 volume for VM ${VM_ID}" >&2
  exit 1
fi
echo "==> Applying Linux OS disk I/O limits to ${SCSI0_VOL}..."
run_pve "qm set ${VM_ID} --scsi0 '${SCSI0_VOL},${OS_DISK_IO_OPTS}'"

if [[ "${RECONFIGURE}" -eq 1 ]]; then
  SCSI1_VOL="$(run_pve "qm config ${VM_ID} | awk -F': ' '/^scsi1:/{print \$2}' | cut -d',' -f1" || true)"
  if [[ -n "${SCSI1_VOL}" ]]; then
    echo "==> Applying ACID DB disk I/O limits to ${SCSI1_VOL}..."
    run_pve "qm set ${VM_ID} --scsi1 '${SCSI1_VOL},${DB_DISK_IO_OPTS}'"
  fi
fi

echo "==> Uploading SSH public key and configuring Cloud-Init + compute resources..."
scp "${SSH_OPTS[@]}" "${SSH_PUBKEY_PATH}" "${PVE_USER}@${PVE_HOST}:${REMOTE_PUBKEY_TMP}"
run_pve "qm set ${VM_ID} --scsihw virtio-scsi-single --cores ${VM_CORES} --memory ${VM_MEMORY_MB} --cpu '${VM_CPU_TYPE}' --ostype l26 --onboot 1 --startup 'order=3,up=30' --agent 1 --ciuser '${VM_USER}' --sshkeys '${REMOTE_PUBKEY_TMP}' --ipconfig0 'ip=${VM_IP}/${VM_CIDR},gw=${VM_GW}' --nameserver '${VM_DNS}' --searchdomain '${VM_SEARCHDOMAIN}' --description '${VM_DESCRIPTION}'; rm -f '${REMOTE_PUBKEY_TMP}'"

echo "==> Ensuring VM ${VM_ID} is started..."
run_pve "qm status ${VM_ID} | grep -q 'status: running' || qm start ${VM_ID}"

echo "==> Waiting for SSH on ${VM_IP}:22 (up to 180s)..."
DEADLINE=$((SECONDS + 180))
while true; do
  if ssh "${SSH_OPTS[@]}" -o BatchMode=yes "${VM_USER}@${VM_IP}" "true" >/dev/null 2>&1; then
    break
  fi
  if [[ "${SECONDS}" -ge "${DEADLINE}" ]]; then
    echo "ERROR: Timed out waiting for SSH on ${VM_USER}@${VM_IP}" >&2
    exit 1
  fi
  sleep 3
done

echo "==> Waiting for cloud-init completion on ${VM_IP}..."
ssh "${SSH_OPTS[@]}" "${VM_USER}@${VM_IP}" "cloud-init status --wait"
echo "==> Provisioning complete for VM ${VM_ID} (${VM_NAME} @ ${VM_IP}) on ${PVE_HOST}."
echo "    Next steps: make bootstrap -> make sync-secrets -> make sync-certs -> make deploy -> make migrate-jupiter"
