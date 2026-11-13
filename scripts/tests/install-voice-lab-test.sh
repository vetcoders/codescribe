#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
INSTALL="$ROOT/scripts/install-voice-lab.sh"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

export HOME="$WORKDIR/home"
mkdir -p "$HOME"

# The real installer builds the Silero probe with cargo; these cases hand it one.
printf '#!/bin/sh\n' >"$WORKDIR/vad-probe"
chmod +x "$WORKDIR/vad-probe"
export CODESCRIBE_SILERO_PROBE_SOURCE="$WORKDIR/vad-probe"

fake_git="$WORKDIR/bin"
mkdir -p "$fake_git"
cat >"$fake_git/git" <<'EOF'
#!/bin/sh
echo "unexpected git $*" >&2
exit 99
EOF
chmod +x "$fake_git/git"
export PATH="$fake_git:$PATH"

ABSENT="$WORKDIR/absent"

# No checkout, ls-remote fails → fail-closed. Force a clone path so a
# sibling voice-lab checkout on the operator machine cannot satisfy this.
cat >"$fake_git/git" <<'EOF'
#!/bin/sh
if [ "$1" = "ls-remote" ]; then
  echo "Permission denied" >&2
  exit 128
fi
echo "unexpected git $*" >&2
exit 99
EOF
set +e
out="$(
  CODESCRIBE_VOICE_LAB_SRC="$ABSENT" \
  VOICE_LAB_REPO_URL="git@github.com:vetcoders/voice-lab.git" \
    "$INSTALL" 2>&1
)"
status=$?
set -e
[[ "$status" -ne 0 ]] || { echo "expected fail without repo access, got: $out" >&2; exit 1; }
[[ "$out" == *org-closed* ]] || { echo "expected org-closed message, got: $out" >&2; exit 1; }

# Wrong repo URL → fail before clone.
set +e
out="$(
  CODESCRIBE_VOICE_LAB_SRC="$ABSENT" \
  VOICE_LAB_REPO_URL="https://github.com/octocat/Hello-World.git" \
    "$INSTALL" 2>&1
)"
status=$?
set -e
[[ "$status" -ne 0 ]] || { echo "expected fail on non-voice-lab URL, got: $out" >&2; exit 1; }
[[ "$out" == *"voice-lab repo"* ]] || { echo "expected repo-name check, got: $out" >&2; exit 1; }

# Substring "voice-lab" is not enough — attacker-controlled fork is rejected.
set +e
out="$(
  CODESCRIBE_VOICE_LAB_SRC="$ABSENT" \
  VOICE_LAB_REPO_URL="https://github.com/octocat/voice-lab.git" \
    "$INSTALL" 2>&1
)"
status=$?
set -e
[[ "$status" -ne 0 ]] || { echo "expected fail on non-org voice-lab URL, got: $out" >&2; exit 1; }
[[ "$out" == *"voice-lab repo"* ]] || { echo "expected org lock, got: $out" >&2; exit 1; }

# Unset URL: HTTPS first when gh git_protocol=https, then SSH.
probe_log="$WORKDIR/probes.log"
: >"$probe_log"
cat >"$fake_git/gh" <<'EOF'
#!/bin/sh
if [ "$1" = "config" ] && [ "$2" = "get" ] && [ "$3" = "git_protocol" ]; then
  echo https
  exit 0
fi
exit 1
EOF
chmod +x "$fake_git/gh"
cat >"$fake_git/git" <<EOF
#!/bin/sh
if [ "\$1" = "ls-remote" ]; then
  echo "\$2" >> "$probe_log"
  echo "Permission denied" >&2
  exit 128
