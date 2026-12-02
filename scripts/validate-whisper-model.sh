#!/bin/bash
# Run the runtime-owned Whisper bundle validator, resolver or downloader for
# shell clients. --download fetches the default model into the Hugging Face
# cache and prints where it is; progress goes to stderr.

set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  echo "usage: $0 <model-directory>|--resolve|--download" >&2
  exit 2
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

cd "$ROOT_DIR"
CODESCRIBE_NO_EMBED=1 cargo run --quiet -p codescribe-core \
  --bin codescribe-whisper-validate -- "$1"
