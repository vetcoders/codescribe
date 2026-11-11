#!/bin/bash
# verify-dmg-payload.sh — fail-closed DMG payload gate
#
# Signed ≠ complete. Regression 0.13.2 (≈89 MB DMG, no MiniLM)
# passed codesign + notarize + staple. This gate is the defense class that
# refuses an incomplete public artifact.
#
# Payload contract (core/build.rs + Makefile release-codescribe):
#   slim: Silero VAD embedded; Whisper runtime; NO MiniLM
#   full: Silero + Whisper embedded;             NO MiniLM
# MiniLM left the default payload on 2026-09-18: no runtime path in the app, the
# FFI or the sidecars loads `embedder::*`, so a 471 MB weight file was shipping
# for tests and two examples. Builds that ask for it (build-dmg.sh
# --bundle-embedder) must verify with --expect-embedder, and the gate then
# checks Contents/Resources/models/embedder directly. Without the flag the gate
# refuses a bundle that carries it, so intent and artifact cannot drift apart.
#
# CONSEQUENCE, stated plainly: DMG size is no longer proof of completeness for
# slim. The 0.13.2 regression (≈85 MB) is now inside the legitimate slim range,
# so the fail-closed signal moved to structure — dylib floor (Silero must be
# embedded), required binaries, and the embedder present/absent assertion.
#
# Probe mechanism (calibrated 2026-08-04 on fixtures):
#   Silero/optional Whisper land in libcodescribe_ffi.dylib. MiniLM is a normal
#   signed app resource loaded at runtime. Hard file-presence/size checks plus
#   DMG/dylib floors are the fail-closed signal:
#     BAD 0.13.2:      dmg≈85 MB,  dylib≈29 MB  (dylib floor still catches it)
#     expected slim:    dmg≈60 MB,  dylib≈30 MB, no MiniLM
#     slim + embedder:  dmg≈501 MB, dylib≈30 MB, MiniLM≈471 MB resource
#     expected full:    dmg≈1.3 GB, dylib≈800+ MB, no MiniLM
#
# Usage:
#   ./scripts/verify-dmg-payload.sh <dmg> --variant slim|full --version X.Y.Z
#   ./scripts/verify-dmg-payload.sh <dmg> --variant slim --version X.Y.Z --skip-notary
#   SPARKLE_ED_PUBLIC_KEY=<expected> ./scripts/verify-dmg-payload.sh ...
#
# Exit: 0 = accepted; non-zero = refuse (fail-closed).
#
# 𝚅𝚒𝚋𝚎𝚌𝚛𝚊𝚏𝚝𝚎𝚍. with AI Agents by Vetcoders (c)2024-2026 LibraxisAI

set -euo pipefail

# ── Calibrated thresholds (bytes) ────────────────────────────────────────────
# The slim dylib contains code + Silero only; MiniLM has its own direct resource
# gate below. Keep a low engine-presence floor instead of forcing model bytes
# through Cargo artifacts.
# 2026-09-29: recalibrated 40 → 30 MB. The accepted, installed build 1460 and a
# fresh slim DMG share a byte-identical payload profile (Frameworks 57M with the
# 53.4M dylib, MacOS 49M, Resources 2M) yet compress to 38.7 MB, under the old
# floor. Payload truth is carried by the dylib/silero/agent-bridge proofs below;
# the size floor only catches gross truncation.
readonly SLIM_DMG_MIN=$((30 * 1024 * 1024))
readonly SLIM_WITH_EMBEDDER_DMG_MIN=$((400 * 1024 * 1024))
readonly SLIM_DYLIB_MIN=$((20 * 1024 * 1024))
# Whisper large-v3-turbo + code/Silero remains in the full dylib.
readonly FULL_DMG_MIN=$((1000 * 1024 * 1024))
readonly FULL_DYLIB_MIN=$((700 * 1024 * 1024))
readonly EMBEDDER_WEIGHTS_MIN=$((400 * 1024 * 1024))

# Soft markers (advisory + secondary). Size is primary.
readonly MARKER_MINILM='paraphrase-multilingual-MiniLM'
readonly MARKER_SILERO='silero'