fi
echo "unexpected git \$*" >&2
exit 99
EOF
set +e
out="$(
  CODESCRIBE_VOICE_LAB_SRC="$ABSENT" \
    "$INSTALL" 2>&1
)"
status=$?
set -e
[[ "$status" -ne 0 ]] || { echo "expected fail after both probes, got: $out" >&2; exit 1; }
[[ "$out" == *org-closed* ]] || { echo "expected org-closed after dual probe, got: $out" >&2; exit 1; }
probe_n="$(wc -l <"$probe_log" | tr -d ' ')"
https_probe="$(sed -n '1p' "$probe_log")"
ssh_probe="$(sed -n '2p' "$probe_log")"
[[ "$probe_n" == "2" ]] || { echo "expected 2 probes, got ${probe_n}: $(cat "$probe_log")" >&2; exit 1; }
[[ "$https_probe" == "https://github.com/vetcoders/voice-lab.git" ]] || {
  echo "https protocol must probe HTTPS first, got ${https_probe}" >&2
  exit 1
}
[[ "$ssh_probe" == "git@github.com:vetcoders/voice-lab.git" ]] || {
  echo "second probe must be SSH fallback, got ${ssh_probe}" >&2
  exit 1
}

# An SSH-configured host probes SSH first.
: >"$probe_log"
cat >"$fake_git/gh" <<'EOF'
#!/bin/sh
if [ "$1" = "config" ] && [ "$2" = "get" ] && [ "$3" = "git_protocol" ]; then
  echo ssh
  exit 0
fi
exit 1
EOF
set +e
out="$(
  CODESCRIBE_VOICE_LAB_SRC="$ABSENT" \
    "$INSTALL" 2>&1
)"
status=$?
set -e
[[ "$status" -ne 0 ]] || { echo "expected fail after ssh-first probes, got: $out" >&2; exit 1; }
ssh_first="$(sed -n '1p' "$probe_log")"
https_second="$(sed -n '2p' "$probe_log")"
[[ "$ssh_first" == "git@github.com:vetcoders/voice-lab.git" ]] || {
  echo "ssh protocol must probe SSH first, got ${ssh_first}" >&2
  exit 1
}
[[ "$https_second" == "https://github.com/vetcoders/voice-lab.git" ]] || {
  echo "ssh protocol second probe must be HTTPS, got ${https_second}" >&2
  exit 1
}

# Restore the fail-closed git stub used by later cases.
cat >"$fake_git/git" <<'EOF'
#!/bin/sh
if [ "$1" = "ls-remote" ]; then
  echo "Permission denied" >&2
  exit 128
fi
echo "unexpected git $*" >&2
exit 99
EOF
rm -f "$fake_git/gh"

# A checkout is accepted only as a Git root with the org origin and live
# access. This stub answers those probes for every path, like an operator
# machine with access.
cat >"$fake_git/git" <<EOF
#!/bin/sh
dir="\$PWD"
if [ "\$1" = "-C" ]; then dir="\$2"; shift 2; fi
case "\$1 \${2:-}" in
  "rev-parse --show-toplevel") (cd "\$dir" && pwd) ;;
  "remote get-url") echo "https://github.com/vetcoders/voice-lab.git" ;;
  "ls-remote "*) exit 0 ;;
  "fetch "*|"checkout "*|"merge "*) echo "git \$* in \$dir" >> "$WORKDIR/git.log" ;;
  *) echo "unexpected git \$*" >&2; exit 99 ;;
esac
EOF

