#!/usr/bin/env bash
# Hermetic staging/Creator lifecycle proof. Compiles only the Swift installer;
# no app build, real home-directory write, microphone or network access.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
PAYLOAD="$WORKDIR/X9Bus.app/Contents/Resources/agent-bridge"

"$ROOT/scripts/build-app.sh" --stage-agent-bridge "$PAYLOAD" 9.8.7
FIRST_MANIFEST="$(shasum -a 256 "$PAYLOAD/manifest.json" | awk '{print $1}')"

python3 - "$ROOT" "$PAYLOAD" <<'PY'
import hashlib
import json
import os
import sys
from pathlib import Path

root = Path(sys.argv[1])
payload = Path(sys.argv[2])
manifest = json.loads((payload / "manifest.json").read_text(encoding="utf-8"))
assert manifest["schema"] == "codescribe.agent-bridge.bundle.v1", manifest
assert manifest["bundle_version"] == "9.8.7", manifest
assert manifest["helper"] == "bin/bus-demux.py", manifest
assert manifest["skill"] == "skills/x9bus", manifest
import subprocess
assert manifest["helper_version"] == "9.8.7", manifest
version_line = next(line.strip() for line in (root / "skills/x9bus/SKILL.md").read_text().splitlines()
                    if line.strip().startswith("version:"))
assert manifest["skill_version"] == version_line.split(":", 1)[1].strip().strip('"'), manifest
assert manifest["source_commit"] == subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()

source_skill = root / "skills" / "x9bus"
# Staging deliberately drops these. Naming them here, rather than mirroring the
# source wholesale, is the point: an expectation derived from the source tree
# DEMANDS whatever junk the tree happens to hold, which is how a Finder dropping
# came to ship with a checksum in a signed manifest.
EXCLUDED_NAMES = {".DS_Store"}
expected = {
    f"skills/x9bus/{path.relative_to(source_skill).as_posix()}"
    for path in source_skill.rglob("*")
    if path.is_file() and path.name not in EXCLUDED_NAMES
}
expected.add("bin/bus-demux.py")
expected.update({"bin/x9bus", "bin/x9say", "bin/cs-bus", "bin/cs-say", "bin/cs-junie", "bin/bus-mcp.py",
                 "bin/bus-mcp-agent.py", "bin/bus-mcp-events.py", "bin/bus-mcp-runtime.py",
                 "bin/bus-mcp-key-store.py", "bin/bus-mcp-sessions.py"})
expected.update({
    "plugins/.claude-plugin/marketplace.json",
    "plugins/x9bus/.claude-plugin/plugin.json",
    "plugins/x9bus/.mcp.json",
    "plugins/x9bus/hooks/hooks.json",
    "plugins/x9bus/hooks/claude-code.json",
    "plugins/x9bus/hooks/session.py",
    "plugins/x9bus/hooks/pre/codescribe-omp.ts",
    "plugins/x9bus/skills/x9bus/SKILL.md",
    "plugins/.agents/plugins/marketplace.json",
    "plugins/x9bus/plugin.json",
    "plugins/x9bus/mcp.json",
    "plugins/x9bus/hooks/codex.json",
    "plugins/x9bus/scripts/openai.py",
    "plugins/x9bus/server/manifest.json",
})
expected.update({
    "plugins/x9bus/server/" + name for name in (
        "bus-demux.py", "x9bus", "x9say", "cs-bus", "cs-say", "cs-junie", "bus-mcp.py",
        "bus-mcp-agent.py", "bus-mcp-events.py", "bus-mcp-runtime.py",
        "bus-mcp-key-store.py", "bus-mcp-sessions.py",
    )
})
listed = {entry["path"] for entry in manifest["files"]}
actual = {
    path.relative_to(payload).as_posix()
    for path in payload.rglob("*")
    if path.is_file() and path != payload / "manifest.json"
}
assert listed == expected == actual, (listed ^ expected, actual ^ expected)
# `codescribe` skill and plugin names belong to Codescribe.app; X9Bus ships neither.
assert not [p for p in listed if p.startswith(("skills/codescribe/", "plugins/codescribe/"))], listed
marketplace = json.loads((payload / "plugins/.claude-plugin/marketplace.json").read_text())
assert (marketplace["name"], [p["name"] for p in marketplace["plugins"]]) == ("x9bus", ["x9bus"]), marketplace
assert json.loads((payload / "plugins/x9bus/.claude-plugin/plugin.json").read_text())["name"] == "x9bus"
assert (payload / "skills/x9bus/SKILL.md").read_text().split("\n", 2)[1] == "name: x9bus"

# Independent of every mirror above: no Finder dropping may reach the payload or
# earn a checksum in the manifest, whatever the source tree holds. Falsified by
# removing the ignore filter from stage_agent_bridge — it comes straight back.
assert not [p for p in listed if p.rsplit("/", 1)[-1] in EXCLUDED_NAMES], listed
assert not list(payload.rglob(".DS_Store")), "Finder dropping staged into payload"
for entry in manifest["files"]:
    path = payload / entry["path"]
    assert hashlib.sha256(path.read_bytes()).hexdigest() == entry["sha256"], entry
    assert path.stat().st_size == entry["bytes"], entry
