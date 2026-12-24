#!/usr/bin/env bash
# Native macOS Apple Silicon (CoreML) wrapper for immich-machine-learning.
# Executed by LaunchAgent com.altmeyer.immich-ml.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

ML_BASE_DIR="${IMMICH_ML_DIR:-${HOME}/services/immich-ml}"
ML_APP_DIR="${ML_BASE_DIR}/repo/machine-learning"

export MACHINE_LEARNING_HOST="${MACHINE_LEARNING_HOST:-0.0.0.0}"
export MACHINE_LEARNING_PORT="${MACHINE_LEARNING_PORT:-3003}"
export MACHINE_LEARNING_CACHE_FOLDER="${MACHINE_LEARNING_CACHE_FOLDER:-${HOME}/.cache/immich-ml}"
export MACHINE_LEARNING_MODEL_TTL="${MACHINE_LEARNING_MODEL_TTL:-600}"
export MACHINE_LEARNING_WORKERS="${MACHINE_LEARNING_WORKERS:-1}"
export MACHINE_LEARNING_PRELOAD__CLIP__TEXTUAL="${MACHINE_LEARNING_PRELOAD__CLIP__TEXTUAL:-}"

mkdir -p "${MACHINE_LEARNING_CACHE_FOLDER}"
cd "${ML_APP_DIR}"

exec uv run gunicorn immich_ml.main:app \
  -k immich_ml.config.CustomUvicornWorker \
  -w "${MACHINE_LEARNING_WORKERS}" \
  -b "${MACHINE_LEARNING_HOST}:${MACHINE_LEARNING_PORT}" \
  -t 120 \
  --log-level info