make_pack() {
  local pack="$1" label="$2"
  mkdir -p "$pack/examples/operator/keys" "$pack/.git"
  printf 'x' >"$pack/server.py"
  printf '%s\n' '{"speech":{"engine":{"asr_mode":"local_power"}}}' \
    >"$pack/examples/operator/settings.json"
  cat >"$pack/setup.sh" <<EOF
#!/bin/sh
set -eu
PRODUCT="\${VOICE_LAB_PRODUCT_HOME:-\$HOME/.codescribe}"
mkdir -p "\$PRODUCT/voice-lab" "\$PRODUCT/bin" "\$HOME/.vibecrafted/secrets/codescribe"
echo ${label} > "\$PRODUCT/voice-lab/server.py"
printf '{"home": "%s", "app_support": "%s", "keychain_service": "%s"}\n' \\
  "\$PRODUCT" "\${VOICE_LAB_PRODUCT_APP_SUPPORT:-}" "\${VOICE_LAB_PRODUCT_KEYCHAIN_SERVICE:-}" \\
  > "\$PRODUCT/voice-lab/product.json"
echo '#!/bin/sh' > "\$PRODUCT/bin/voice-lab"
chmod 755 "\$PRODUCT/bin/voice-lab"
if [ -z "\${SKIP_VAD_PROBE:-}" ]; then
  [ -f "\$CODESCRIBE_SILERO_MODEL_SOURCE" ] || { echo "no Silero model handed over" >&2; exit 1; }
  cp "\$CODESCRIBE_SILERO_PROBE_SOURCE" "\$PRODUCT/bin/codescribe-vad-probe"
  echo '{}' > "\$PRODUCT/bin/codescribe-vad-probe.json"
fi
echo sparkle > "\$HOME/.vibecrafted/secrets/codescribe/sparkle-public.b64"
echo license > "\$HOME/.vibecrafted/secrets/codescribe/license-public.hex"
echo ran-setup-${label}
EOF
  chmod +x "$pack/setup.sh"
}

# A named checkout via CODESCRIBE_VOICE_LAB_SRC runs its setup.sh. App settings
# are merged by Codescribe at launch, so the installer never writes them.
pack="$WORKDIR/pack"
make_pack "$pack" named
out="$(CODESCRIBE_VOICE_LAB_SRC="$pack" "$INSTALL" 2>&1)"
[[ "$(cat "$HOME/.x9bus/voice-lab/server.py")" == named ]] || { echo "runtime not installed: $out" >&2; exit 1; }
[[ -x "$HOME/.x9bus/bin/voice-lab" ]] || { echo "launcher missing" >&2; exit 1; }
[[ "$out" == *ran-setup-named* ]] || { echo "setup.sh did not run: $out" >&2; exit 1; }
# The Lab is installed for x9bus: its identity names the x9bus home, settings
# directory and keychain service, and nothing lands in another product's home.
identity="$(cat "$HOME/.x9bus/voice-lab/product.json")"
[[ "$identity" == *"\"home\": \"$HOME/.x9bus\""* &&
  "$identity" == *"Application Support/x9bus"* &&
  "$identity" == *"app.vetcoders.x9bus"* ]] || {
  echo "Voice Lab identity is not the x9bus one: $identity" >&2
  exit 1
}
[[ ! -e "$HOME/.codescribe" ]] || { echo "installer wrote into ~/.codescribe" >&2; exit 1; }
[[ -x "$HOME/.x9bus/bin/codescribe-vad-probe" ]] || { echo "Silero probe not installed: $out" >&2; exit 1; }

# A Voice Lab that installs no Silero probe is refused: its take reports would
# show no Silero measurement.
rm -f "$HOME/.x9bus/bin/codescribe-vad-probe" "$HOME/.x9bus/bin/codescribe-vad-probe.json"
if out="$(SKIP_VAD_PROBE=1 CODESCRIBE_VOICE_LAB_SRC="$pack" "$INSTALL" 2>&1)"; then
  echo "an install without the Silero probe must fail: $out" >&2
  exit 1
fi
[[ "$out" == *"Silero WAV probe was not installed"* ]] || { echo "expected the probe refusal: $out" >&2; exit 1; }

# A Voice Lab whose setup.sh takes no product home is refused before it runs:
# it would install into another product's home.
legacy_home="$WORKDIR/home-legacy"
legacy="$WORKDIR/legacy-pack"
make_pack "$legacy" legacy
printf '#!/bin/sh\nmkdir -p "$HOME/.codescribe/voice-lab"\necho ran-setup-legacy\n' >"$legacy/setup.sh"
if out="$(HOME="$legacy_home" CODESCRIBE_VOICE_LAB_SRC="$legacy" "$INSTALL" 2>&1)"; then
  echo "a setup.sh without a product home must be refused: $out" >&2
  exit 1
