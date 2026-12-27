#!/usr/bin/env bash
# Multi-user macOS CLI wrapper for importing Google Photos Takeout archives into Immich
# using immich-go (v0.32.0+). Never stores API keys on disk or in Git.
set -euo pipefail

SERVER="http://immich.altmeyer.local:2283"
SOURCE_DIR=""
USER_LABEL=""
DRY_RUN=0
PAUSE_JOBS="true"
INCLUDE_UNMATCHED="false"
CONCURRENCY=4
NO_UI=0
ASSUME_YES=0

usage() {
  cat <<EOF
Usage: $(basename "$0") --user <label> --source <dir> [options]

Imports ALL Google Photos Takeout .zip archives from <dir> into an Immich user account
in a single immich-go invocation so split .json sidecars match across archives.

Required:
  --user <email|label>   Target Immich account email (e.g. rogerio@altmeyer.com.br) or label.
                         When an email containing '@' is provided, it is verified against /api/users/me.
  --source <dir>         Directory containing takeout-*.zip archives (all zips passed together).

Options:
  --server <url>         Immich server URL (default: ${SERVER}).
  --dry-run              Simulate import without uploading anything.
  --no-pause-jobs        Do not pause Immich background jobs (required for non-admin API keys).
  --include-unmatched    Also import media files missing a JSON sidecar.
  --concurrency <n>      Parallel upload tasks (default: ${CONCURRENCY}, range 1-20).
  --no-ui                Disable interactive TUI for plain streaming logs.
  --yes                  Skip interactive confirmation prompt.
  -h, --help             Show this help.

Environment:
  IMMICH_IMPORT_API_KEY  Optional temporary API key (if omitted, you are prompted securely).
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)
      [[ $# -ge 2 ]] || { echo "ERROR: --user requires a value" >&2; exit 1; }
      USER_LABEL="$2"; shift 2
      ;;
    --source)
      [[ $# -ge 2 ]] || { echo "ERROR: --source requires a directory" >&2; exit 1; }
      SOURCE_DIR="$2"; shift 2
      ;;
    --server)
      [[ $# -ge 2 ]] || { echo "ERROR: --server requires a URL" >&2; exit 1; }
      SERVER="$2"; shift 2
      ;;
    --dry-run) DRY_RUN=1; shift ;;
    --no-pause-jobs) PAUSE_JOBS="false"; shift ;;
    --include-unmatched) INCLUDE_UNMATCHED="true"; shift ;;
    --concurrency)
      [[ $# -ge 2 ]] || { echo "ERROR: --concurrency requires a number" >&2; exit 1; }
      CONCURRENCY="$2"; shift 2
      ;;
    --no-ui) NO_UI=1; shift ;;
    --yes) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

if [[ -z "${USER_LABEL}" || -z "${SOURCE_DIR}" ]]; then
  echo "ERROR: Both --user and --source are required." >&2
  usage >&2
  exit 1
fi

if [[ ! -d "${SOURCE_DIR}" ]]; then
  echo "ERROR: Source directory does not exist: ${SOURCE_DIR}" >&2
  exit 1
fi

# Locate immich-go binary
IMMICH_GO_BIN=""
if command -v immich-go >/dev/null 2>&1; then
  IMMICH_GO_BIN="$(command -v immich-go)"
elif [[ -x "${HOME}/.local/bin/immich-go" ]]; then
  IMMICH_GO_BIN="${HOME}/.local/bin/immich-go"
else
  echo "ERROR: immich-go not found. Install it first with:" >&2
  echo "       bash scripts/google-photos-import/install-immich-go.sh" >&2
  exit 1
fi

# Collect all takeout-*.zip (falling back to *.zip) so split JSON sidecars match across zips
ZIP_FILES=()
shopt -s nullglob
for f in "${SOURCE_DIR}"/takeout-*.zip; do
  ZIP_FILES+=("$f")