assert os.access(payload / "bin" / "bus-demux.py", os.X_OK)
PY

# Re-stage over a tampered payload. The atomic update restores canonical bytes
# and produces an identical deterministic manifest.
printf 'tampered\n' >>"$PAYLOAD/bin/bus-demux.py"
"$ROOT/scripts/build-app.sh" --stage-agent-bridge "$PAYLOAD" 9.8.7
SECOND_MANIFEST="$(shasum -a 256 "$PAYLOAD/manifest.json" | awk '{print $1}')"
test "$FIRST_MANIFEST" = "$SECOND_MANIFEST"

# Destructive destinations are proven against a disposable fake checkout. If
# the guard regresses, only the temp tree can be replaced — never this repo.
FAKE_ROOT="$WORKDIR/unsafe-repo"
mkdir -p "$FAKE_ROOT/scripts" "$FAKE_ROOT/skills/x9bus"
cp "$ROOT/scripts/build-app.sh" "$FAKE_ROOT/scripts/build-app.sh"
cp "$ROOT/scripts/bus-demux.py" "$FAKE_ROOT/scripts/bus-demux.py"
cp "$ROOT/scripts/x9bus" "$ROOT/scripts/x9say" "$ROOT/scripts/cs-bus" "$ROOT/scripts/cs-say" "$ROOT/scripts/cs-junie" "$ROOT/scripts/bus-mcp.py" "$FAKE_ROOT/scripts/"
cp "$ROOT/scripts/bus-mcp-agent.py" "$ROOT/scripts/bus-mcp-events.py" "$ROOT/scripts/bus-mcp-runtime.py" "$ROOT/scripts/bus-mcp-key-store.py" "$ROOT/scripts/bus-mcp-sessions.py" "$FAKE_ROOT/scripts/"
cp -R "$ROOT/plugins" "$FAKE_ROOT/plugins"
cp "$ROOT/skills/x9bus/SKILL.md" "$FAKE_ROOT/skills/x9bus/SKILL.md"
if "$FAKE_ROOT/scripts/build-app.sh" --stage-agent-bridge "$FAKE_ROOT" 9.8.7 \
  >"$WORKDIR/unsafe-root.out" 2>"$WORKDIR/unsafe-root.err"; then
  echo "repo-root staging destination was not refused" >&2
  exit 1
fi
grep -q "refusing unsafe agent bridge destination" "$WORKDIR/unsafe-root.err"
test -f "$FAKE_ROOT/skills/x9bus/SKILL.md"

ln -s "$FAKE_ROOT/scripts/bus-demux.py" "$FAKE_ROOT/skills/x9bus/linked-helper.py"
if "$FAKE_ROOT/scripts/build-app.sh" \
  --stage-agent-bridge "$WORKDIR/symlink-payload" 9.8.7 \
  >"$WORKDIR/symlink.out" 2>"$WORKDIR/symlink.err"; then
  echo "symlinked bridge source was not refused" >&2
  exit 1
fi
grep -q "source may not contain symlinks" "$WORKDIR/symlink.err"

# The packaged helper runs after leaving the checkout: its runtime path has no
# dependency on repository-relative imports or files.
BUS="$WORKDIR/transcript-events.jsonl"
python3 - "$BUS" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    handle.write(json.dumps({
        "schema": "codescribe.transcript.v1",
        "sequence": 1,
        "session_id": "payload-test",
        "status": "transcript_sealed",
        "text": "James, payload działa.",
    }, ensure_ascii=False) + "\n")
PY
cat >"$WORKDIR/install.swift" <<'SWIFT'
import Foundation
// The installer formats one identity-aware error through the app's branding
// seam. Keep this isolated harness independent of the full SwiftUI app target.
enum AppBranding {
  static func localized(x9bus: String, codescribe: String) -> String { x9bus }
}
@main
struct Install {
  static func main() throws {
    let installer = RealAgentBridgeInstaller(
      resourceRoot: URL(fileURLWithPath: CommandLine.arguments[1]),
      homeDirectory: URL(fileURLWithPath: CommandLine.arguments[2]),
      environment: [:])
    _ = try installer.installRuntime()
  }
}
SWIFT
xcrun swiftc -swift-version 6 -warnings-as-errors \
  "$ROOT/macos/Codescribe/Services/AgentBridgeInstaller.swift" \
  "$WORKDIR/install.swift" -o "$WORKDIR/install"