fi
[[ "$out" == *"takes no product home"* && "$out" != *ran-setup-legacy* ]] || {
  echo "expected a refusal before setup.sh ran: $out" >&2
  exit 1
}
[[ ! -e "$legacy_home/.codescribe" ]] || { echo "refused install still wrote ~/.codescribe" >&2; exit 1; }
[[ ! -e "$HOME/Library/Application Support/x9bus/settings.json" ]] || {
  echo "installer must not write app settings" >&2
  exit 1
}

# Without a named checkout the Lab comes from the cache on main, even when a
# sibling checkout exists on another branch (2026-10-17: the Silero take chart
# vanished because install-app copied the sibling's feature branch).
export HOME="$WORKDIR/home-cache"
tree="$WORKDIR/tree"
mkdir -p "$tree/codescribe/scripts" "$tree/codescribe/models"
printf 'model' >"$tree/codescribe/models/silero_vad.onnx"
cp "$INSTALL" "$tree/codescribe/scripts/install-voice-lab.sh"
make_pack "$tree/voice-lab" sibling
make_pack "$HOME/.x9bus/src/voice-lab" cache
: >"$WORKDIR/git.log"
out="$("$tree/codescribe/scripts/install-voice-lab.sh" 2>&1)"
[[ "$out" == *ran-setup-cache* && "$out" != *ran-setup-sibling* ]] || {
  echo "expected the cache on main, got: $out" >&2
  exit 1
}
[[ "$out" == *"$tree/voice-lab not installed"* ]] || { echo "expected the sibling note: $out" >&2; exit 1; }
[[ "$(cat "$WORKDIR/git.log")" == *"merge --ff-only origin/main in $HOME/.x9bus/src/voice-lab"* ]] || {
  echo "cache must fast-forward to origin/main: $(cat "$WORKDIR/git.log")" >&2
  exit 1
}

# --checkout-main (make install-lab) takes the sibling's local main through the
# cache, after origin/main: committed local work installs before a push, and the
# sibling's working tree and current branch never do.
export HOME="$WORKDIR/home-checkout-main"
make_pack "$HOME/.x9bus/src/voice-lab" cache
: >"$WORKDIR/git.log"
out="$("$tree/codescribe/scripts/install-voice-lab.sh" --checkout-main 2>&1)"
[[ "$out" == *ran-setup-cache* && "$out" != *ran-setup-sibling* ]] || {
  echo "--checkout-main must install through the cache, got: $out" >&2
  exit 1
}
log="$(cat "$WORKDIR/git.log")"
[[ "$log" == *"merge --ff-only origin/main in $HOME/.x9bus/src/voice-lab"*"fetch --quiet $tree/voice-lab main in $HOME/.x9bus/src/voice-lab"*"merge --ff-only FETCH_HEAD in $HOME/.x9bus/src/voice-lab"* ]] || {
  echo "cache must take origin/main, then the checkout's main: $log" >&2
  exit 1
}
set +e
out="$(CODESCRIBE_VOICE_LAB_SRC="$pack" "$tree/codescribe/scripts/install-voice-lab.sh" --checkout-main 2>&1)"
status=$?
set -e
[[ "$status" -ne 0 && "$out" == *"installs through the cache"* ]] || {
  echo "a named checkout must refuse --checkout-main: $out" >&2
  exit 1
}
set +e
out="$("$tree/codescribe/scripts/install-voice-lab.sh" --bogus 2>&1)"
status=$?
set -e
[[ "$status" -ne 0 && "$out" == *"unknown option --bogus"* ]] || { echo "unknown options must fail: $out" >&2; exit 1; }

# Before the first install the sibling still proves org access.
export HOME="$WORKDIR/home-fresh"
mkdir -p "$HOME"
"$tree/codescribe/scripts/install-voice-lab.sh" --verify-access ||
  { echo "sibling must prove access before the cache exists" >&2; exit 1; }

echo "install-voice-lab: ok"
