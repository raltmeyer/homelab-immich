#!/usr/bin/env bash
# Native macOS Apple Silicon (CoreML) wrapper for immich-machine-learning (v4.x).
# Executed by LaunchAgent com.altmeyer.immich-ml.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

ML_BASE_DIR="${IMMICH_ML_DIR:-${HOME}/services/immich-ml}"
ML_APP_DIR="${ML_BASE_DIR}/repo/machine-learning"

# Immich v4 entrypoint reads IMMICH_HOST / IMMICH_PORT (keep legacy fallback vars compatible).
export IMMICH_HOST="${IMMICH_HOST:-${MACHINE_LEARNING_HOST:-0.0.0.0}}"
export IMMICH_PORT="${IMMICH_PORT:-${MACHINE_LEARNING_PORT:-3003}}"
export MACHINE_LEARNING_CACHE_FOLDER="${MACHINE_LEARNING_CACHE_FOLDER:-${HOME}/.cache/immich-ml}"
export HF_HOME="${HF_HOME:-${MACHINE_LEARNING_CACHE_FOLDER}/hf-cache}"
export MACHINE_LEARNING_MODEL_TTL="${MACHINE_LEARNING_MODEL_TTL:-600}"
export MACHINE_LEARNING_WORKERS="${MACHINE_LEARNING_WORKERS:-1}"

# Ensure empty preload env vars are never exported (v4 raises ValueError on empty string '')
unset MACHINE_LEARNING_PRELOAD__CLIP__TEXTUAL

mkdir -p "${MACHINE_LEARNING_CACHE_FOLDER}" "${HF_HOME}"
cd "${ML_APP_DIR}"

# Run uvicorn directly (single-process, no Gunicorn fork()).
# On macOS, Gunicorn's fork() breaks XPC to MTLCompilerService for CoreMLExecutionProvider (SIGABRT).
# --no-sync prevents uv from re-syncing/installing dev packages (ruff, mypy, locust) on every boot.
exec uv run --no-sync uvicorn immich_ml.main:app \
  --host "${IMMICH_HOST}" \
  --port "${IMMICH_PORT}"
