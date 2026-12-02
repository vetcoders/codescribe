#!/bin/bash
# Ensure required models are present for embedding.
# - Whisper (default: LibraxisAI/whisper-large-v3-turbo-mlx-q8 in the HF cache; an existing
#   bundle in the models directory counts too, as the runtime resolver decides)
# - Embedder (default: sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WHISPER_VALIDATOR="$ROOT_DIR/scripts/validate-whisper-model.sh"
TILDE_PREFIX="$(printf '\176/')"
EMBED_MODEL_VALUE="${CODESCRIBE_EMBED_MODEL:-}"
if [[ "$EMBED_MODEL_VALUE" == "$TILDE_PREFIX"* ]]; then
  EMBED_MODEL_VALUE="$HOME/${EMBED_MODEL_VALUE:2}"
fi

valid_whisper_bundle() {
  "$WHISPER_VALIDATOR" "$1"
}

is_hf_repo_id() {
  [[ "$1" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]
}

looks_like_local_path() {
  [[ "$1" == /* || "$1" == ./* || "$1" == ../* ]]
}

# Prefer explicit path override for Whisper
if [[ -n "${CODESCRIBE_MODEL_PATH:-}" ]]; then
  if valid_whisper_bundle "$CODESCRIBE_MODEL_PATH"; then
    echo "✓ Whisper model found via CODESCRIBE_MODEL_PATH (${CODESCRIBE_MODEL_PATH})"
    WHISPER_OK=1
  else
    echo "⚠ CODESCRIBE_MODEL_PATH is not a valid Whisper bundle; continuing with product model" >&2
  fi
fi

# If embed model points to a local directory, treat as satisfied.
if [[ -z "${WHISPER_OK:-}" && -n "$EMBED_MODEL_VALUE" ]]; then
  if [[ -d "$EMBED_MODEL_VALUE" ]]; then
    if valid_whisper_bundle "$EMBED_MODEL_VALUE"; then
      echo "✓ Whisper model found via CODESCRIBE_EMBED_MODEL ($EMBED_MODEL_VALUE)"
      WHISPER_OK=1
    else
      echo "ERROR: CODESCRIBE_EMBED_MODEL is not a valid Whisper bundle: $EMBED_MODEL_VALUE" >&2
      exit 1
    fi
  elif looks_like_local_path "$EMBED_MODEL_VALUE"; then
    echo "ERROR: CODESCRIBE_EMBED_MODEL local path does not exist: $EMBED_MODEL_VALUE" >&2
    exit 1
  fi
fi

# Cache search paths (mirrors core/build.rs)
CACHE_DIRS=()
[[ -n "${CODESCRIBE_HF_CACHE:-}" ]] && CACHE_DIRS+=("$CODESCRIBE_HF_CACHE")
[[ -n "${HUGGINGFACE_HUB_CACHE:-}" ]] && CACHE_DIRS+=("$HUGGINGFACE_HUB_CACHE")
[[ -n "${HF_HUB_CACHE:-}" ]] && CACHE_DIRS+=("$HF_HUB_CACHE")
[[ -n "${HF_HOME:-}" ]] && CACHE_DIRS+=("$HF_HOME/hub")
CACHE_DIRS+=("$HOME/.cache/huggingface/hub")
CACHE_DIRS+=("$HOME/.codescribe/embeddings" "$HOME/.codescribe/embeddings/hub")

repo_dir() {
  local repo="$1"
  echo "models--${repo//\//--}"
}

has_snapshot_with_files() {
  local repo="$1"; shift
  local required=("$@")
  for base in "${CACHE_DIRS[@]}"; do
    local dir
    dir="$base/$(repo_dir "$repo")/snapshots"
    [[ -d "$dir" ]] || continue
    for snap in "$dir"/*; do
      [[ -d "$snap" ]] || continue
      local ok=1
      for f in "${required[@]}"; do
        if [[ "$f" == "__ANY_SAFETENSORS__" ]]; then
          compgen -G "$snap"/*.safetensors >/dev/null || ok=0
        else
          [[ -f "$snap/$f" ]] || ok=0
        fi
      done
      if [[ "$ok" -eq 1 ]]; then
        return 0
      fi
    done
  done
  return 1
}

has_valid_whisper_snapshot() {
  local repo="$1"
  for base in "${CACHE_DIRS[@]}"; do
    local dir
    dir="$base/$(repo_dir "$repo")/snapshots"
    [[ -d "$dir" ]] || continue
    for snap in "$dir"/*; do
      [[ -d "$snap" ]] || continue
      # Cache probing is intentionally quiet: invalid snapshots are expected
      # candidates, and ensure_repo prints the actionable aggregate status.
      if valid_whisper_bundle "$snap" >/dev/null 2>&1; then
        return 0
      fi
    done
  done
  return 1
}

ensure_repo() {
  local name="$1"; shift
  local repo="$1"; shift
  local required=("$@")

  if [[ "$name" == "Whisper" ]] && has_valid_whisper_snapshot "$repo"; then
    echo "✓ ${name} cached (${repo})"
    return 0
  elif [[ "$name" != "Whisper" ]] && has_snapshot_with_files "$repo" "${required[@]}"; then
    echo "✓ ${name} cached (${repo})"
    return 0
  fi

  echo "▶ ${name} not found in cache; downloading (${repo})..."
  if [[ "$name" == "Whisper" ]]; then
    "$ROOT_DIR/scripts/download-model.sh"
  else
    "$ROOT_DIR/scripts/download-embedder.sh"
  fi
}

DEFAULT_WHISPER_REPO="LibraxisAI/whisper-large-v3-turbo-mlx-q8"
WHISPER_REPO="$DEFAULT_WHISPER_REPO"
if [[ -n "$EMBED_MODEL_VALUE" ]] && is_hf_repo_id "$EMBED_MODEL_VALUE"; then
  WHISPER_REPO="$EMBED_MODEL_VALUE"
fi
EMBEDDER_REPO="${CODESCRIBE_EMBEDDER_REPO:-sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2}"

# If CODESCRIBE_MODEL_PATH already satisfied, skip Whisper cache check
if [[ "${WHISPER_OK:-0}" -ne 1 ]]; then
  if [[ "$WHISPER_REPO" == "$DEFAULT_WHISPER_REPO" ]]; then
    # The runtime resolver is the one judge of "the default model is ready":
    # the HF cache first, then the models directory.
    if RESOLVED_MODEL=$(CODESCRIBE_MODEL_PATH="" "$WHISPER_VALIDATOR" --resolve 2>/dev/null); then
      echo "✓ Whisper ready ($RESOLVED_MODEL)"
    else
      echo "▶ Whisper not found; downloading it into the HF cache..."
      "$ROOT_DIR/scripts/download-model.sh"
      CODESCRIBE_MODEL_PATH="" "$WHISPER_VALIDATOR" --resolve >/dev/null
    fi
  else
    ensure_repo "Whisper" "$WHISPER_REPO" config.json tokenizer.json __ANY_SAFETENSORS__
  fi
fi

ensure_repo "Embedder" "$EMBEDDER_REPO" config.json tokenizer.json model.safetensors
