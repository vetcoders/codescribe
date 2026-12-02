#!/bin/bash
# Codescribe model download script
# Puts a runtime-verified Whisper model in the Hugging Face cache.
#
# The default model is LibraxisAI/whisper-large-v3-turbo-mlx-q8: one repository with
# config, tokenizer, mel filters and MLX Q8 weights. It is fetched by the app's own downloader
# (the code behind Settings → Dictation), which writes the hub layout that
# `hf cache ls` lists, so no hf CLI is needed for it. The cache is the one hf
# itself uses: CODESCRIBE_HF_CACHE, HF_HUB_CACHE, HUGGINGFACE_HUB_CACHE,
# HF_HOME/hub, otherwise ~/.cache/huggingface/hub.
#
# CODESCRIBE_EMBED_MODEL=<owner/repo> selects another repository instead; that
# one is fetched with the hf CLI. CODESCRIBE_EMBED_MODEL=<directory> is checked
# and used as it is.
#
# Usage:
#   ./scripts/download-model.sh
#   HF_TOKEN=hf_xxx ./scripts/download-model.sh   # gated repositories
#
# 𝚅𝚒𝚋𝚎𝚌𝚛𝚊𝚏𝚝𝚎𝚍. with AI Agents by Vetcoders (c)2024-2026 LibraxisAI

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WHISPER_VALIDATOR="$ROOT_DIR/scripts/validate-whisper-model.sh"
TILDE_PREFIX="$(printf '\176/')"
EMBED_MODEL_VALUE="${CODESCRIBE_EMBED_MODEL:-}"
if [[ "$EMBED_MODEL_VALUE" == "$TILDE_PREFIX"* ]]; then
    EMBED_MODEL_VALUE="$HOME/${EMBED_MODEL_VALUE:2}"
fi

is_hf_repo_id() {
    [[ "$1" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]
}

looks_like_local_path() {
    [[ "$1" == /* || "$1" == ./* || "$1" == ../* ]]
}

# Configuration
DEFAULT_REPO="LibraxisAI/whisper-large-v3-turbo-mlx-q8"
MODEL_REPO="${EMBED_MODEL_VALUE:-$DEFAULT_REPO}"

# If CODESCRIBE_EMBED_MODEL points to a local path, skip download.
if [[ -n "$EMBED_MODEL_VALUE" ]] && [[ -d "$EMBED_MODEL_VALUE" ]]; then
    if "$WHISPER_VALIDATOR" "$EMBED_MODEL_VALUE"; then
        echo "✓ Whisper model found at $EMBED_MODEL_VALUE (local path). Skipping download."
        exit 0
    fi
    echo "ERROR: CODESCRIBE_EMBED_MODEL is not a valid Whisper bundle: $EMBED_MODEL_VALUE" >&2
    exit 1
fi

# An explicit path must never be passed to `hf download` as a repository id.
if [[ -n "$EMBED_MODEL_VALUE" ]] && looks_like_local_path "$MODEL_REPO"; then
    echo "ERROR: CODESCRIBE_EMBED_MODEL local path does not exist: $MODEL_REPO" >&2
    exit 1
fi

# A plain model alias means the default model; only owner/repo selects another.
if ! is_hf_repo_id "$MODEL_REPO"; then
    MODEL_REPO="$DEFAULT_REPO"
fi

MODEL_NAME="${MODEL_REPO##*/}"

echo "═══════════════════════════════════════════════════════════"
echo "  Codescribe Model Download"
echo "═══════════════════════════════════════════════════════════"
echo "  Model:  ${MODEL_NAME}"
echo "  Source: https://huggingface.co/${MODEL_REPO}"
echo "───────────────────────────────────────────────────────────"

if [[ "$MODEL_REPO" == "$DEFAULT_REPO" ]]; then
    # The runtime's own downloader: it fetches nothing when the default model
    # is already usable, verifies every file, and prints where the model is.
    echo ""
    echo "▶ Downloading into the Hugging Face cache (about 0.9 GB)..."
    echo ""
    MODEL_SNAPSHOT=$("$WHISPER_VALIDATOR" --download)
    if [[ -z "$MODEL_SNAPSHOT" || "$MODEL_SNAPSHOT" == *$'\n'* || ! -d "$MODEL_SNAPSHOT" ]]; then
        echo "ERROR: the download did not return one model directory for $MODEL_REPO" >&2
        exit 1
    fi
else
    HF_BIN="$("$ROOT_DIR/scripts/ensure-hf-cli.sh")"

    # Check authentication
    echo ""
    if [ -n "${HF_TOKEN:-}" ]; then
        echo "▶ Using HF_TOKEN from environment"
        export HF_TOKEN="$HF_TOKEN"
    elif "$HF_BIN" auth whoami &>/dev/null; then
        echo "▶ Using cached HuggingFace credentials"
    else
        echo "⚠ No HuggingFace authentication found"
        if [[ "${CI:-}" == "true" || ! -t 0 ]]; then
            # Non-interactive (CI or no TTY): never block on a prompt. A public
            # model downloads without auth; a gated one needs HF_TOKEN, in
            # which case the download below fails clearly.
            echo "  Non-interactive mode: proceeding without auth."
            echo "  If the model is gated, set HF_TOKEN=hf_xxx and re-run."
        else
            echo ""
            echo "  For gated models, you need to authenticate:"
            echo "    1. Create token at https://huggingface.co/settings/tokens"
            echo "    2. Run: hf auth login"
            echo "    3. Or set: export HF_TOKEN=hf_xxx"
            echo ""
            read -p "  Continue without auth? (y/n) " -n 1 -r
            echo
            if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                exit 1
            fi
        fi
    fi

    echo ""
    echo "▶ Downloading model (HF cache)..."
    echo "  This may take a few minutes..."
    echo ""

    MODEL_SNAPSHOT=$("$HF_BIN" download "$MODEL_REPO" --quiet)
    if [[ -z "$MODEL_SNAPSHOT" || "$MODEL_SNAPSHOT" == *$'\n'* || ! -d "$MODEL_SNAPSHOT" ]]; then
        echo "ERROR: hf download did not return one snapshot directory for $MODEL_REPO" >&2
        exit 1
    fi
    "$WHISPER_VALIDATOR" "$MODEL_SNAPSHOT"
fi

echo ""
echo "═══════════════════════════════════════════════════════════"
echo "  Download Complete!"
echo "═══════════════════════════════════════════════════════════"
echo "  Model: $MODEL_SNAPSHOT"
echo ""
echo "  Model ready for use with Codescribe."
echo "───────────────────────────────────────────────────────────"