DMG=""
APP_NAME="${CODESCRIBE_APP_NAME:-X9Bus}"
BUNDLE_ID="${CODESCRIBE_BUNDLE_ID:-com.vetcoders.x9bus}"
VARIANT=""
VERSION=""
EXPECTED_CHANNEL="stable"
SKIP_NOTARY=0
UNSIGNED=0
EXPECT_EMBEDDER=0
MOUNT_POINT=""
FAILED=0
FAILURES=()

usage() {
  cat <<EOF
Usage: $0 <dmg> --variant slim|full --version X.Y.Z [--skip-notary] [--unsigned]

Fail-closed payload gate for X9Bus release DMGs.

  <dmg>               Path to a release DMG; the payload must contain $APP_NAME.app
  --variant slim|full slim = Silero embedded; full = +Whisper embedded
  --version X.Y.Z     Expected CFBundleShortVersionString
  --channel stable|nightly  Expected build channel (default: stable)
  --skip-notary       Skip stapler + spctl (pre-notarization smoke)
  --unsigned          Smoke builds only (\`make dmg\`, no Developer ID): skip the
                      codesign checks as well. Requires --skip-notary. Never
                      passes a release artifact.
  --expect-embedder   Require the MiniLM app resource (builds using --bundle-embedder)

SPARKLE_ED_PUBLIC_KEY, when set, must match the non-empty SUPublicEDKey in the
mounted app. An empty bundle key is always refused.

Exit 0 only when every assert passes. Detach is always attempted (trap).
EOF
}

fail() {
  local msg="$1"
  FAILED=1
  FAILURES+=("$msg")
  echo "✗ $msg" >&2
}

ok() {
  echo "  ✓ $1"
}

human_mb() {
  # Prefer integer MB for thresholds; accept both bash arithmetic and awk.
  awk -v b="$1" 'BEGIN { printf "%.1f" , b / (1024 * 1024) }'
}

# Detach always — trap body inlined so shellcheck sees the cleanup path.
trap '
  if [[ -n "${MOUNT_POINT:-}" && -d "${MOUNT_POINT}" ]]; then
    hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null \
      || hdiutil detach "$MOUNT_POINT" -force -quiet 2>/dev/null \
      || true
    MOUNT_POINT=""
  fi
' EXIT INT TERM

# ── Args ─────────────────────────────────────────────────────────────────────
if [[ $# -lt 1 ]]; then
  usage
  exit 2
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --variant)
      VARIANT="${2:-}"
      shift 2
      ;;
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --channel)
      EXPECTED_CHANNEL="${2:-}"
      shift 2
      ;;
    --skip-notary)
      SKIP_NOTARY=1
      shift
      ;;
    --unsigned)
      UNSIGNED=1
      shift
      ;;
    --expect-embedder)
      EXPECT_EMBEDDER=1
      shift
      ;;
    --*)
      echo "Unknown option: $1" >&2
      usage
      exit 2
      ;;
    *)
      if [[ -z "$DMG" ]]; then
        DMG="$1"
        shift
      else
        echo "Unexpected argument: $1" >&2
        usage
        exit 2
      fi
      ;;
  esac
done

if [[ -z "$DMG" || -z "$VARIANT" || -z "$VERSION" ]]; then
  echo "ERROR: <dmg>, --variant, and --version are required" >&2
  usage
  exit 2
fi

case "$VARIANT" in
  slim|full) ;;
  *)
    echo "ERROR: --variant must be slim or full (got: $VARIANT)" >&2
    exit 2
    ;;
esac

case "$EXPECTED_CHANNEL" in
  stable|nightly) ;;
  *) echo "ERROR: --channel must be stable or nightly" >&2; exit 2;;
esac

if [[ $UNSIGNED -eq 1 && $SKIP_NOTARY -eq 0 ]]; then
  echo "ERROR: --unsigned is a smoke-only mode and requires --skip-notary" >&2
  exit 2
fi

if [[ ! -f "$DMG" ]]; then
  echo "ERROR: DMG not found: $DMG" >&2
  exit 2
fi

# Resolve to absolute for codesign/spctl/shasum friendliness.
if [[ "$DMG" != /* ]]; then
  DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
fi

echo "═══════════════════════════════════════════════════════════"
echo "  X9Bus DMG payload gate (fail-closed)"
echo "═══════════════════════════════════════════════════════════"
echo "  DMG:     $DMG"
echo "  Variant: $VARIANT"
echo "  Version: $VERSION"
echo "  Notary:  $([[ $SKIP_NOTARY -eq 1 ]] && echo skip || echo required)"
echo "  Codesign: $([[ $UNSIGNED -eq 1 ]] && echo "skip (unsigned smoke build)" || echo required)"
echo "───────────────────────────────────────────────────────────"

# ── 1. DMG size floor (fast pre-check) ───────────────────────────────────────
echo ""
echo "▶ DMG size floor ($VARIANT)"
DMG_BYTES=$(stat -f%z "$DMG")
case "$VARIANT" in
  slim)
    if (( EXPECT_EMBEDDER == 1 )); then
      MIN_DMG=$SLIM_WITH_EMBEDDER_DMG_MIN
    else
      MIN_DMG=$SLIM_DMG_MIN
    fi
    ;;
  full)
    MIN_DMG=$FULL_DMG_MIN
    ;;
esac
if (( DMG_BYTES < MIN_DMG )); then
  fail "DMG too small for $VARIANT: $(human_mb "$DMG_BYTES") MB < $(human_mb "$MIN_DMG") MB floor — truncated artifact, missing Whisper payload, or a --expect-embedder build without its resource"
else
  ok "DMG size $(human_mb "$DMG_BYTES") MB ≥ $(human_mb "$MIN_DMG") MB"
fi

# ── 2. SHA-256 sidecar ───────────────────────────────────────────────────────
echo ""
echo "▶ SHA-256 sidecar"
SHA_SIDE="${DMG}.sha256"
if [[ ! -f "$SHA_SIDE" ]]; then
  fail "Missing SHA-256 sidecar: $SHA_SIDE (build-dmg.sh always writes one)"
else
  # shasum -c expects the file listed inside the sidecar to be relative to cwd
  # of the check, or an absolute path. Sidecars use bare basename.
  if (
    cd "$(dirname "$DMG")"
    shasum -a 256 -c "$(basename "$SHA_SIDE")" >/dev/null 2>&1
  ); then
    ok "sha256 matches $(basename "$SHA_SIDE")"
  else
    fail "SHA-256 mismatch against $SHA_SIDE"
  fi
fi

# ── 3. codesign (DMG) ────────────────────────────────────────────────────────
echo ""
echo "▶ codesign --verify (DMG)"
if [[ $UNSIGNED -eq 1 ]]; then
  echo "  – skipped: --unsigned smoke build (never a release artifact)"
elif codesign --verify --verbose=2 "$DMG" >/dev/null 2>&1; then
  ok "DMG signature present"
else
  # Ad-hoc unsigned dev DMGs fail here — correct fail-closed for release gate.
  fail "codesign --verify failed on DMG (unsigned or invalid signature)"
fi

# ── 4. Notarization / Gatekeeper (optional skip) ─────────────────────────────
if [[ $SKIP_NOTARY -eq 0 ]]; then
  echo ""
  echo "▶ stapler validate"
  if xcrun stapler validate "$DMG" >/dev/null 2>&1; then
    ok "stapler ticket present"
  else
    fail "xcrun stapler validate failed (not stapled / not notarized)"
  fi

  echo ""
  echo "▶ spctl Gatekeeper"
  SPCTL_OUT=""
  if SPCTL_OUT=$(spctl -a -t open --context context:primary-signature -v "$DMG" 2>&1); then
    if echo "$SPCTL_OUT" | grep -qi 'accepted'; then
      ok "spctl accepted (primary-signature)"
    else
      fail "spctl did not report accepted: $SPCTL_OUT"
    fi
  else
    fail "spctl rejected DMG: $SPCTL_OUT"
  fi
else
  echo ""
  echo "▶ notarization checks skipped (--skip-notary)"
fi

# ── 5. Mount + inspect bundle ────────────────────────────────────────────────
find_expected_app_bundle() {
  local mount_point="$1"
  find "$mount_point" -maxdepth 2 -name "$APP_NAME.app" -type d -print -quit 2>/dev/null
}

echo ""
echo "▶ mount + inspect payload"
ATTACH_OUT=""
ATTACH_OUT=$(hdiutil attach -readonly -nobrowse -mountrandom /tmp "$DMG" 2>&1) || {
  fail "hdiutil attach failed: $ATTACH_OUT"
  # Cannot continue payload probes without mount.
  echo ""
  echo "═══════════════════════════════════════════════════════════"
  echo "  REFUSED — ${#FAILURES[@]} failure(s)"
  for f in "${FAILURES[@]}"; do
    echo "    • $f"
  done
  echo "═══════════════════════════════════════════════════════════"
  exit 1
}
MOUNT_POINT=$(echo "$ATTACH_OUT" | awk 'END { print $NF }')
if [[ -z "$MOUNT_POINT" || ! -d "$MOUNT_POINT" ]]; then
  fail "could not resolve mount point from hdiutil output"
  echo "  attach output: $ATTACH_OUT" >&2
  exit 1
fi
ok "mounted at $MOUNT_POINT"

APP_PATH=$(find_expected_app_bundle "$MOUNT_POINT" || true)
if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  fail "expected $APP_NAME.app bundle not found inside DMG"
else
  ok "app: $(basename "$APP_PATH")"
fi

# Version
if [[ -n "${APP_PATH:-}" ]]; then
  PLIST="$APP_PATH/Contents/Info.plist"
  if [[ ! -f "$PLIST" ]]; then
    fail "Info.plist missing at $PLIST"
  else
    BUNDLE_IDENTIFIER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST" 2>/dev/null || true)
    if [[ "$BUNDLE_IDENTIFIER" != "$BUNDLE_ID" ]]; then
      fail "CFBundleIdentifier '$BUNDLE_IDENTIFIER' does not match protected identity '$BUNDLE_ID'"
    else
      ok "CFBundleIdentifier preserves $BUNDLE_ID"
    fi

    for name_key in CFBundleName CFBundleDisplayName; do
      bundle_name=$(/usr/libexec/PlistBuddy -c "Print :$name_key" "$PLIST" 2>/dev/null || true)
      if [[ "$bundle_name" != "$APP_NAME" ]]; then
        fail "$name_key '$bundle_name' does not match $APP_NAME"
      else
        ok "$name_key == $APP_NAME"
      fi
    done

    BUNDLE_VER=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST" 2>/dev/null || true)
    if [[ -z "$BUNDLE_VER" ]]; then
      fail "CFBundleShortVersionString unreadable"
    elif [[ "$BUNDLE_VER" != "$VERSION" ]]; then
      fail "version mismatch: CFBundleShortVersionString='$BUNDLE_VER' expected='$VERSION'"
    else
      ok "CFBundleShortVersionString == $VERSION"
    fi

    UPDATE_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST" 2>/dev/null || true)
    if [[ "$UPDATE_VERSION" != "$VERSION" ]]; then
      fail "Sparkle version '$UPDATE_VERSION' must equal release version '$VERSION'"
    else
      ok "CFBundleVersion == release version $VERSION"
    fi
    SPARKLE_BUNDLE_KEY=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST" 2>/dev/null || true)
    if [[ -z "${SPARKLE_BUNDLE_KEY//[[:space:]]/}" ]]; then
      fail "SUPublicEDKey is empty or missing — Sparkle would reject every update"
    elif [[ -n "${SPARKLE_ED_PUBLIC_KEY:-}" && "$SPARKLE_BUNDLE_KEY" != "$SPARKLE_ED_PUBLIC_KEY" ]]; then
      fail "SUPublicEDKey does not match SPARKLE_ED_PUBLIC_KEY used for this release"
    else
      ok "SUPublicEDKey is non-empty${SPARKLE_ED_PUBLIC_KEY:+ and matches release input}"
    fi

    DEV_SURFACE=$(/usr/libexec/PlistBuddy -c 'Print :CSDeveloperSurface' "$PLIST" 2>/dev/null || echo 0)
    DEV_SURFACE="${DEV_SURFACE//[[:space:]]/}"
    if [[ "$DEV_SURFACE" == "1" || "$DEV_SURFACE" == "true" || "$DEV_SURFACE" == "YES" ]]; then
      fail "CSDeveloperSurface is set — Lab must not ship in a production DMG"
    else
      ok "CSDeveloperSurface is off"
    fi

    BUILD_CHANNEL=$(/usr/libexec/PlistBuddy -c 'Print :CSBuildChannel' "$PLIST" 2>/dev/null || echo stable)
    # Match BuildChannel.isNightly: trim the boundaries, preserving interior whitespace.
    BUILD_CHANNEL="${BUILD_CHANNEL#"${BUILD_CHANNEL%%[![:space:]]*}"}"
    BUILD_CHANNEL="${BUILD_CHANNEL%"${BUILD_CHANNEL##*[![:space:]]}"}"
    BUILD_CHANNEL=$(printf '%s' "$BUILD_CHANNEL" | tr '[:upper:]' '[:lower:]')
    if [[ "$BUILD_CHANNEL" == "$EXPECTED_CHANNEL" ]]; then
      ok "CSBuildChannel matches expected $EXPECTED_CHANNEL"
    else
      fail "CSBuildChannel $BUILD_CHANNEL does not match expected $EXPECTED_CHANNEL"
    fi
  fi

  # Deep codesign on the app bundle
  echo ""
  echo "▶ codesign --verify --deep --strict (app)"
  if [[ $UNSIGNED -eq 1 ]]; then
    echo "  – skipped: --unsigned smoke build (never a release artifact)"
  elif codesign --verify --deep --strict "$APP_PATH" >/dev/null 2>&1; then
    ok "app signature deep/strict OK"
  else
    fail "codesign --verify --deep --strict failed on $(basename "$APP_PATH")"
  fi

  if [[ "$SKIP_NOTARY" -eq 0 ]]; then
    echo ""
    echo "▶ stapler validate (app inside DMG)"
    if xcrun stapler validate "$APP_PATH" >/dev/null 2>&1; then
      ok "packaged app has its own notarization ticket"
    else
      fail "app inside DMG is not stapled; staple the app before packaging"
    fi
  fi

  echo ""
  echo "▶ agent bridge resource proof"
  AGENT_BRIDGE_DIR="$APP_PATH/Contents/Resources/agent-bridge"
  AGENT_BRIDGE_VERIFY=""
  if AGENT_BRIDGE_VERIFY=$(python3 - "$AGENT_BRIDGE_DIR" 2>&1 <<'PY'
import hashlib
import json
import os
import sys
from pathlib import Path, PurePosixPath

root = Path(sys.argv[1])
manifest_path = root / "manifest.json"
if not manifest_path.is_file():
    raise SystemExit("manifest.json missing")
try:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
except (OSError, json.JSONDecodeError) as error:
    raise SystemExit(f"manifest unreadable: {error}")
if manifest.get("schema") != "codescribe.agent-bridge.bundle.v1":
    raise SystemExit("wrong manifest schema")
if not str(manifest.get("bundle_version") or "").strip():
    raise SystemExit("empty bundle version")
# X9Bus installs its bus skill only as `x9bus`; `codescribe` belongs to Codescribe.app.
if manifest.get("skill") != "skills/x9bus":
    raise SystemExit(f"wrong bundled skill root: {manifest.get('skill')!r}")
entries = manifest.get("files")
if not isinstance(entries, list) or not entries:
    raise SystemExit("empty manifest file list")

listed = set()
for entry in entries:
    relative = PurePosixPath(str(entry.get("path") or ""))
    if relative.is_absolute() or ".." in relative.parts or not relative.parts:
        raise SystemExit(f"unsafe manifest path: {relative}")
    name = relative.as_posix()
    if name in listed:
        raise SystemExit(f"duplicate manifest path: {name}")
    listed.add(name)
    path = root.joinpath(*relative.parts)
    if not path.is_file() or path.is_symlink():
        raise SystemExit(f"payload file missing or symlinked: {name}")
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != entry.get("sha256"):
        raise SystemExit(f"checksum mismatch: {name}")
    if path.stat().st_size != entry.get("bytes"):
        raise SystemExit(f"size mismatch: {name}")

actual = {
    path.relative_to(root).as_posix()
    for path in root.rglob("*")
    if path.is_file() and path.relative_to(root).as_posix() != "manifest.json"
}
if actual != listed:
    raise SystemExit(f"manifest coverage mismatch: {sorted(actual ^ listed)}")
required = {
    "bin/bus-demux.py",
    "bin/codescribe",
    "bin/x9bus",
    "bin/x9say",
    "bin/cs-bus",
    "bin/cs-say",
    "skills/x9bus/SKILL.md",
    "skills/x9bus/README.md",
    "skills/x9bus/FLOW.md",
    "skills/x9bus/references/attach.md",
    "skills/x9bus/references/live-vs-seal.md",
    "skills/x9bus/examples/example-prompt.md",
}
missing = sorted(required - listed)
if missing:
    raise SystemExit(f"required bridge files missing: {missing}")
foreign = sorted(name for name in listed if name.startswith(("skills/codescribe/", "plugins/codescribe/")))
if foreign:
    raise SystemExit(f"payload ships Codescribe.app's skill or plugin: {foreign}")
if not os.access(root / "bin" / "bus-demux.py", os.X_OK):
    raise SystemExit("bus-demux.py is not executable")
print(f"v{manifest['bundle_version']} · {len(listed)} checksum-verified files")
PY
  ); then
    ok "agent bridge $AGENT_BRIDGE_VERIFY"
  else
    fail "agent bridge payload incomplete: $AGENT_BRIDGE_VERIFY"
  fi

  PUBLISHER="$APP_PATH/Contents/Resources/agent-bridge/bin/codescribe"
  if codesign --verify --strict "$PUBLISHER" >/dev/null 2>&1; then
    if [[ $UNSIGNED -eq 1 ]]; then
      # The linker's ad-hoc signature still proves the binary is intact; the
      # Developer ID team, hardened runtime flag and timestamp exist only on a
      # signed release build.
      ok "canonical publisher signature verifies (strict)"
      echo "  – publisher identity skipped: --unsigned smoke build (never a release artifact)"
    else
      PUBLISHER_SIGNATURE="$(codesign -dv --verbose=4 "$PUBLISHER" 2>&1)"
      if printf '%s\n' "$PUBLISHER_SIGNATURE" | grep -q '^TeamIdentifier=MW223P3NPX$' \
        && printf '%s\n' "$PUBLISHER_SIGNATURE" | grep -q '^Authority=Developer ID Application:' \
        && printf '%s\n' "$PUBLISHER_SIGNATURE" | grep -q 'flags=.*runtime' \
        && printf '%s\n' "$PUBLISHER_SIGNATURE" | grep -q '^Timestamp='; then
        ok "canonical publisher has its own timestamped hardened Developer ID signature"
      else
        fail "canonical publisher signature lacks the release identity, runtime or timestamp"
      fi
    fi
  else
    fail "canonical publisher strict signature verification failed"
  fi

  # Model resource payload — asserted in whichever direction the build intended.
  echo ""
  echo "▶ MiniLM app resource ($([[ "$EXPECT_EMBEDDER" == 1 ]] && echo required || echo "must be absent"))"
  EMBEDDER_DIR="$APP_PATH/Contents/Resources/models/embedder"
  EMBEDDER_WEIGHTS="$EMBEDDER_DIR/model.safetensors"
  if (( EXPECT_EMBEDDER == 1 )); then
    if [[ ! -f "$EMBEDDER_DIR/config.json" || ! -f "$EMBEDDER_DIR/tokenizer.json" || ! -f "$EMBEDDER_WEIGHTS" ]]; then
      fail "MiniLM runtime resource incomplete at Contents/Resources/models/embedder"
    else
      EMBEDDER_BYTES=$(stat -f%z "$EMBEDDER_WEIGHTS")
      if (( EMBEDDER_BYTES < EMBEDDER_WEIGHTS_MIN )); then
        fail "MiniLM weights too small: $(human_mb "$EMBEDDER_BYTES") MB < $(human_mb "$EMBEDDER_WEIGHTS_MIN") MB"
      else
        ok "MiniLM runtime resource complete ($(human_mb "$EMBEDDER_BYTES") MB weights)"
      fi
    fi
  elif [[ -e "$EMBEDDER_DIR" ]]; then
    fail "MiniLM resource present at Contents/Resources/models/embedder but this build did not ask for it — rebuild without CODESCRIBE_BUNDLE_EMBEDDER or verify with --expect-embedder"
  else
    ok "MiniLM absent, as the default payload contract requires"
  fi

  # dylib payload
  echo ""
  echo "▶ payload proof (libcodescribe_ffi.dylib, variant=$VARIANT)"
  DYLIB=$(find "$APP_PATH" -name 'libcodescribe_ffi.dylib' 2>/dev/null | head -1 || true)
  if [[ -z "$DYLIB" || ! -f "$DYLIB" ]]; then
    fail "libcodescribe_ffi.dylib missing inside app (no engine payload)"
  else
    DYLIB_BYTES=$(stat -f%z "$DYLIB")
    case "$VARIANT" in
      slim)
        MIN_DYLIB=$SLIM_DYLIB_MIN
        EXPECT_LABEL="engine code + embedded Silero"
        ;;
      full)
        MIN_DYLIB=$FULL_DYLIB_MIN
        EXPECT_LABEL="engine code + Silero + embedded Whisper"
        ;;
    esac

    if (( DYLIB_BYTES < MIN_DYLIB )); then
      fail "dylib=$(human_mb "$DYLIB_BYTES") MB < $(human_mb "$MIN_DYLIB") MB floor for $VARIANT — expected $EXPECT_LABEL"
    else
      ok "dylib size $(human_mb "$DYLIB_BYTES") MB ≥ $(human_mb "$MIN_DYLIB") MB ($VARIANT)"
    fi

    # Secondary string markers (do not pass alone; size already decided).
    # Use LC_ALL=C + grep -a so binary scan is cheap and shellcheck-clean.
    if grep -a -q -F "$MARKER_SILERO" "$DYLIB" 2>/dev/null \
      || grep -a -qi -F 'Silero' "$DYLIB" 2>/dev/null; then
      ok "silero marker present in dylib (secondary)"
    else
      # Silero is non-negotiable in build.rs; absence is hard fail.
      fail "silero marker absent from dylib (Silero VAD must always be embedded)"
    fi

    # The resolver string stays in the dylib whether or not weights ship; it is
    # informational only, never a payload assertion.
    if grep -a -q -F "$MARKER_MINILM" "$DYLIB" 2>/dev/null; then
      echo "  · note: MiniLM resolver string present in dylib (informational)"
    else
      echo "  · note: MiniLM resolver string absent from dylib (informational)"
    fi

    if [[ "$VARIANT" == "full" ]]; then
      # Whisper embed roughly triples dylib vs slim; floor already catches it.
      # Also refuse a "full" label on a slim-sized dylib that somehow cleared
      # a mis-set threshold.
      if (( DYLIB_BYTES < FULL_DYLIB_MIN )); then
        fail "full variant requires Whisper embed; dylib too small"
      else
        ok "full-variant Whisper size budget satisfied"
      fi
    fi
  fi
fi

# ── Verdict ──────────────────────────────────────────────────────────────────
echo ""
if [[ $FAILED -ne 0 ]]; then
  echo "═══════════════════════════════════════════════════════════"
  echo "  REFUSED — ${#FAILURES[@]} failure(s)"
  for f in "${FAILURES[@]}"; do
    echo "    • $f"
  done
  echo "═══════════════════════════════════════════════════════════"
  exit 1
fi

echo "═══════════════════════════════════════════════════════════"
echo "  ACCEPTED — $VARIANT payload complete for $VERSION"
echo "═══════════════════════════════════════════════════════════"
exit 0
