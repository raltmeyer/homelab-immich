#!/usr/bin/env bash
# Installs immich-go (pinned release) locally on macOS/Linux without requiring sudo.
set -euo pipefail

IMMICH_GO_VERSION="${IMMICH_GO_VERSION:-v0.32.0}"
INSTALL_DIR="${INSTALL_DIR:-${HOME}/.local/bin}"

usage() {
  cat <<EOF
Usage: $(basename "$0") [--version <tag>] [--install-dir <dir>]

Downloads and installs immich-go (default: ${IMMICH_GO_VERSION}) into ${INSTALL_DIR}.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      [[ $# -ge 2 ]] || { echo "ERROR: --version requires a tag" >&2; exit 1; }
      IMMICH_GO_VERSION="$2"; shift 2
      ;;
    --install-dir)
      [[ $# -ge 2 ]] || { echo "ERROR: --install-dir requires a path" >&2; exit 1; }
      INSTALL_DIR="$2"; shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
done

OS="$(uname -s)"
ARCH="$(uname -m)"

case "${OS}" in
  Darwin) OS_TAG="Darwin" ;;
  Linux)  OS_TAG="Linux" ;;
  *) echo "ERROR: Unsupported OS: ${OS}" >&2; exit 1 ;;
esac

case "${ARCH}" in
  arm64|aarch64) ARCH_TAG="arm64" ;;
  x86_64|amd64)  ARCH_TAG="x86_64" ;;
  *) echo "ERROR: Unsupported architecture: ${ARCH}" >&2; exit 1 ;;
esac

ASSET="immich-go_${OS_TAG}_${ARCH_TAG}.tar.gz"
URL="https://github.com/simulot/immich-go/releases/download/${IMMICH_GO_VERSION}/${ASSET}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "==> Downloading ${URL}..."
curl -fL --progress-bar -o "${TMP_DIR}/${ASSET}" "${URL}"

echo "==> Extracting immich-go to ${INSTALL_DIR}..."
mkdir -p "${INSTALL_DIR}"
tar -C "${TMP_DIR}" -xzf "${TMP_DIR}/${ASSET}" immich-go
install -m 755 "${TMP_DIR}/immich-go" "${INSTALL_DIR}/immich-go"

if [[ "${OS}" == "Darwin" ]]; then
  xattr -d com.apple.quarantine "${INSTALL_DIR}/immich-go" 2>/dev/null || true
fi

echo "==> Installed:"
"${INSTALL_DIR}/immich-go" version || "${INSTALL_DIR}/immich-go" --version

if [[ ":${PATH}:" != *":${INSTALL_DIR}:"* ]]; then
  echo ""
  echo "NOTE: ${INSTALL_DIR} is not currently on your PATH."
  echo "      Add it to ~/.zshrc:  export PATH=\"\$HOME/.local/bin:\$PATH\""
fi