"$WORKDIR/install" "$PAYLOAD" "$WORKDIR/home"
LOCAL_BIN="$WORKDIR/home/.local/bin"
test ! -L "$LOCAL_BIN/cs-bus"
test ! -L "$LOCAL_BIN/x9bus"
test ! -L "$LOCAL_BIN/cs-say"
test ! -L "$LOCAL_BIN/x9say"
test ! -e "$LOCAL_BIN/x9-bus"
test ! -e "$LOCAL_BIN/x9-say"
test -x "$LOCAL_BIN/x9bus"
test -x "$LOCAL_BIN/x9say"
test -x "$LOCAL_BIN/cs-bus"
test -x "$LOCAL_BIN/cs-say"
test -f "$LOCAL_BIN/bus-mcp.py"
test ! -x "$LOCAL_BIN/bus-mcp.py"
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | "$LOCAL_BIN/x9bus" --mcp >"$WORKDIR/native-mcp.json"
python3 - "$WORKDIR/native-mcp.json" <<'PY'
import json,sys
tools = json.load(open(sys.argv[1]))["result"]["tools"]
assert any(tool["name"] == "codescribe_wait" for tool in tools)
PY
test -f "$LOCAL_BIN/cs-junie"
test ! -L "$LOCAL_BIN/cs-junie"
"$LOCAL_BIN/cs-junie" --help | grep -q -- '--channel'
"$LOCAL_BIN/x9bus" --help | grep -q '^usage: x9bus '
"$LOCAL_BIN/x9say" --help | grep -q '^x9say TEXT'
"$LOCAL_BIN/cs-bus" --help | grep -q '^usage: cs-bus '
"$LOCAL_BIN/cs-say" --help | grep -q 'cs-say.*compatibility alias'
BEFORE_BUS_VERSION="$("$LOCAL_BIN/x9bus" --version)"
BEFORE_SAY_VERSION="$("$LOCAL_BIN/x9say" --version)"
BEFORE_LEGACY_BUS_VERSION="$("$LOCAL_BIN/cs-bus" --version)"
BEFORE_LEGACY_SAY_VERSION="$("$LOCAL_BIN/cs-say" --version)"
# Reproduce the older app's explicit replacement with a valid old-style payload.
# It ships only bus-demux.py, replacing runtime/bin and the generation receipt.
# Direct commands must survive, report their own generation and remain updatable.
cp -R "$PAYLOAD" "$WORKDIR/old-payload"
python3 - "$WORKDIR/old-payload" <<'PY'
import hashlib,json,sys
from pathlib import Path
p = Path(sys.argv[1])
for name in ('x9bus', 'x9say', 'cs-bus', 'cs-say'):
    (p/'bin'/name).unlink()
helper = p/'bin/bus-demux.py'
helper.write_text('#!/usr/bin/env python3\nprint("old app helper")\n')
m = json.loads((p/'manifest.json').read_text())
m['bundle_version'] = '1.2.3'
m.pop('helper_version', None)
m.pop('source_commit', None)
m['files'] = [f for f in m['files'] if f['path'] not in ('bin/x9bus', 'bin/x9say', 'bin/cs-bus', 'bin/cs-say')]
for f in m['files']:
    if f['path'] == 'bin/bus-demux.py':
        f['bytes'] = helper.stat().st_size
        f['sha256'] = hashlib.sha256(helper.read_bytes()).hexdigest()
(p/'manifest.json').write_text(json.dumps(m))
PY
"$WORKDIR/install" "$WORKDIR/old-payload" "$WORKDIR/home"
for name in x9bus x9say cs-bus cs-say; do
  test ! -e "$WORKDIR/home/.codescribe/agent-bridge/runtime/bin/$name"
done
OUTPUT="$(cd "$WORKDIR" && "$LOCAL_BIN/x9bus" --bus "$BUS" --name james --once)"
LEGACY_OUTPUT="$(cd "$WORKDIR" && "$LOCAL_BIN/cs-bus" --bus "$BUS" --name james --once)"
"$LOCAL_BIN/x9say" --help | grep -q -- '--provider'
"$LOCAL_BIN/x9bus" --version | grep -q '^x9bus 9.8.7+g'
"$LOCAL_BIN/x9say" --version | grep -q '^x9say 9.8.7+g'
"$LOCAL_BIN/cs-bus" --version | grep -q '^cs-bus 9.8.7+g'
"$LOCAL_BIN/cs-say" --version | grep -q '^cs-say 9.8.7+g'
test "$("$LOCAL_BIN/x9bus" --version)" = "$BEFORE_BUS_VERSION"
test "$("$LOCAL_BIN/x9say" --version)" = "$BEFORE_SAY_VERSION"
test "$("$LOCAL_BIN/cs-bus" --version)" = "$BEFORE_LEGACY_BUS_VERSION"
test "$("$LOCAL_BIN/cs-say" --version)" = "$BEFORE_LEGACY_SAY_VERSION"
"$WORKDIR/install" "$PAYLOAD" "$WORKDIR/home"
test "$("$LOCAL_BIN/x9bus" --version)" = "$BEFORE_BUS_VERSION"
python3 - "$OUTPUT" <<'PY'
import json, sys
value = json.loads(sys.argv[1])
assert value["kind"] == "seal", value
assert value["state_change_allowed"] is True, value
PY
python3 - "$LEGACY_OUTPUT" <<'PY'
import json, sys
value = json.loads(sys.argv[1])
assert value["kind"] == "seal", value
assert value["state_change_allowed"] is True, value
PY

echo "agent-bridge-payload: ok"