done
if [[ "${#ZIP_FILES[@]}" -eq 0 ]]; then
  for f in "${SOURCE_DIR}"/*.zip; do
    ZIP_FILES+=("$f")
  done
fi
shopt -u nullglob

if [[ "${#ZIP_FILES[@]}" -eq 0 ]]; then
  echo "ERROR: No .zip files found in ${SOURCE_DIR}." >&2
  exit 1
fi

# Prompt securely for API key if not provided via env
API_KEY="${IMMICH_IMPORT_API_KEY:-}"
if [[ -z "${API_KEY}" ]]; then
  read -rsp "Paste TEMPORARY Immich API Key for user '${USER_LABEL}' (input hidden): " API_KEY
  echo ""
fi
if [[ -z "${API_KEY}" ]]; then
  echo "ERROR: API key cannot be empty." >&2
  exit 1
fi

# Verify Immich server reachability and authenticated target user BEFORE touching anything
echo "==> Checking Immich server at ${SERVER}..."
curl -sf --max-time 5 "${SERVER}/api/server/ping" >/dev/null || {
  echo "ERROR: Cannot reach ${SERVER}/api/server/ping" >&2
  exit 1
}

ME_JSON="$(curl -sf --max-time 10 -H "x-api-key: ${API_KEY}" "${SERVER}/api/users/me")" || {
  echo "ERROR: API key rejected by ${SERVER}/api/users/me (check key & 'user.read' permission)." >&2
  exit 1
}

TARGET_INFO="$(printf '%s' "${ME_JSON}" | python3 -c 'import sys, json; d=json.load(sys.stdin); print("{} <{}> (admin={})".format(d.get("name", "?"), d.get("email", "?"), d.get("isAdmin", False)))')"
AUTH_EMAIL="$(printf '%s' "${ME_JSON}" | python3 -c 'import sys, json; print(json.load(sys.stdin).get("email","").lower())')"

if [[ "${USER_LABEL}" == *"@"* ]]; then
  EXPECTED_EMAIL="$(printf '%s' "${USER_LABEL}" | tr '[:upper:]' '[:lower:]')"
  if [[ "${AUTH_EMAIL}" != "${EXPECTED_EMAIL}" ]]; then
    echo "ERROR: API key belongs to '${AUTH_EMAIL}', NOT expected user '${EXPECTED_EMAIL}'! Aborting." >&2
    exit 1
  fi
fi

TOTAL_SIZE="$(du -shc "${ZIP_FILES[@]}" | tail -n1 | awk '{print $1}')"
echo ""
echo "=================================================================="
echo "  Google Photos Takeout -> Immich Import Plan"
echo "=================================================================="
echo "  Server           : ${SERVER}"
echo "  Label            : ${USER_LABEL}"
echo "  Authenticated as : ${TARGET_INFO}"
echo "  Source dir       : ${SOURCE_DIR}"
echo "  Archives found   : ${#ZIP_FILES[@]} zip(s) (total ~${TOTAL_SIZE})"
echo "  Mode             : $([[ "${DRY_RUN}" -eq 1 ]] && echo "DRY-RUN (no uploads)" || echo "LIVE IMPORT")"
echo "  Pause jobs       : ${PAUSE_JOBS}"
echo "  Include unmatched: ${INCLUDE_UNMATCHED}"
echo "  Concurrency      : ${CONCURRENCY}"
echo "=================================================================="

if [[ "${DRY_RUN}" -eq 0 && "${ASSUME_YES}" -eq 0 ]]; then
  read -r -p "Proceed with LIVE import into ${TARGET_INFO}? [y/N]: " CONFIRM
  if [[ "${CONFIRM}" != "y" && "${CONFIRM}" != "Y" ]]; then
    echo "Aborted by user."
    exit 0
  fi
fi

CMD=(
  "${IMMICH_GO_BIN}" upload from-google-photos
  "--server=${SERVER}"
  "--api-key=${API_KEY}"
  "--concurrent-tasks=${CONCURRENCY}"
  "--pause-immich-jobs=${PAUSE_JOBS}"
  "--include-archived=true"
  "--include-trashed=false"
  "--include-partner=true"
  "--include-unmatched=${INCLUDE_UNMATCHED}"
  "--on-errors=continue"
)

if [[ "${DRY_RUN}" -eq 1 ]]; then
  CMD+=("--dry-run")
fi
if [[ "${NO_UI}" -eq 1 ]]; then
  CMD+=("--no-ui")
fi
CMD+=("${ZIP_FILES[@]}")

echo "==> Starting immich-go..."
set +e
if [[ "$(uname -s)" == "Darwin" ]] && command -v caffeinate >/dev/null 2>&1; then
  caffeinate -dimsu "${CMD[@]}"
else
  "${CMD[@]}"
fi
RC=$?
set -e

echo ""
echo "=================================================================="
if [[ "${RC}" -eq 0 ]]; then
  echo "  immich-go finished cleanly (exit 0)."
else
  echo "  immich-go exited with status ${RC}. You can safely re-run — SHA-1 deduplication resumes."
fi
if [[ "${DRY_RUN}" -eq 0 ]]; then
  echo "  SECURITY REMINDER: Revoke the temporary API key in Immich UI"
  echo "  (Account Settings -> API Keys) once verification is complete!"
fi
echo "=================================================================="
exit "${RC}"
