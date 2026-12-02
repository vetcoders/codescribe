#!/bin/bash
# Hermetic regression for scripts/download-model.sh.
#
# The script owns which tool fetches which model and what it accepts back; the
# Rust tests own the download itself and the bundle validator. `cargo` and
# `hf` are therefore stand-ins that record how they were called.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/codescribe-download-model-test.XXXXXX")
export TEST_ROOT

cleanup() {
  find "$TEST_ROOT" -type f -delete 2>/dev/null || true
  find "$TEST_ROOT" -depth -type d -exec rmdir {} \; 2>/dev/null || true
}
trap cleanup EXIT

export CI=true
export HOME="$TEST_ROOT/home"
FAKE_BIN="$TEST_ROOT/bin"
export CALLS="$TEST_ROOT/calls.log"
mkdir -p "$HOME" "$FAKE_BIN"
unset CODESCRIBE_EMBED_MODEL HF_TOKEN

# Stand-in for `cargo run … --bin codescribe-whisper-validate -- <argument>`.
# Literal child-script lines intentionally defer expansion until they run.
# shellcheck disable=SC2016
printf '%s\n' \
  '#!/bin/bash' \
  'argument="${!#}"' \
  'echo "validator $argument" >> "$CALLS"' \
  'if [[ "$argument" == "--download" ]]; then' \
  '  case "${FAKE_DOWNLOAD_MODE:-valid}" in' \
  '    fail) exit 1 ;;' \
  '    empty) exit 0 ;;' \
  '    file) printf "%s\n" "$CALLS" ;;' \
  '    *) printf "%s\n" "$FAKE_MODEL_SNAPSHOT" ;;' \
  '  esac' \
  '  exit 0' \
  'fi' \
  '[[ "${FAKE_BUNDLE_VALID:-1}" == "1" ]]' \
  > "$FAKE_BIN/cargo"
# shellcheck disable=SC2016
printf '%s\n' \
  '#!/bin/bash' \
  'echo "hf $*" >> "$CALLS"' \
  'if [[ "${1:-}" == "auth" ]]; then exit 1; fi' \
  'case "${FAKE_HF_MODE:-valid}" in' \
  '  multi) printf "%s\n%s\n" "$FAKE_MODEL_SNAPSHOT" "$FAKE_MODEL_SNAPSHOT" ;;' \
  '  *) printf "%s\n" "$FAKE_MODEL_SNAPSHOT" ;;' \
  'esac' \
  > "$FAKE_BIN/hf"
chmod +x "$FAKE_BIN/cargo" "$FAKE_BIN/hf"
export PATH="$FAKE_BIN:$PATH"

export FAKE_MODEL_SNAPSHOT="$TEST_ROOT/snapshot"
mkdir -p "$FAKE_MODEL_SNAPSHOT"

run() {
  : > "$CALLS"
  "$ROOT_DIR/scripts/download-model.sh" >"$TEST_ROOT/out" 2>"$TEST_ROOT/err"
}

fail() {
  echo "download-model-test: $1" >&2
  sed 's/^/  calls: /' "$CALLS" >&2
  exit 1
}

# The default model goes through the runtime's own downloader, never `hf`.
run || fail "default download failed"
grep -qx "validator --download" "$CALLS" || fail "default model did not use the runtime downloader"
grep -q "^hf " "$CALLS" && fail "default model must not call the hf CLI"
grep -q "LibraxisAI/whisper-large-v3-turbo-mlx-q8" "$TEST_ROOT/out" || fail "default source is not named"
grep -q "Model: $FAKE_MODEL_SNAPSHOT" "$TEST_ROOT/out" || fail "model location is not reported"

# A plain alias is the default model, not a repository id.
CODESCRIBE_EMBED_MODEL=whisper-large-v3-turbo-mlx-q8 run || fail "alias download failed"
grep -qx "validator --download" "$CALLS" || fail "alias did not use the runtime downloader"

# A downloader that fails, or answers with anything but one directory, fails.
for mode in fail empty file; do
  if FAKE_DOWNLOAD_MODE="$mode" run; then
    fail "expected download mode '$mode' to fail"
  fi
done
grep -q "did not return one model directory" "$TEST_ROOT/err" || fail "missing directory error"

# Another repository is fetched with the hf CLI and validated by the runtime.
CODESCRIBE_EMBED_MODEL=owner/custom-whisper run || fail "custom repository download failed"
grep -qx "hf download owner/custom-whisper --quiet" "$CALLS" || fail "custom repository did not use hf"
grep -qx "validator $FAKE_MODEL_SNAPSHOT" "$CALLS" || fail "custom snapshot was not validated"
grep -qx "validator --download" "$CALLS" && fail "custom repository must not use the default downloader"

if CODESCRIBE_EMBED_MODEL=owner/custom-whisper FAKE_HF_MODE=multi run; then
  fail "expected an ambiguous hf answer to fail"
fi
grep -q "hf download did not return one snapshot directory" "$TEST_ROOT/err" || fail "missing hf error"

if CODESCRIBE_EMBED_MODEL=owner/custom-whisper FAKE_BUNDLE_VALID=0 run; then
  fail "expected an invalid custom snapshot to fail"
fi

# A local directory is checked and used as it is; nothing is downloaded.
CODESCRIBE_EMBED_MODEL="$FAKE_MODEL_SNAPSHOT" run || fail "local directory was refused"
grep -qx "validator $FAKE_MODEL_SNAPSHOT" "$CALLS" || fail "local directory was not validated"
grep -q -e "--download" -e "^hf " "$CALLS" && fail "local directory must not download"

if CODESCRIBE_EMBED_MODEL="$TEST_ROOT/missing" run; then
  fail "expected a missing local path to fail"
fi
grep -q "local path does not exist" "$TEST_ROOT/err" || fail "missing local path error"

echo "download-model script: PASS"
