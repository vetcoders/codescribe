#!/usr/bin/env -S python3 -E
"""Named, session-aware follower for the clean Codescribe Transcript Bus.

The helper never opens audio. It reads ``codescribe.transcript.v1`` NDJSON and
emits small agent-bridge envelopes. Product installs run it from the stable
path below, not from a source checkout::

  x9bus \
    --provider codex --session <provider-session-id> --name james --drafts --follow

``--provider`` plus ``--session`` enables a collision-safe lease, heartbeat,
and byte cursor. Re-running the same command replays unacknowledged envelopes
and resumes bus consumption. Use --ack with the same provider/session only
after the receiving conversation accepts the complete delivery.
Drafts are useful for live replies; only a ``transcript_sealed`` envelope sets
``state_change_allowed`` to true.

Exact names take precedence. A unique one-edit opening name can match a
registered recipient; competing matches produce a non-executable ambiguity
notice. The original transcript is never rewritten.

Table of contents — grep for the ``§ N.`` banner to jump to a section:

  § 1.  Schemas and constants
  § 2.  Runtime paths and environment
  § 3.  Generational bus journal
  § 4.  Installation interlock and CLI session activity
  § 5.  Names, audiences and recipient resolution
  § 6.  Event decoding and evidence normalization
  § 7.  Follower emission and delivery admission
  § 8.  Session lease, persistence and the delivery mailbox
  § 9.  Native queue wakeup
  § 10. Follower run loop
  § 11. Speech: credentials, voice profiles, TTS and playback
  § 12. Reply publication and spoken replies
  § 13. Messages: Founder typed text and agent peer text
  § 14. Channel bindings and session handover
  § 15. Status, watch and the CLI entrypoint
"""

from __future__ import annotations

import argparse
import base64
import contextlib
import copy
import ctypes
import datetime
import fcntl
import hashlib
import importlib.util
import json
import math
import os
import re
import select
import subprocess
import threading
import sys
import time
from pathlib import Path
from stat import S_ISREG
from typing import Any, Callable, Iterator
from types import SimpleNamespace

# =============================================================================
# § 1. Schemas and constants
# =============================================================================

BUS_FILENAME = "transcript-events.jsonl"
CLEAN_SCHEMA = "codescribe.transcript.v1"
#: The app has written its words here since 2026-08-27 22:36. A follower that
#: knows only CLEAN_SCHEMA sees lifecycle rows and reports nothing for a real
#: take — deaf, while looking healthy.
EVIDENCE_SCHEMA = "codescribe.transcript-evidence.v1"
#: Channel lifecycle receipts from the agent channel (open / silence seal).
#: The bridge reads them only as flush boundaries for the coverage-refused
#: safety net below; it never turns them into transcript envelopes.
CHANNEL_SESSION_SCHEMA = "codescribe.channel-session.v1"
#: Per-segment recipient ownership and seat role (`primary` vs `projection`).
CHANNEL_RECIPIENTS_SCHEMA = "codescribe.channel-recipients.v1"
#: Capture-owned publication refusal. It retires a channel document before
#: lifecycle boundaries can invoke the coverage-refused delivery net.
PUBLICATION_SCHEMA = "codescribe.transcript-publication.v1"
#: Clean lifecycle terminal. For the flush net it is the hang-up boundary:
#: a channel closed by a second digit / Fn press is not reopened (since
#: 2026-10-26 neither is one closed by silence), so no later
#: channel-session row would ever release its refused take.
SESSION_ENDED = "session_ended"
TERMINAL_SEAL = "record_ledger_terminal_seal"
DIRECT_TERMINAL = "apply_direct_transcript_terminal"
TERMINAL_PUBLICATIONS = (TERMINAL_SEAL, DIRECT_TERMINAL)
#: A ledger that refuses terminal finality (incomplete acoustic coverage or
#: pending text recovery) emits no terminal seal at all, and before this net
#: the utterance silently vanished for the agent (observed live 2026-09-29:
#: two Founder takes at 98% and 53% coverage were never delivered). The
#: flush delivers the words with ``coverage: "refused"`` and
#: ``state_change_allowed: false`` — parity with the Stop lane's degraded
#: handoff: the take is delivered but no longer allowed to certify itself.
COVERAGE_REFUSED = "refused"
#: A channel-session row stamped ``publication: controller`` comes from a
#: controller that publishes every take's closing decision itself: a closing
#: seal stamped ``closing_decision: publish``, or a publication refusal. For
#: such a session the net above never promotes a draft. On 2026-10-22 it
#: delivered take f32ff617, a 224 ms unwitnessed "Dziękuję.", because no
#: controller decision existed and the net stood in for one.
CONTROLLER_PUBLICATION = "controller"
CLOSING_PUBLISH = "publish"
INSTALL_INTERLOCK_FILENAME = "install-runtime.lock"
AGENT_TURN_LEASE_FILENAME = "agent-turn.lock"
SEALED = "transcript_sealed"
CLI_FILE_VERDICT_SOURCE = "cli_file_verdict"
LIVE_STATUSES = ("utterance_draft", "utterance_revised")
LEASE_SCHEMA = "codescribe.agent-bridge.lease.v1"
ATTACH_SCHEMA = "codescribe.agent-bridge.attach.v1"
EVENT_SCHEMA = "codescribe.agent-bridge.event.v1"
ACTIVE_NAMES_SCHEMA = "codescribe.agent-bridge.active-names.v1"
AGENT_USER_MESSAGE_SCHEMA = "codescribe.agent-user-message.v1"
# The Founder's own lane: typed words are sent from channel 10, never from the
# recipient whose mailbox carries the copy.
FOUNDER_SENDER = {"name": "founder", "channel": "10"}
CAPTURE_ATTACHMENT_SCHEMA = "codescribe.capture-attachment.v1"
CAPTURE_ATTACHMENT_COMMIT_SCHEMA = "codescribe.capture-attachment-commit.v1"
DELIVERY_CONTROL_SCHEMA = "codescribe.delivery-control.v1"
AGENT_REPLY_SCHEMA = "codescribe.agent-reply.v1"
AGENT_REPLY_PLAYBACK_SCHEMA = "codescribe.agent-reply-playback.v1"
#: A click on an agent row asks that agent's follower to bring its own
#: vc-frame pane to the Founder's focus; the app never drives the terminal.
AGENT_PANEL_FOCUS_SCHEMA = "codescribe.agent-panel-focus.v1"
AGENT_PANEL_FOCUS_RESULT_SCHEMA = "codescribe.agent-panel-focus-result.v1"
#: A request older than this is a backlog replayed after a restart, not a
#: click: executing it would yank the focus away from whatever is on screen.
PANEL_FOCUS_FRESH_SECONDS = 15.0
PANEL_FOCUS_TIMEOUT_SECONDS = 5.0
REPLY_SOURCE_SCHEMA = "codescribe.agent-reply-source.v1"
REPLY_CONTROL_SCHEMA = "codescribe.agent-reply-control.v1"
PLAYBACK_MUTE_SCHEMA = "codescribe.agent-playback-mute.v1"
BROADCAST_POLICY_SCHEMA = "codescribe.broadcast-policy.v1"
REPLY_READ_LIMIT = 32 << 20
AUDIENCE_BINDING_SCHEMA = "vc.agent-audience-binding.v1"
AUDIENCE_BINDING_FILENAME = "vc.agent-audience-binding.v1.json"
ATTACH_RECEIPT_SCHEMA = "codescribe.agent-bridge.attach-receipt.v1"
DETACH_RECEIPT_SCHEMA = "codescribe.agent-bridge.detach-receipt.v1"
AGENT_ARCHIVE_SCHEMA = "codescribe.agent-archive.v1"
TAKEOVER_RECEIPT_SCHEMA = "codescribe.agent-bridge.takeover-receipt.v1"
#: Follower states a handover reports. Only these two authorize rebinding a
#: channel; the other two mean the previous reader is still sitting on it.
HANDOVER_CLEAR_STATES = ("stopped", "not_running")
STATUS_SCHEMA = "codescribe.agent-bridge.status.v1"
LIFECYCLE_SCHEMA = "codescribe.agent-bridge.listener-lifecycle.v1"
LIFECYCLE_NOTICE_SCHEMA = "codescribe.agent-bridge.lifecycle-notice.v1"
#: Founder 2026-10-10: after two consecutive follower losses with no newly
#: received message between them, stop reconnecting and say so.
LIFECYCLE_SUSPEND_AFTER = 2
#: How often a watch looks at its follower; a loss needs two observations.
LISTENER_CHECK_SECONDS = 2.0
DEFAULT_LEASE_TTL_SECONDS = 120.0
PLAYBACK_WAIT_SECONDS = 120.0
TAKE_WAIT_SECONDS = 120.0
PLAYBACK_POLL_SECONDS = 0.5
# A hold control must reach the follower before the row's deadline releases it.
HOLD_CONTROL_MARGIN_SECONDS = 0.5
# A withdraw or revision counts only once the owner's follower has applied it.
HOLD_CONTROL_CONFIRM_SECONDS = 5.0
PLAYBACK_SCAN_SECONDS = 0.5
# A scan cut short by its budget proved nothing either way. Playback resumes the
# cursor on the next tick and stops only after this many in a row.
PLAYBACK_INCOMPLETE_SCANS_LIMIT = 3
#: Half-duplex on this Mac (Maciej, 2026-10-22: "ktoś z nas użył afplaya ... ja
#: nie używam afplaya, jak mówię"). While a reply plays, the speaking process
#: announces itself here and the app drops its channel microphone feed.
PLAYBACK_NOW_FILENAME = "agent-playback-now.json"
PLAYBACK_NOW_SCHEMA = "codescribe.agent-playback-now.v1"
#: Room tail added to the announced end of a reply.
PLAYBACK_NOW_SLACK_SECONDS = 1.0
#: The app's measured speech phase for one open channel, one file per channel.
CHANNEL_SPEECH_NOW_SCHEMA = "codescribe.channel-speech-now.v1"
#: Measured quiet an open channel needs before a reply may start into it.
PLAYBACK_QUIET_SECONDS = 1.0
DEFAULT_SPEECH_SPEED = 1.25
ASSIGN_RE = re.compile(
    r"(?i)(?:będziesz(?:\s+od)?\s+teraz|nazywam\s+cię|nazywasz\s+się|"
    r"you(?:['’]re|\s+are)|cześć|hello)\s+([A-Za-zĄĆĘŁŃÓŚŹŻąćęłńóśźż]{2,32})"
)
SAFE_LEASE_RE = re.compile(r"^[a-zA-Z0-9_-]{8,80}$")
LAST_SESSION_WAV = "last_session.wav"
BUS_PATH_ENV_KEYS = (
    "CODESCRIBE_TRANSCRIPT_BUS_PATH",
    "XDG_STATE_HOME",
    "CODESCRIBE_DATA_DIR",
)


# =============================================================================
# § 2. Runtime paths and environment
# =============================================================================


def _config_dir(env: dict[str, str]) -> Path:
    if "CODESCRIBE_DATA_DIR" in env:
        raw = env["CODESCRIBE_DATA_DIR"]
        path = Path(os.path.expanduser(raw))
        # Rust's canonicalize rejects an empty PathBuf instead of treating it
        # as cwd. Preserve that relative-path edge case exactly.
        if raw:
            try:
                return path.resolve(strict=True)
            except OSError:
                pass
        return path
    return Path.home() / ".codescribe"


def _env_path(seed_env: dict[str, str]) -> Path:
    if "CODESCRIBE_ENV_PATH" in seed_env:
        return Path(os.path.expanduser(seed_env["CODESCRIBE_ENV_PATH"]))
    return _config_dir(seed_env) / ".env"


def _parse_env_file(path: Path) -> dict[str, str]:
    try:
        canonical = path.resolve(strict=True)
        contents = canonical.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return {}

    parsed: dict[str, str] = {}
    for raw in contents.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        parsed[key.strip()] = value.strip().strip('"').strip("'")
    return parsed


def _runtime_path_env() -> dict[str, str]:
    # Config::load_with_keychain_population derives the dotenv path from the
    # process environment first, then injects non-promoted keys only when the
    # process did not already define them (an explicit empty value still wins).
    runtime_env = dict(os.environ)
    env_path = _env_path(runtime_env)
    if env_path.exists():
        file_env = _parse_env_file(env_path)
        for key in BUS_PATH_ENV_KEYS:
            if key not in runtime_env and key in file_env:
                runtime_env[key] = file_env[key]
    return runtime_env


def bus_path() -> Path:
    env = _runtime_path_env()
    explicit = env.get("CODESCRIBE_TRANSCRIPT_BUS_PATH", "").strip()
    if explicit:
        return Path(os.path.expanduser(explicit))
    xdg = env.get("XDG_STATE_HOME", "").strip()
    if xdg:
        return Path(os.path.expanduser(xdg)) / "codescribe" / BUS_FILENAME
    return _config_dir(env) / BUS_FILENAME


def install_interlock_path() -> Path:
    # The app acquires this before dotenv bootstrap. Keep the lease at one
    # process-independent per-user path so data-dir overrides cannot split the
    # installer and runtime onto different lock files.
    return Path.home() / ".codescribe" / INSTALL_INTERLOCK_FILENAME


def agent_turn_lease_path() -> Path:
    # Held shared by the app only while an agent turn streams or runs tools.
    # Same invariant directory as the runtime interlock.
    return install_interlock_path().with_name(AGENT_TURN_LEASE_FILENAME)


# =============================================================================
# § 3. Generational bus journal
# =============================================================================


def generation_sources(path: Path) -> tuple[list[dict[str, Any]], int, int, float | None]:
    """Read the single generation owner's receipt; broken links never look idle."""
    path = Path(os.path.abspath(path))
    receipt = Path(str(path) + ".generations.json")
    current = path.stat()
    if not receipt.exists():
        return ([{"path": str(path), "start": 0, "length": current.st_size,
                  "dev": current.st_dev, "ino": current.st_ino}], current.st_dev, current.st_ino, getattr(current, "st_birthtime", None))
    with receipt.open("rb") as handle:
        raw = handle.read((4 << 20) + 1)
    if len(raw) > 4 << 20:
        raise ValueError("oversized generation receipt")
    value = json.loads(raw)
    required = {"schema", "root", "stream_id", "stream_inode", "stream_dev", "stream_birthtime", "segments", "active", "pending"}
    if not isinstance(value, dict) or set(value) - {"volume_uuid"} != required or value.get("schema") != "codescribe.bus-generations.v1" or value.get("root") != str(path):
        raise ValueError("unknown generation receipt")
    volume = value.get("volume_uuid")
    if volume is not None and (not isinstance(volume, str) or re.fullmatch(
        r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", volume
    ) is None):
        raise ValueError("invalid generation volume UUID")
    segments = list(value["segments"])
    active = dict(value["active"])
    pending = value.get("pending")
    if pending is not None:
        next_generation = pending["next"]
        if (current.st_dev, current.st_ino) == (next_generation["dev"], next_generation["ino"]):
            segments.append(pending["closed"])
            active = dict(next_generation)
        elif (current.st_dev, current.st_ino) != (active["dev"], active["ino"]):
            raise ValueError("broken generation transaction")

    # A receipt does not attest that its files still exist unchanged. In a
    # pending rotation the effective set also changes when the active inode
    # changes, before the receipt itself is rewritten.
    expected = 0
    events = path.parent / "events"
    for segment in segments:
        if set(segment) != {"id", "path", "start", "length", "dev", "ino", "day", "compressed", "sha256", "superseded"}:
            raise ValueError("unknown generation segment")
        physical = Path(segment["path"])
        if not physical.is_relative_to(events) or ".." in physical.parts:
            raise ValueError("generation outside selected storage")
        meta = physical.stat()
        if (segment["start"], segment["length"], segment["dev"], segment["ino"]) != (
            expected, meta.st_size, meta.st_dev, meta.st_ino
        ):
            raise ValueError("changed closed generation")
        expected += meta.st_size
    if active["start"] != expected or (active["dev"], active["ino"]) != (current.st_dev, current.st_ino):
        raise ValueError("broken active generation")
    active.update(path=str(path), length=current.st_size)
    segments.append(active)
    return segments, value["stream_dev"], value["stream_inode"], value["stream_birthtime"]


def generation_metadata(path: Path) -> Any:
    segments, dev, ino, birth = generation_sources(path)
    # Size and mtime come from one stat of the active file. An append between
    # two stats used to pair an old size with a new mtime, which the scan read
    # as a same-size rewrite and rewound to offset zero.
    current = path.stat()
    if current.st_size:
        modified_ns = current.st_mtime_ns
    else:
        last = next((segment for segment in reversed(segments) if segment["length"]), segments[-1])
        modified_ns = Path(last["path"]).stat().st_mtime_ns
    return SimpleNamespace(st_dev=dev, st_ino=ino,
        st_size=segments[-1]["start"] + current.st_size,
        st_mode=current.st_mode, st_mtime_ns=modified_ns,
        st_birthtime=birth)


class GenerationFile:
    """Bounded ordinary open/read/seek over verified, ordered journal files."""
    def __init__(self, path: Path) -> None:
        self._handle: Any | None = None
        self._handle_segment_key: tuple[str, int, int] | None = None
        self.path = path
        self.segments, self.dev, self.ino, _ = generation_sources(path)
        self.position = 0
        self.size = self.segments[-1]["start"] + self.segments[-1]["length"]

    def close(self) -> None:
        handle = getattr(self, "_handle", None)
        if handle is not None:
            try:
                handle.close()
            except OSError:
                pass
            self._handle = None
            self._handle_segment_key = None

    def __enter__(self) -> GenerationFile:
        return self

    def __exit__(self, *_: Any) -> None:
        self.close()

    def __del__(self) -> None:
        self.close()

    def metadata(self, refresh: bool = False) -> Any:
        return generation_metadata(self.path)

    def tell(self) -> int:
        return self.position

    def seek(self, position: int, whence: int = 0) -> int:
        position = position if whence == 0 else (self.position if whence == 1 else self.size) + position
        if position < 0:
            raise ValueError("negative generation cursor")
        self.position = position
        return position

    def _segment_handle(self, segment: dict[str, Any]) -> Any:
        seg_key = (segment["path"], segment["dev"], segment["ino"])
        if self._handle is not None and self._handle_segment_key == seg_key:
            try:
                current = Path(segment["path"]).stat()
            except FileNotFoundError:
                # Resolve a moved generation through the current receipt below.
                self.close()
            else:
                if (current.st_dev, current.st_ino) != (segment["dev"], segment["ino"]):
                    self.close()
                    raise ValueError("changed generation descriptor")
        if self._handle is None or self._handle_segment_key != seg_key:
            self.close()
            try:
                self._handle = Path(segment["path"]).open("rb")
            except FileNotFoundError:
                refreshed, _, _, _ = generation_sources(self.path)
                current = next(
                    (s for s in refreshed if s.get("id") == segment.get("id") and s["start"] == segment["start"] and s["length"] == segment["length"]),
                    None,
                )
                if current is None:
                    raise ValueError("lost generation")
                segment.update(current)
                seg_key = (segment["path"], segment["dev"], segment["ino"])
                self._handle = Path(segment["path"]).open("rb")
            self._handle_segment_key = seg_key
        handle = self._handle
        # Retaining a descriptor saves open/close, not the validation: a
        # truncate must refuse even when buffered bytes are still available.
        meta = os.fstat(handle.fileno())
        if (meta.st_dev, meta.st_ino) != (segment["dev"], segment["ino"]) or meta.st_size < segment["length"]:
            self.close()
            raise ValueError("changed generation descriptor")
        return handle

    def read(self, width: int) -> bytes:
        if width < 0:
            raise ValueError("unbounded generation read refused")
        out = bytearray()
        for segment in self.segments:
            end = segment["start"] + segment["length"]
            if self.position >= end or not width:
                continue
            if self.position < segment["start"]:
                raise ValueError("generation gap")
            handle = self._segment_handle(segment)
            target = self.position - segment["start"]
            if handle.tell() != target:
                handle.seek(target)
            to_read = min(width, end - self.position)
            raw = handle.read(to_read)
            if not raw:
                raise ValueError("short generation")
            out.extend(raw)
            self.position += len(raw)
            width -= len(raw)
        return bytes(out)

    def readline(self, limit: int = 1024 * 1024 + 1) -> bytes:
        out = bytearray()
        for segment in self.segments:
            if len(out) >= limit:
                break
            end = segment["start"] + segment["length"]
            if self.position >= end:
                continue
            if self.position < segment["start"]:
                raise ValueError("generation gap")
            handle = self._segment_handle(segment)
            target = self.position - segment["start"]
            if handle.tell() != target:
                handle.seek(target)
            width = min(limit - len(out), end - self.position)
            raw = handle.readline(width)
            if not raw or (len(raw) < width and not raw.endswith(b"\n")):
                raise ValueError("short generation")
            out.extend(raw)
            self.position += len(raw)
            if raw.endswith(b"\n"):
                break
        return bytes(out)


# =============================================================================
# § 4. Installation interlock and CLI session activity
# =============================================================================


def installation_idle(
    path: Path,
    *,
    sealed_is_idle: bool = True,
    cursor: dict[str, Any] | None = None,
    bridge_root: Path | None = None,
    deadline: float | None = None,
    channel_released: Callable[[str, str], bool] | None = None,
) -> bool:
    """True when no current take is in flight.

    One microphone: the live app take is the most recently started app
    session that has not ended or sealed. Historical ``session_started``
    rows without terminals are abandoned (crash / pre-lifecycle-terminal
    buses), not a live recording — treating them as live makes every
    idle-gated caller refuse forever after the first missing end.

    CLI ``cli_file_verdict`` sessions may run while the app records and do
    not hold the install flock, so an unpaired CLI session is live — but
    only within :data:`CLI_ABANDONED_AFTER_SECONDS` of its start. A file
    transcription is bounded by its audio; a start that old with no
    terminal is a crashed CLI (a SIGPIPE-killed ``codescribe transcribe |
    head`` left exactly this residue), and, like an abandoned app start,
    it must not refuse installs forever. An unpaired CLI start whose
    ``emitted_at`` is missing or unparseable stays live: abandonment must
    be proven, not presumed.
    Channel buses from the binding file and ``buses/channel-*.jsonl`` share
    this guard. Only ``open`` holds a channel; a later state of that session
    or the open of a successor on that channel ends it, as in the channel
    consumer. A predecessor's close never ends its successor.
    Silence alone does not release it. An open channel with no receipt for
    six hours uses the CLI abandonment threshold; unknown timestamps keep
    blocking. Evidence rows refresh the session's last known activity.
    A supplied monotonic deadline limits each scan to one bounded scan slice.
    Budget expiry retains the processed prefix and refuses idle; the caller
    can resume that cursor without skipping any unread lifecycle rows.
    ``channel_released(channel, session_id)`` lets playback treat an open
    channel as idle; installation never passes it.
    """
    scan_started = time.monotonic()
    scan_deadline = (
        min(deadline, scan_started + PLAYBACK_SCAN_SECONDS)
        if deadline is not None
        else scan_started + TAKE_WAIT_SECONDS
    )
    root = bridge_root if bridge_root is not None else bridge_home()
    cursors = cursor if cursor is not None else {}
    channel_cursors = cursors.setdefault("channel_buses", {})
    try:
        path = path.expanduser().resolve(strict=False)
        root = root.expanduser().resolve(strict=False)
        paths = {path, *channel_cursors}
        discovered = set()
        for channel_bus in (root / "buses").glob("channel-*.jsonl"):
            if time.monotonic() >= scan_deadline:
                return False
            discovered.add(channel_bus)
        paths.update(discovered)
        binding_path = root / AUDIENCE_BINDING_FILENAME
        binding_identity = None
        try:
            descriptor = os.open(binding_path, os.O_RDONLY | os.O_NONBLOCK)
            with os.fdopen(descriptor, "rb") as handle:
                metadata = os.fstat(handle.fileno())
                if not S_ISREG(metadata.st_mode) or metadata.st_size > 1024 * 1024:
                    return False
                binding_identity = (
                    metadata.st_dev, metadata.st_ino, metadata.st_size, metadata.st_mtime_ns,
                )
                raw_binding = handle.read(1024 * 1024 + 1)
                if len(raw_binding) > 1024 * 1024:
                    return False
                binding = json.loads(raw_binding)
        except FileNotFoundError:
            binding = {"schema": AUDIENCE_BINDING_SCHEMA, "bindings": {}}
        if (
            not isinstance(binding, dict)
            or binding.get("schema") != AUDIENCE_BINDING_SCHEMA
            or not isinstance(binding.get("bindings"), dict)
        ):
            return False
        for entry in binding["bindings"].values():
            if time.monotonic() >= scan_deadline:
                return False
            if not isinstance(entry, dict):
                return False
            raw_bus = entry.get("bus")
            if raw_bus is not None:
                if not isinstance(raw_bus, str) or not raw_bus.strip():
                    return False
                paths.add(Path(os.path.expanduser(raw_bus.strip())).resolve(strict=False))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return False
    idle = True
    observed_sources = set()
    for source in sorted(paths):
        if time.monotonic() >= scan_deadline:
            return False
        state = cursors if source == path else channel_cursors.setdefault(source, {})
        if not source.exists():
            # A disappearing known bus is no terminal receipt. Preserve its
            # CLI/channel starts until their timestamp proves abandonment.
            if (
                state.get("live_app") is not None
                or any(
                    not _cli_session_abandoned(activity, time.time())
                    for activity in state.get("open_cli", {}).values()
                )
                or any(
                    not _cli_session_abandoned(activity, time.time())
                    for _, activity in state.get("open_channels", {}).values()
                )
            ):
                idle = False
            continue
        if not source.is_file():
            return False
        observed_sources.add(source)
        open_cli: dict[str, str | None] = {}
        open_channels: dict[str, tuple[str, str | None]] = {}
        live_app: str | None = None
        try:
            with GenerationFile(source) as handle:
                stat = handle.metadata()
                if not S_ISREG(stat.st_mode):
                    return False
                identity = (
                    stat.st_dev,
                    stat.st_ino,
                    sealed_is_idle,
                    getattr(stat, "st_birthtime", None),
                )

                def fingerprint(position: int) -> tuple[str, str]:
                    handle.seek(0)
                    head = hashlib.sha256(handle.read(min(position, 256))).hexdigest()
                    handle.seek(max(0, position - 256))
                    edge = hashlib.sha256(handle.read(min(position, 256))).hexdigest()
                    return head, edge

                initial_head, _ = fingerprint(stat.st_size)
                # Appends may change mtime; a same-size rewrite, shrink,
                # replacement or changed processed boundary requires replay.
                # Retain unresolved starts across that replay: rotation is no
                # terminal receipt for a previously observed live take.
                if state.get("identity", (None, None, None))[2] == sealed_is_idle:
                    open_cli = dict(state.get("open_cli", {}))
                    live_app = state.get("live_app")
                    open_channels = dict(state.get("open_channels", {}))
                if (
                    state
                    and state.get("identity") == identity
                    and 0 <= state["offset"] <= state["size"] <= stat.st_size
                    and (
                        state["size"] < stat.st_size
                        or state["mtime_ns"] == stat.st_mtime_ns
                    )
                    and fingerprint(state["offset"]) == (state["head"], state["edge"])
                ):
                    handle.seek(state["offset"])
                else:
                    handle.seek(0)
                caught_up = False
                storage = ChunkDecoder()
                storage_start = handle.tell()
                offset = handle.tell()
                try:
                    # Byte and time bounds keep one malformed row or a cold
                    # history from monopolizing a synchronous playback probe.
                    while True:
                        offset = handle.tell()
                        if time.monotonic() >= scan_deadline:
                            return False
                        raw = handle.readline(1024 * 1024 + 1)
                        if not raw:
                            caught_up = True
                            break
                        if len(raw) > 1024 * 1024 or not raw.endswith(b"\n"):
                            raise ValueError("incomplete or oversized bus row")
                        raw = raw.decode("utf-8", errors="strict").strip()
                        if not raw:
                            continue
                        event = json.loads(raw)
                        if not isinstance(event, dict):
                            raise ValueError("bus row is not an object")
                        if not storage.pending:
                            storage_start = offset
                        event = storage.feed(event)
                        if event is None:
                            continue
                        session_id = event.get("session_id")
                        if event.get("schema") == CHANNEL_SESSION_SCHEMA:
                            channel = str(event.get("channel") or "")
                            if (
                                not channel
                                or not isinstance(session_id, str)
                                or not session_id
                            ):
                                raise ValueError("channel row has no identity")
                            if str(event.get("state") or "") == "open":
                                # A newer session on this channel supersedes its
                                # old open receipt, matching orphan seals.
                                open_channels = {
                                    sid: value
                                    for sid, value in open_channels.items()
                                    if value[0] != channel
                                }
                                emitted = event.get("emitted_at") or event.get("opened_at")
                                open_channels[session_id] = (
                                    channel, emitted if isinstance(emitted, str) else None
                                )
                            else:
                                # A new open of the same channel can precede the
                                # predecessor's tail seal (20:23:35
                                # open b868b9ec, 20:23:36 sealed 896f2cea). That
                                # close names only its own session, as in
                                # _consume_channel_row; ending the successor let
                                # replies play into Maciej's open microphone.
                                open_channels.pop(session_id, None)
                            continue
                        if (
                            event.get("schema") == EVIDENCE_SCHEMA
                            and isinstance(session_id, str)
                            and session_id in open_channels
                        ):
                            channel, _ = open_channels[session_id]
                            emitted = event.get("emitted_at")
                            # Missing or invalid activity never proves abandonment.
                            if isinstance(emitted, str):
                                open_channels[session_id] = (channel, emitted)
                        status = event.get("status")
                        # Speech must wait for session_ended: a channel can seal an
                        # utterance while the microphone keeps capturing the room.
                        if status == SEALED and not sealed_is_idle:
                            continue
                        if status not in ("session_started", "session_ended", SEALED):
                            continue
                        if not isinstance(session_id, str) or not session_id:
                            raise ValueError("lifecycle row has no session")
                        is_cli = event.get("source") == CLI_FILE_VERDICT_SOURCE
                        if status == "session_started":
                            if is_cli:
                                emitted = event.get("emitted_at")
                                open_cli[session_id] = (
                                    emitted if isinstance(emitted, str) else None
                                )
                            else:
                                live_app = session_id
                        elif is_cli:
                            open_cli.pop(session_id, None)
                        elif session_id == live_app:
                            live_app = None
                finally:
                    if storage.pending:
                        offset = storage_start
                        caught_up = False
                    # Only complete, successfully handled rows advance offset.
                    # Save progress on budget expiry and retry malformed tails.
                    snapshot = handle.metadata(refresh=True)
                    current_head, _ = fingerprint(stat.st_size)
                    if (
                        snapshot.st_size < stat.st_size
                        or initial_head != current_head
                        or (
                            snapshot.st_size == stat.st_size
                            and snapshot.st_mtime_ns != stat.st_mtime_ns
                        )
                    ):
                        offset = 0
                        caught_up = False
                    head, edge = fingerprint(offset)
                    caught_up = caught_up and offset == snapshot.st_size
                    state.update(
                        identity=identity,
                        offset=offset,
                        size=snapshot.st_size,
                        mtime_ns=snapshot.st_mtime_ns,
                        head=head,
                        edge=edge,
                        open_cli=open_cli,
                        live_app=live_app,
                        open_channels=open_channels,
                        caught_up=caught_up,
                    )
        except (OSError, ValueError, KeyError, TypeError, IndexError):
            return False
        if not state.get("caught_up") or time.monotonic() >= scan_deadline:
            return False
        now = time.time()
        live_cli = [
            session_id
            for session_id, emitted_at in open_cli.items()
            if not _cli_session_abandoned(emitted_at, now)
        ]
        live_channels = any(
            not _cli_session_abandoned(activity, now)
            and not (channel_released is not None and channel_released(channel, session_id))
            for session_id, (channel, activity) in open_channels.items()
        )
        if live_app is not None or live_cli or live_channels:
            idle = False
    if not idle:
        return False
    try:
        # Another bus or binding may change while a cold sibling is read.
        # Such changes require another pass, never an idle certificate.
        current_discovered = set()
        for channel_bus in (root / "buses").glob("channel-*.jsonl"):
            if time.monotonic() >= scan_deadline:
                return False
            current_discovered.add(channel_bus)
        if current_discovered != discovered:
            return False
        try:
            metadata = binding_path.stat()
            current_binding = (
                metadata.st_dev, metadata.st_ino, metadata.st_size, metadata.st_mtime_ns,
            )
        except FileNotFoundError:
            current_binding = None
        if current_binding != binding_identity:
            return False
        for source in paths:
            if time.monotonic() >= scan_deadline:
                return False
            state = cursors if source == path else channel_cursors[source]
            try:
                metadata = generation_metadata(source)
            except FileNotFoundError:
                if source in observed_sources:
                    return False
                continue
            if (
                state.get("identity") != (
                    metadata.st_dev, metadata.st_ino, sealed_is_idle,
                    getattr(metadata, "st_birthtime", None),
                )
                or state.get("offset") != metadata.st_size
                or state.get("mtime_ns") != metadata.st_mtime_ns
            ):
                return False
    except (OSError, ValueError, KeyError, TypeError, IndexError):
        return False
    return time.monotonic() < scan_deadline


# A CLI file transcription is bounded by its audio; six hours is generous.
CLI_ABANDONED_AFTER_SECONDS = 6 * 3600.0


def _cli_session_abandoned(emitted_at: str | None, now: float) -> bool:
    """Only a provably old, unpaired CLI start counts as abandoned."""
    if not emitted_at:
        return False
    try:
        started = datetime.datetime.fromisoformat(emitted_at.replace("Z", "+00:00"))
    except ValueError:
        return False
    if started.tzinfo is None:
        started = started.replace(tzinfo=datetime.timezone.utc)
    return now - started.timestamp() > CLI_ABANDONED_AFTER_SECONDS


# =============================================================================
# § 5. Names, audiences and recipient resolution
# =============================================================================


def bridge_home() -> Path:
    override = os.environ.get("CODESCRIBE_AGENT_BRIDGE_HOME", "").strip()
    if override:
        return Path(os.path.expanduser(override))
    return Path.home() / ".codescribe" / "agent-bridge"


def name_pat(name: str) -> re.Pattern[str]:
    stem = re.escape(name.strip())
    return re.compile(rf"(?i)\b{stem}(?:ie|owi|a|em|u|ie|ieś|owi)?\b")


def assigned_name(text: str) -> str | None:
    match = ASSIGN_RE.search(text or "")
    if not match:
        return None
    return match.group(1).casefold()


def addressed_to(text: str, name: str) -> bool:
    if not name:
        return False
    return name_pat(name).search(text or "") is not None


def resolve_recipients(text: str, names: set[str]) -> tuple[set[str], str]:
    """Exact addresses win; a distorted opening vocative must be unique."""
    names = {name.casefold() for name in names if name}
    exact = {name for name in names if addressed_to(text, name)}
    if exact:
        return exact, "exact"
    opening = re.match(
        r"(?i)^\s*(?:(?:hej|cześć|hello|hey)\s*[,!:]?\s+)?([^\W\d_]{4,32})\b",
        text,
    )
    if not opening:
        return set(), "none"
    token = opening.group(1).casefold()

    def one_edit(left: str, right: str) -> bool:
        if abs(len(left) - len(right)) > 1:
            return False
        if len(left) == len(right):
            differences = [
                i for i, pair in enumerate(zip(left, right)) if pair[0] != pair[1]
            ]
            return len(differences) <= 1 or (
                len(differences) == 2
                and differences[1] == differences[0] + 1
                and left[differences[0]] == right[differences[1]]
                and left[differences[1]] == right[differences[0]]
            )
        shorter, longer = sorted((left, right), key=len)
        return any(longer[:i] + longer[i + 1 :] == shorter for i in range(len(longer)))

    candidates = {
        name
        for name in names
        if 4 <= len(name) <= 32
        and any(
            one_edit(token, name + suffix)
            for suffix in ("", "ie", "owi", "a", "em", "u")
        )
    }
    return candidates, "fuzzy" if len(
        candidates
    ) == 1 else "ambiguous" if candidates else "none"


def registered_recipients(root: Path, bus: Path) -> set[str] | None:
    """Offline names still reserve their address; incomplete discovery forbids guessing."""
    names: set[str] = set()
    resolved_bus = str(bus.expanduser().resolve(strict=False))
    try:
        for path in (root / "leases").glob("*.json"):
            value = read_json(path)
            if not value or value.get("schema") != LEASE_SCHEMA:
                return None
            if value.get("bus") != resolved_bus:
                continue
            name = value.get("name")
            if name is not None and not isinstance(name, str):
                return None
            if name:
                names.add(name.casefold())
    except OSError:
        return None
    return names


def event_kind(status: Any) -> str:
    return {
        "utterance_draft": "draft",
        "utterance_revised": "revised",
        SEALED: "seal",
    }.get(str(status), "event")


# A preview of a document the reducer is still building.
DRAFT_KINDS = ("draft", "revised")
# The envelope that closes a message: an agent acknowledges one of these, never
# a draft. A channel take and a coverage-refused flush both seal; typed Founder
# messages arrive as `message`.
TERMINAL_KINDS = ("seal", "message")


def draft_key(payload: dict[str, Any]) -> tuple[Any, Any]:
    """The message a draft previews, and that its terminal envelope closes.

    Channel takes carry `message_id` (`channel_message_identity`); named
    utterances are keyed by the reducer's `document_index` instead.
    """
    return payload.get("session_id"), payload.get("message_id") or payload.get("document_index")


def valid_session_audio_id(session_id: Any) -> str | None:
    """Same alphabet as the controller retain path. Never a filesystem path."""
    if not isinstance(session_id, str):
        return None
    if not SAFE_LEASE_RE.fullmatch(session_id):
        return None
    return session_id


def assigned_session_wav(
    event: dict[str, Any], env: dict[str, str] | None = None
) -> str | None:
    """Map a Bus take to its own wav. ``last_session.wav`` is never identity."""
    env = env if env is not None else dict(os.environ)
    sid = valid_session_audio_id(
        event.get("session_id") or event.get("occurrence_session_id")
    )
    if not sid:
        return None
    explicit = event.get("wav")
    if isinstance(explicit, str) and explicit.strip():
        path = Path(os.path.expanduser(explicit.strip()))
        if path.name != LAST_SESSION_WAV:
            return str(path)
    return str(_config_dir(env) / "sessions" / f"{sid}.wav")


# =============================================================================
# § 6. Event decoding and evidence normalization
# =============================================================================


def slim(
    event: dict[str, Any], audience: str, kind: str | None = None
) -> dict[str, Any]:
    status = event.get("status")
    producer_schema = event.get("producer_schema") or event.get("schema")
    payload = {
        "schema": EVENT_SCHEMA,
        "audience": audience,
        "kind": kind or event_kind(status),
        "status": status,
        "sequence": event.get("sequence"),
        "session_id": event.get("session_id"),
        "utterance_id": event.get("utterance_id"),
        "emitted_at": event.get("emitted_at"),
        "mode": event.get("mode"),
        # Keep producer provenance and reducer coordinates observable.  This
        # bridge is a consumer: neither field is ours to rewrite.
        "source": event.get("source"),
        "producer_schema": producer_schema,
        "source_event_id": event.get("source_event_id") or source_event_identity(event),
        "text": event.get("text") if isinstance(event.get("text"), str) else "",
        # A coverage-refused flush delivers the words but not the authority:
        # the ledger declined to certify the take, so the envelope may inform
        # a reply and may not authorize a state change.
        "state_change_allowed": status == SEALED
        and event.get("coverage") != COVERAGE_REFUSED,
    }
    for key in ("recipients", "broadcast_id", "channel", "origin_channel", "provider", "provider_session_id", "lease_id",
                "delivery_seat", "capture_session_id", "participation"):
        if key in event:
            payload[key] = event[key]
    # Which other channels were open beside this one: context for the reader,
    # never an admission, routing or ownership input.
    for key in ("message_id", "occurrences", "hold_until", "user_reply_to", "attachments", "co_audience",
                "co_audience_basis", "also_sent_to", "also_sent_to_basis"):
        if key in event:
            payload[key] = event[key]
    coverage = event.get("coverage")
    if isinstance(coverage, str) and coverage:
        payload["coverage"] = coverage
    wav = assigned_session_wav(event)
    if wav:
        payload["wav"] = wav
    if producer_schema == EVIDENCE_SCHEMA:
        payload.update(
            {
                "reducer_revision": event.get("reducer_revision"),
                "reducer_action": event.get("reducer_action"),
                "occurrence_session_id": event.get("occurrence_session_id"),
                "capture_epoch": event.get("capture_epoch"),
                "sample_start": event.get("sample_start"),
                "sample_end": event.get("sample_end"),
                "document_index": event.get("document_index"),
            }
        )
    return payload


class ChunkDecoder:
    """Hash bounded transport records; guards need metadata, never document bytes."""
    def __init__(self, assemble: bool = True) -> None:
        self.assemble = assemble
        self.pending = False
        self.identity = ""
        self.next = 0
        self.parts = 0
        self.length = 0
        self.count = 0
        self.header: dict[str, Any] = {}
        self.hasher = hashlib.sha256()
        self.payload = bytearray()

    def feed(self, row: dict[str, Any]) -> dict[str, Any] | None:
        if row.get("schema") != "codescribe.bus-chunk.v1":
            if self.pending:
                raise ValueError("interrupted storage record")
            return row
        part, parts, length = row.get("part"), row.get("parts"), row.get("length")
        if any(type(v) is not int or v < 0 for v in (part, parts, length)):
            raise ValueError("unknown storage record")
        if not parts or parts != (length + 32767) // 32768:
            raise ValueError("invalid storage length")
        if self.assemble and length > 256 << 20:
            raise ValueError("storage document exceeds reconstruction budget")
        header = row.get("event")
        if not isinstance(header, dict):
            raise ValueError("missing storage metadata")
        if not self.assemble and header.get("schema") != EVIDENCE_SCHEMA:
            raise ValueError("guard refuses chunked non-evidence control record")
        if part == 0:
            if self.pending:
                raise ValueError("overlapping storage records")
            self.pending = True
            self.identity = str(row.get("id"))
            self.parts, self.length, self.next, self.count = parts, length, 0, 0
            self.header = header
            self.hasher = hashlib.sha256()
            self.payload = bytearray()
        if (row.get("id"), part, parts, length, header) != (
            self.identity, self.next, self.parts, self.length, self.header
        ):
            raise ValueError("broken storage ordering")
        block = base64.b64decode(row.get("payload", ""), validate=True)
        if len(block) > 32768 or self.count + len(block) > length:
            raise ValueError("oversized storage part")
        self.hasher.update(block)
        self.count += len(block)
        self.next += 1
        if self.assemble:
            self.payload.extend(block)
        if self.next != parts:
            return None
        if self.count != length or self.hasher.hexdigest() != self.identity:
            raise ValueError("unverified storage payload")
        result = json.loads(self.payload) if self.assemble else dict(self.header)
        if self.assemble and any(result.get(k) != v for k, v in self.header.items()):
            raise ValueError("changed storage metadata")
        self.pending = False
        self.payload.clear()
        return result


def parse_line(raw: str) -> dict[str, Any] | None:
    raw = raw.strip()
    if not raw:
        return None
    try:
        event = json.loads(raw)
    except json.JSONDecodeError:
        return None
    if not isinstance(event, dict):
        return None
    if event.get("schema") not in (
        CLEAN_SCHEMA,
        EVIDENCE_SCHEMA,
        CHANNEL_SESSION_SCHEMA,
        CHANNEL_RECIPIENTS_SCHEMA,
        PUBLICATION_SCHEMA,
        AGENT_USER_MESSAGE_SCHEMA,
        CAPTURE_ATTACHMENT_SCHEMA,
        CAPTURE_ATTACHMENT_COMMIT_SCHEMA,
        # Replies enter the follower stream only for the peer text lane;
        # admission drops every reply that does not name a peer recipient.
        AGENT_REPLY_SCHEMA,
        # Revise / withdraw / release rows steer a held delivery; the lease
        # that owns the hold consumes them, every other reader ignores them.
        DELIVERY_CONTROL_SCHEMA,
        "codescribe.bus-chunk.v1",
    ):
        return None
    if "persistence_encoding" in event:
        if (
            event.get("schema") != EVIDENCE_SCHEMA
            or evidence_revision_rows(event) is None
        ):
            return None
    return event


def channel_publication_refusal_session(event: dict[str, Any]) -> str | None:
    """Recognize an explicit capture refusal, never infer it from empty text."""
    session = event.get("session_id")
    if (event.get("schema") != PUBLICATION_SCHEMA
            or event.get("status") != "channel_publication_refused"
            or event.get("reason") != "sound_without_speech"
            or event.get("entirely_unwitnessed") is not True
            or not isinstance(session, str)
            or channel_of_session(session) is None
            or type(event.get("capture_epoch")) is not int
            or event["capture_epoch"] <= 0
            or (event.get("channel") is not None
                and str(event["channel"]) != channel_of_session(session))):
        return None
    return session


def evidence_revision_rows(event: dict[str, Any]) -> list[dict[str, Any]] | None:
    """Expand persisted occurrence metadata without deriving text or authority."""
    if "persistence_encoding" not in event:
        return [event]
    if event.get("persistence_encoding") != "shared-revision.v1":
        return None
    occurrences = event.get("occurrence_rows")
    if not isinstance(occurrences, list):
        return None
    coordinates = (
        "sequence",
        "capture_epoch",
        "sample_start",
        "sample_end",
        "document_index",
    )
    labels = ("emitted_at", "occurrence_session_id", "label")
    allowed = {*coordinates, *labels, "acoustic_receipts"}
    if not isinstance(event.get("rendered_text"), str):
        return None
    first = dict(event)
    first.pop("persistence_encoding", None)
    first.pop("occurrence_rows", None)
    rows = [first]
    for occurrence in occurrences:
        if not isinstance(occurrence, dict) or set(occurrence) != allowed:
            return None
        if any(
            type(occurrence.get(key)) is not int or occurrence[key] < 0
            for key in coordinates
        ):
            return None
        if any(not isinstance(occurrence.get(key), str) for key in labels):
            return None
        if not isinstance(occurrence.get("acoustic_receipts"), list):
            return None
        row = dict(first)
        row.update(occurrence)
        rows.append(row)
    return rows


def normalized_revision_events(
    raw: str, normalizer: EvidenceNormalizer, lease: SessionLease | None = None,
    *, admit_row: Callable[[dict[str, Any]], bool] | None = None,
) -> list[dict[str, Any]]:
    """One durable row may observe several original publication coordinates."""
    parsed = parse_line(raw)
    if parsed is None:
        if normalizer.storage.pending or "persistence_encoding" in raw or "codescribe.bus-chunk" in raw:
            raise ValueError("unverified storage encoding")
        return []
    parsed = normalizer.storage.feed(parsed)
    if parsed is None:
        return []
    rows = evidence_revision_rows(parsed)
    if rows is None:
        raise ValueError("unverified revision encoding")
    if (parsed.get("schema") == EVIDENCE_SCHEMA
            and channel_of_session(str(parsed.get("session_id") or "")) is not None):
        # The storage inventory describes one complete reducer snapshot. It
        # does not turn its physical entries into separate spoken messages.
        snapshot = dict(rows[0])
        snapshot["occurrences"] = [
            {key: row.get(key) for key in (
                "sequence", "emitted_at", "occurrence_session_id", "capture_epoch",
                "sample_start", "sample_end", "document_index", "label", "acoustic_receipts",
            )}
            for row in rows
        ]
        rows = [snapshot]
    events: list[dict[str, Any]] = []
    for row in rows:
        if admit_row is not None and not admit_row(row):
            continue
        if row.get("schema") == PUBLICATION_SCHEMA:
            # A provider lease may retire only its frozen channel ownership.
            if lease and not lease.admits_channel_event(row):
                continue
            if lease:
                if lease.retire_channel_publication(row):
                    lease.persist(active=True)
        if lease and lease.revise_held_voice(row):
            continue
        event = normalizer.normalize(row)
        events.extend(normalizer.pop_flushes())
        if event is not None:
            events.append(event)
    return events


def _identity(parts: tuple[Any, ...]) -> str:
    """Stable opaque identity from authoritative metadata, never transcript text."""
    encoded = "\0".join("" if part is None else str(part) for part in parts)
    return hashlib.sha256(encoded.encode("utf-8")).hexdigest()[:24]


def source_event_identity(event: dict[str, Any]) -> str:
    """Identify one Bus observation without comparing its rendered payload."""
    if event.get("schema") == EVIDENCE_SCHEMA:
        return _identity(
            (
                "evidence",
                event.get("session_id"),
                event.get("sequence"),
                event.get("reducer_revision"),
                event.get("reducer_action"),
                event.get("occurrence_session_id"),
                event.get("capture_epoch"),
                event.get("sample_start"),
                event.get("sample_end"),
                event.get("document_index"),
            )
        )
    return _identity(
        (
            "clean",
            event.get("session_id"),
            event.get("sequence"),
            event.get("utterance_id"),
            event.get("status"),
        )
    )


def terminal_seal_identity(event: dict[str, Any]) -> str:
    """One terminal reducer phase, even when its receipt projects many rows."""
    return _identity(
        (
            "terminal-seal",
            event.get("session_id"),
            event.get("reducer_revision"),
            event.get("reducer_action"),
        )
    )


def channel_of_session(session_id: str) -> str | None:
    """Digit of a bus document; a shared capture has no single channel digit."""
    match = re.match(r"agent-channel-(\d+)-", session_id or "")
    return match.group(1) if match else None


def channel_message_identity(session: str) -> str:
    """One manual channel take; PCM entries remain evidence inside it."""
    return _identity(("channel-message", session))


def channel_message_phase_identity(event: dict[str, Any]) -> str:
    session = event.get("session_id")
    if event.get("status") == SEALED:
        return _identity(("channel-message-seal", session))
    return _identity(("channel-message-revision", session,
                      event.get("reducer_revision"), event.get("reducer_action")))


def delivery_phase_identity(payload: dict[str, Any]) -> Any:
    """The source-event phase one delivery is keyed by.

    Terminal evidence projects once per document entry and a channel take is
    one message across its revisions, so after a restart a later row is the
    same delivery phase, not another command: both are keyed by the reducer
    phase the normalizer uses. Everything else is keyed by its own
    `source_event_id`, kept intact for provenance.
    """
    session = str(payload.get("session_id") or "")
    if (payload.get("message_id") == channel_message_identity(session)
            and channel_of_session(session) is not None):
        return channel_message_phase_identity(payload)
    if (
        payload.get("producer_schema") == EVIDENCE_SCHEMA
        and payload.get("reducer_action") in TERMINAL_PUBLICATIONS
        and payload.get("status") == SEALED
    ):
        return terminal_seal_identity(payload)
    return payload.get("source_event_id")


def delivery_identity(lease_id: str, payload: dict[str, Any]) -> str:
    """One delivery: one lease owner, one source-event phase, one copy.

    The runtime stamps it in `SessionLease.enrich`; the receipts backfill
    recomputes it from a reader's own bus to tie a skip marker written
    before `message_id` to the copy it refused. Both call this and nothing
    else computes it. The rail name namespaces native bridge output away
    from a manual rail while the lease lock refuses a second native owner.
    """
    return _identity(("native_bus_demux", lease_id, delivery_phase_identity(payload),
                      payload.get("kind"), payload.get("audience")))


def delivery_seat_of(value: Any) -> str | None:
    if not isinstance(value, dict):
        return None
    seat = value.get("delivery_seat")
    if isinstance(seat, str) and seat.strip():
        return seat.strip()
    participation = value.get("participation")
    if isinstance(participation, dict):
        seat = participation.get("delivery_seat")
        if isinstance(seat, str) and seat.strip():
            return seat.strip()
    return None


def is_executable_delivery_seat(value: Any) -> bool:
    """Only `primary` (or legacy rows without a seat) queues and wakes an agent."""
    seat = delivery_seat_of(value)
    return seat in (None, "primary")


def recipient_matches_lease(
    owner: Any,
    *,
    provider: str,
    provider_session_id: str,
    lease_id: str,
    bus: str | None = None,
    channel: str | None = None,
    executable_only: bool = True,
) -> bool:
    if not isinstance(owner, dict):
        return False
    if executable_only and not is_executable_delivery_seat(owner):
        return False
    expected = {
        "provider": provider,
        "provider_session_id": provider_session_id,
        "lease_id": lease_id,
    }
    if bus is not None:
        expected["bus"] = bus
    if any(owner.get(key) != value for key, value in expected.items()):
        return False
    if (channel is not None and owner.get("channel") is not None
            and str(owner.get("channel")) != str(channel)):
        return False
    return True


def event_has_executable_recipient(event: dict[str, Any], *, name: str | None = None) -> bool:
    if not is_executable_delivery_seat(event):
        return False
    owner = event.get("delivery_owner")
    if isinstance(owner, dict) and not is_executable_delivery_seat(owner):
        return False
    frozen = event.get("recipients")
    if not isinstance(frozen, list) or not frozen:
        return True
    channel = event.get("channel") or channel_of_session(str(event.get("session_id") or ""))
    candidates = [item for item in frozen if isinstance(item, dict)]
    if not candidates:
        return True
    if channel not in (None, "0"):
        channel_matches = [
            item for item in candidates
            if item.get("channel") is not None and str(item.get("channel")) == str(channel)
        ]
        if channel_matches:
            candidates = channel_matches
    if name:
        folded = name.casefold()
        named = [
            item for item in candidates
            if any(isinstance(item.get(key), str) and item[key].casefold() == folded
                   for key in ("name", "audience"))
        ]
        if named:
            candidates = named
    if any("delivery_seat" in item or isinstance(item.get("participation"), dict) for item in candidates):
        return any(is_executable_delivery_seat(item) for item in candidates)
    return True


def channel_event_admitted(event: dict[str, Any], *, provider: str, provider_session_id: str,
                           lease_id: str, bus: str) -> bool:
    """Whether a bus row is this lease owner's own actionable copy.

    A row with frozen `recipients` names its owners; a channel session's row
    names one owner at the top level; a row with neither is unaddressed and
    admitted to every reader of that bus. `SessionLease.admits_channel_event`
    and the receipts backfill ask the same question of the same fields.
    Rows or recipient entries with `delivery_seat == "projection"` stay in bus
    history and never become actionable mailbox deliveries or wakeups.
    """
    if not is_executable_delivery_seat(event):
        return False
    frozen = event.get("recipients")
    channel = event.get("channel") or channel_of_session(str(event.get("session_id") or ""))
    expected = {"provider": provider, "provider_session_id": provider_session_id,
                "lease_id": lease_id, "bus": bus}
    if isinstance(frozen, list):
        return any(
            recipient_matches_lease(
                owner,
                provider=provider,
                provider_session_id=provider_session_id,
                lease_id=lease_id,
                bus=bus,
                channel=str(channel) if channel not in (None, "0") else None,
                executable_only=True,
            )
            for owner in frozen
        )
    if channel_of_session(str(event.get("session_id") or "")) is not None:
        return all(event.get(key) == value for key, value in expected.items())
    return frozen is None


def has_valid_frozen_recipients(event: dict[str, Any]) -> bool:
    """Prove foreign refusal ownership without assigning it to this lease."""
    recipients = event.get("recipients")
    if not isinstance(recipients, list) or not recipients:
        return False
    for owner in recipients:
        if not isinstance(owner, dict):
            return False
        fields = ("provider", "provider_session_id", "lease_id", "bus")
        if any(not isinstance(owner.get(key), str) or not owner[key] for key in fields):
            return False
        if (owner["lease_id"] != lease_identifier(owner["provider"], owner["provider_session_id"])
                or not Path(owner["bus"]).is_absolute()):
            return False
    return True


def capture_sample_rate(event: dict[str, Any]) -> int | None:
    """Read the ledger's capture clock; VAD and TTS rates are different clocks."""
    coverage = event.get("seal_coverage")
    rate = event.get("sample_rate_hz")
    if not (type(rate) is int and rate > 0) and isinstance(coverage, dict):
        rate = coverage.get("sample_rate_hz")
    return rate if type(rate) is int and rate > 0 else None


def capture_attachment_anchor(document: dict[str, Any], stage: dict[str, Any]) -> dict[str, Any]:
    sources = [row for row in document.get("capture_attachment_sources", [])
               if row.get("capture_epoch") == stage.get("capture_epoch")]
    source = next((row for row in sources
                   if row.get("sequence") == stage.get("source_sequence")), None)
    if source is None or type(source.get("sample_start")) is not int or source["sample_start"] < 0:
        return {"attached_at_sample": 0, "attached_at_seconds": 0.0}
    first_sample = min((row["sample_start"] for row in sources
                        if type(row.get("sample_start")) is int and row["sample_start"] >= 0),
                       default=source["sample_start"])
    rate = capture_sample_rate(source) or capture_sample_rate(document)
    seconds = (source["sample_start"] - first_sample) / rate if rate else 0.0
    return {"attached_at_sample": source["sample_start"], "attached_at_seconds": seconds}


class EvidenceNormalizer:
    """Translate ``transcript-evidence.v1`` rows into the shape the bridge speaks.

    ``rendered_text`` is an immutable full snapshot from the reducer.  The
    bridge forwards it verbatim; it never infers a delta, ordering, revision,
    or finality from characters.  Terminal rows are coalesced only by the
    reducer's stable terminal phase identity, because one terminal receipt can
    project once per document entry.

    Channel safety net: a ledger that refuses terminal finality emits no
    terminal seal, so an addressed utterance would vanish without a trace.
    The normalizer keeps the latest whole snapshot of each unsealed
    channel session and, when the session is over — a ``channel-session``
    receipt closes that exact session (any non-open state, including an
    explicit orphan receipt), or the session's own
    ``session_ended`` lifecycle row marks a hang-up — flushes one message via
    :meth:`pop_flushes`. A ledger terminal receipt carries certification;
    without it the envelope keeps ``coverage: "refused"``. Physical occurrence
    coordinates and receipts accompany the full render, never split its text.

    The net is for producers that never decide. A session whose channel rows
    declare ``publication: controller`` is delivered only from the
    controller's closing seal; its drafts alone settle silently.
    """

    #: Unsealed channel sessions retained for the flush net. A channel session
    #: ends with its utterance (silence or a hang-up seals it), so anything
    #: beyond a handful of unsealed sessions is an abandoned bus replay.
    MAX_TRACKED_SESSIONS = 16

    def __init__(self) -> None:
        self.storage = ChunkDecoder()
        self._terminal_seals: set[str] = set()
        # Sessions whose delivery is settled: a terminal seal was reported or
        # the refused flush already carried their words. A late row for such
        # a session must not re-arm the net and deliver the take twice.
        self._settled_sessions: set[str] = set()
        self._session_docs: dict[str, dict[str, Any]] = {}
        self._channel_open_times: dict[str, tuple[str, float]] = {}
        # Sessions whose channel rows declared ``publication: controller``,
        # oldest first. Their close never promotes an undecided draft.
        self._controller_sessions: dict[str, None] = {}
        self._channel_recipients: dict[str, dict[str, Any]] = {}
        self._flushes: list[dict[str, Any]] = []
        self._publication_refusals: dict[str, dict[str, Any]] = {}

    def pop_flushes(self) -> list[dict[str, Any]]:
        """Final channel envelopes triggered by the last normalized row."""
        flushes, self._flushes = self._flushes, []
        return flushes

    def restore_channel_documents(self, documents: list[dict[str, Any]]) -> None:
        """Resume observed snapshots, including a queued row before cursor commit."""
        for document in documents:
            session = str(document.get("session_id") or "")
            if (channel_of_session(session) is None
                    or document.get("message_id") != channel_message_identity(session)):
                continue
            if document.get("status") == SEALED:
                self._settled_sessions.add(session)
                self._session_docs.pop(session, None)
            elif session not in self._settled_sessions:
                self._remember_channel_document(document, dict(document))

    def restore_publication_refusals(self, receipts: list[dict[str, Any]]) -> None:
        for receipt in receipts:
            self._consume_publication_refusal(receipt)

    def publication_refusals(self) -> dict[str, dict[str, Any]]:
        return {session: dict(receipt) for session, receipt in self._publication_refusals.items()}

    def _consume_publication_refusal(self, receipt: dict[str, Any]) -> None:
        session = channel_publication_refusal_session(receipt)
        if session is None:
            return
        document = self._session_docs.get(session)
        if (document is not None and document.get("capture_epoch") is not None
                and document["capture_epoch"] != receipt["capture_epoch"]):
            return
        self._session_docs.pop(session, None)
        self._channel_open_times.pop(session, None)
        self._controller_sessions.pop(session, None)
        self._channel_recipients.pop(session, None)
        self._settled_sessions.add(session)
        self._flushes = [event for event in self._flushes if event.get("session_id") != session]
        self._publication_refusals[session] = dict(receipt)

    def channel_documents(self) -> dict[str, dict[str, Any]]:
        return {session: dict(document) for session, document in self._session_docs.items()}

    def normalize(self, event: dict[str, Any] | None) -> dict[str, Any] | None:
        if event is None:
            return None
        if event.get("schema") == CAPTURE_ATTACHMENT_COMMIT_SCHEMA:
            return None
        if event.get("schema") == CAPTURE_ATTACHMENT_SCHEMA:
            self._consume_capture_attachment(event)
            return None
        if event.get("schema") == PUBLICATION_SCHEMA:
            self._consume_publication_refusal(event)
            return None
        if event.get("schema") == CHANNEL_RECIPIENTS_SCHEMA:
            self._consume_channel_recipients(event)
            return None
        if event.get("schema") == CHANNEL_SESSION_SCHEMA:
            self._consume_channel_row(event)
            return None
        if event.get("schema") != EVIDENCE_SCHEMA:
            session = str(event.get("session_id") or "")
            seat = delivery_seat_of(event)
            if session and channel_of_session(session) is not None and seat is not None:
                entry = dict(self._channel_recipients.get(session) or {})
                entry["delivery_seat"] = seat
                for key in ("capture_session_id", "participation"):
                    if key in event:
                        entry[key] = event[key]
                self._channel_recipients[session] = entry
                if session in self._session_docs:
                    self._session_docs[session]["delivery_seat"] = seat
                    for key in ("capture_session_id", "participation"):
                        if key in event:
                            self._session_docs[session][key] = event[key]
            if (event.get("schema") == CLEAN_SCHEMA and event.get("status") == SEALED
                    and event.get("terminal") is True
                    and channel_of_session(session) is not None):
                # Its evidence twin owns the joined document. The closing
                # channel receipt flushes it once, including its hold deadline.
                return None
            if event.get("status") == SESSION_ENDED:
                self._flush_session(
                    session, event.get("emitted_at"), event
                )
            return event
        if event.get("reducer_action") == SESSION_ENDED:
            self._flush_session(str(event.get("session_id") or ""), event.get("emitted_at"), event)
            return None
        document = event.get("rendered_text")
        if not isinstance(document, str):
            return None
        session = str(event.get("session_id") or "")
        if event.get("audience") and channel_of_session(session) is not None:
            if session in self._settled_sessions:
                return None
            clean = self._as_clean(event, LIVE_STATUSES[1], document)
            clean["message_id"] = channel_message_identity(session)
            if not self._remember_channel_document(event, clean):
                return None
            # Even a ledger terminal phase is a preview until capture ends.
            return clean
        if str(event.get("reducer_action") or "") in TERMINAL_PUBLICATIONS:
            self._settled_sessions.add(session)
            self._session_docs.pop(session, None)
            seal_id = terminal_seal_identity(event)
            if seal_id in self._terminal_seals:
                return None
            self._terminal_seals.add(seal_id)
            clean = self._as_clean(event, SEALED, document)
            if event.get("reducer_action") == DIRECT_TERMINAL:
                clean["coverage"] = "direct"
            return clean
        clean = self._as_clean(event, LIVE_STATUSES[1], document)
        return clean

    @staticmethod
    def _remember_co_audience(document: dict[str, Any], event: dict[str, Any]) -> None:
        """Retain source observation metadata without changing document authority."""
        if (event.get("session_id") != document.get("session_id")
                or channel_of_session(str(event.get("session_id") or "")) in (None, "0")
                or event.get("capture_epoch") is not None
                and document.get("capture_epoch") is not None
                and event["capture_epoch"] != document["capture_epoch"]):
            return
        has_pair = "co_audience" in event or "co_audience_basis" in event
        # A synthetic lifecycle receipt without cohort fields is not an empty
        # producer snapshot. Its absence cannot erase an observed close cohort.
        if event.get("schema") not in (EVIDENCE_SCHEMA, CLEAN_SCHEMA) and not has_pair:
            return
        members, basis = event.get("co_audience"), event.get("co_audience_basis")
        if has_pair and (not isinstance(members, list) or not members
                         or basis not in ("emission", "capture_close")):
            return
        if not has_pair:
            basis = ("capture_close" if event.get("status") in (SEALED, SESSION_ENDED)
                     or event.get("reducer_action") == SESSION_ENDED else "emission")
        sequence = event.get("sequence")
        sequence = sequence if type(sequence) is int and sequence >= 0 else None
        emitted_at = event.get("emitted_at")
        try:
            stamp = datetime.datetime.fromisoformat(emitted_at.replace("Z", "+00:00"))
            timestamp = stamp.timestamp() if stamp.tzinfo is not None else None
        except (AttributeError, ValueError, OverflowError):
            timestamp = None
        previous = document.get("_co_audience_observation") or {}
        previous_sequence = previous.get("sequence")
        previous_time = previous.get("timestamp")
        if sequence is not None and previous_sequence is not None:
            if sequence < previous_sequence:
                return
            if (sequence == previous_sequence and previous.get("basis") == "capture_close"
                    and basis != "capture_close"):
                return
        elif previous:
            if timestamp is None or previous_time is not None and timestamp < previous_time:
                return
            if (timestamp == previous_time and previous.get("basis") == "capture_close"
                    and basis != "capture_close"):
                return
        # Omission on a complete snapshot means no other local live member.
        # A watermark retains even that empty observation across same-phase
        # duplicates; it is private and stripped from final delivery envelopes.
        for key in ("co_audience", "co_audience_basis"):
            document.pop(key, None)
        if has_pair:
            document["co_audience"] = members
            document["co_audience_basis"] = basis
        document["_co_audience_observation"] = {
            "sequence": sequence, "timestamp": timestamp, "basis": basis,
        }

    def _remember_channel_document(
        self, event: dict[str, Any], clean: dict[str, Any]
    ) -> bool:
        session = str(event.get("session_id") or "")
        if not clean.get("audience") or channel_of_session(session) is None:
            return False
        if session in self._settled_sessions:
            return False
        previous = self._session_docs.get(session)
        incoming_revision = event.get("reducer_revision")
        older_snapshot = (previous is not None and type(incoming_revision) is int
                and type(previous.get("reducer_revision")) is int
                and incoming_revision < previous["reducer_revision"])
        inventory = {
            (item.get("occurrence_session_id"), item.get("capture_epoch"),
             item.get("sample_start"), item.get("sample_end")): item
            for item in (previous or {}).get("occurrences", [])
        }
        for item in event.get("occurrences", [
            {key: event.get(key) for key in (
                "sequence", "emitted_at", "occurrence_session_id", "capture_epoch",
                "sample_start", "sample_end", "document_index", "label", "acoustic_receipts",
            )}
        ]):
            key = (item.get("occurrence_session_id"), item.get("capture_epoch"),
                   item.get("sample_start"), item.get("sample_end"))
            if not older_snapshot or key not in inventory:
                inventory[key] = item
        clean["occurrences"] = list(inventory.values())
        source_rows = event.get("occurrences") or [event]
        rate = capture_sample_rate(event) or capture_sample_rate(previous or {})
        if rate is not None:
            clean["sample_rate_hz"] = rate
        clean["capture_source_sequence"] = event.get("capture_source_sequence")
        if clean["capture_source_sequence"] is None:
            clean["capture_source_sequence"] = source_rows[-1].get("sequence")
        # A paste names one observed source sequence. Keep that metadata across
        # continued speech, even when a revision replaces the same PCM range in
        # the visible occurrence inventory. Text is never an attachment key.
        attachment_sources = {
            (item.get("capture_epoch"), item.get("sequence")): item
            for item in (previous or event).get("capture_attachment_sources", [])
        }
        for source in source_rows:
            coordinates = {key: source.get(key, event.get(key)) for key in (
                "capture_epoch", "sequence", "reducer_revision", "occurrence_session_id",
                "sample_start", "sample_end", "document_index",
            )}
            if rate is not None:
                coordinates["sample_rate_hz"] = rate
            attachment_sources.setdefault(
                (coordinates["capture_epoch"], coordinates["sequence"]), coordinates)
        clean["capture_attachment_sources"] = list(attachment_sources.values())
        if previous:
            for key in ("attachments", "capture_attachment_stages"):
                if previous.get(key):
                    clean[key] = previous[key]
            for key in ("delivery_seat", "capture_session_id", "participation"):
                if key not in clean and key in previous:
                    clean[key] = previous[key]
        recipient_meta = self._channel_recipients.get(session)
        if recipient_meta:
            for key in ("delivery_seat", "capture_session_id", "participation"):
                if key not in clean and key in recipient_meta:
                    clean[key] = recipient_meta[key]
        if older_snapshot:
            previous["occurrences"] = clean["occurrences"]
            previous["capture_attachment_sources"] = clean["capture_attachment_sources"]
            if rate is not None:
                previous["sample_rate_hz"] = rate
            return False
        # Observation freshness belongs to one exact capture epoch. A new
        # epoch starts from its own source pair, not a predecessor's watermark.
        metadata_previous = previous if (previous is not None
            and previous.get("capture_epoch") == clean.get("capture_epoch")) else None
        observed = metadata_previous if metadata_previous is not None else clean
        self._remember_co_audience(observed, event)
        if metadata_previous is not None:
            for key in ("co_audience", "co_audience_basis", "_co_audience_observation"):
                clean.pop(key, None)
                if key in metadata_previous:
                    clean[key] = metadata_previous[key]
        same_phase = previous is not None and (
            previous.get("reducer_revision"), previous.get("reducer_action")
        ) == (incoming_revision, event.get("reducer_action"))
        if same_phase:
            previous["occurrences"] = clean["occurrences"]
            previous["capture_source_sequence"] = clean["capture_source_sequence"]
            previous["capture_attachment_sources"] = clean["capture_attachment_sources"]
            if rate is not None:
                previous["sample_rate_hz"] = rate
            if event.get("status") == SEALED:
                for key in ("hold_until", "utterance_id", "closing_decision",
                            "delivery_seat", "capture_session_id", "participation"):
                    if key in event:
                        previous[key] = event[key]
                seat = delivery_seat_of(event)
                if seat is not None:
                    previous["delivery_seat"] = seat
        else:
            self._session_docs[session] = clean
        while len(self._session_docs) > self.MAX_TRACKED_SESSIONS:
            self._session_docs.pop(next(iter(self._session_docs)))
        return not same_phase

    def _consume_channel_recipients(self, row: dict[str, Any]) -> None:
        channel = str(row.get("channel") or "")
        session = str(row.get("session_id") or "")
        if not session or channel_of_session(session) != channel:
            return
        seat = delivery_seat_of(row)
        entry = dict(self._channel_recipients.get(session) or {})
        if seat is not None:
            entry["delivery_seat"] = seat
        for key in ("capture_session_id", "participation", "provider", "provider_session_id", "lease_id", "audience"):
            if key in row:
                entry[key] = row[key]
        if entry:
            self._channel_recipients[session] = entry
            while len(self._channel_recipients) > self.MAX_TRACKED_SESSIONS:
                self._channel_recipients.pop(next(iter(self._channel_recipients)))
        document = self._session_docs.get(session)
        if document is not None:
            for key in ("delivery_seat", "capture_session_id", "participation"):
                if key in entry:
                    document[key] = entry[key]

    def _consume_channel_row(self, row: dict[str, Any]) -> None:
        channel = str(row.get("channel") or "")
        session = str(row.get("session_id") or "")
        if not session or channel_of_session(session) != channel:
            return
        seat = delivery_seat_of(row)
        if seat is not None or "participation" in row or "capture_session_id" in row:
            entry = dict(self._channel_recipients.get(session) or {})
            if seat is not None:
                entry["delivery_seat"] = seat
            for key in ("capture_session_id", "participation"):
                if key in row:
                    entry[key] = row[key]
            self._channel_recipients[session] = entry
            while len(self._channel_recipients) > self.MAX_TRACKED_SESSIONS:
                self._channel_recipients.pop(next(iter(self._channel_recipients)))
            document = self._session_docs.get(session)
            if document is not None:
                for key in ("delivery_seat", "capture_session_id", "participation"):
                    if key in entry:
                        document[key] = entry[key]
        if row.get("publication") == CONTROLLER_PUBLICATION:
            self._controller_sessions[session] = None
            while len(self._controller_sessions) > self.MAX_TRACKED_SESSIONS:
                self._controller_sessions.pop(next(iter(self._controller_sessions)))
        # A delayed predecessor close is evidence only for that named capture.
        # It cannot terminate documents belonging to a newer admitted take.
        if str(row.get("state") or "") != "open":
            self._flush_session(session, row.get("emitted_at"), row)
            return
        opened_at = row.get("opened_at")
        if not isinstance(opened_at, str):
            return
        try:
            opened = datetime.datetime.fromisoformat(opened_at.replace("Z", "+00:00"))
            if opened.tzinfo is None:
                return
            timestamp = opened.timestamp()
        except (ValueError, OverflowError):
            return
        identity = (channel, timestamp)
        previous = self._channel_open_times.get(session)
        if previous is not None and previous != identity:
            return
        self._channel_open_times[session] = identity
        # A new capture can open before its predecessor's retained decoder tail.
        # Only that predecessor's named close/session-ended (including an
        # explicit orphan receipt) owns its delivery boundary. A newer open
        # cannot settle or flush another capture's unfinished document.
        while len(self._channel_open_times) > self.MAX_TRACKED_SESSIONS:
            oldest = min(self._channel_open_times,
                         key=lambda key: self._channel_open_times[key][1])
            del self._channel_open_times[oldest]

    def _consume_capture_attachment(self, receipt: dict[str, Any]) -> None:
        session = str(receipt.get("session_id") or "")
        document = self._session_docs.get(session)
        if (receipt.get("kind") != "capture_attachment" or document is None
                or session in self._settled_sessions
                or receipt.get("capture_epoch") != document.get("capture_epoch")
                or receipt.get("audience") != document.get("audience")
                or receipt.get("recipients") != document.get("recipients")):
            return
        attachments = receipt.get("attachments")
        if not isinstance(attachments, list) or not attachments:
            return
        pointer_fields = {"name", "path", "media_type", "bytes", "sha256"}
        anchor_fields = {"attached_at_sample", "attached_at_seconds"}
        if any(not isinstance(item, dict) or set(item) not in (pointer_fields, pointer_fields | anchor_fields)
               or not all(isinstance(item.get(key), str) for key in ("name", "path", "media_type"))
               or type(item.get("bytes")) is not int or item["bytes"] < 0 for item in attachments):
            return
        commit_bus = receipt.get("commit_bus")
        if not isinstance(commit_bus, str) or not Path(commit_bus).is_absolute():
            return
        known = document.setdefault("capture_attachment_stages", [])
        if not any(item.get("stage_id") == receipt.get("stage_id") for item in known):
            known.append(receipt)

    def _flush_session(
        self, session: str, emitted_at: Any, source: dict[str, Any] | None = None
    ) -> None:
        self._channel_open_times.pop(session, None)
        controller = session in self._controller_sessions
        self._controller_sessions.pop(session, None)
        recipient_meta = self._channel_recipients.pop(session, None)
        clean = self._session_docs.pop(session, None)
        if not clean or session in self._settled_sessions:
            return
        self._settled_sessions.add(session)
        if controller and clean.get("closing_decision") != CLOSING_PUBLISH:
            # The controller decides this take's publication. Without its
            # closing seal there is nothing to deliver, only drafts.
            return
        if not (clean.get("text") or "").strip():
            return
        if recipient_meta:
            for key in ("delivery_seat", "capture_session_id", "participation"):
                if key not in clean and key in recipient_meta:
                    clean[key] = recipient_meta[key]
        if source is not None:
            self._remember_co_audience(clean, source)
            seat = delivery_seat_of(source)
            if seat is not None:
                clean["delivery_seat"] = seat
            for key in ("capture_session_id", "participation"):
                if key in source:
                    clean[key] = source[key]
        final = dict(clean)
        final.pop("_co_audience_observation", None)
        final.pop("capture_attachment_sources", None)
        attachments = list(clean.get("attachments", []))
        for stage in clean.get("capture_attachment_stages", []):
            if (stage.get("capture_epoch") == clean.get("capture_epoch")
                    and stage.get("recipients") == clean.get("recipients")
                    and stage.get("audience") == clean.get("audience")
                    and capture_attachment_is_committed(stage)):
                for pointer in stage["attachments"]:
                    anchored = {**pointer, **capture_attachment_anchor(clean, stage)}
                    if anchored not in attachments:
                        attachments.append(anchored)
        if attachments:
            final["attachments"] = attachments
            final["text"] = final["text"].rstrip() + attachment_pointer_lines(attachments)
        final.update(status=SEALED, emitted_at=emitted_at or clean.get("emitted_at"))
        if clean.get("reducer_action") == DIRECT_TERMINAL:
            final["coverage"] = "direct"
        elif clean.get("reducer_action") != TERMINAL_SEAL:
            final["coverage"] = COVERAGE_REFUSED
        self._flushes.append(final)

    def _as_clean(
        self, event: dict[str, Any], status: str, text: str
    ) -> dict[str, Any]:
        clean = {
            "schema": CLEAN_SCHEMA,
            "sequence": event.get("sequence"),
            "session_id": event.get("session_id"),
            "mode": event.get("mode"),
            "utterance_id": (event["utterance_id"] if event.get("utterance_id") is not None
                             else source_event_identity(event)),
            "emitted_at": event.get("emitted_at"),
            "status": status,
            "text": text,
            "source": event.get("source"),
            "producer_schema": event.get("schema"),
            "source_event_id": source_event_identity(event),
            "reducer_revision": event.get("reducer_revision"),
            "reducer_action": event.get("reducer_action"),
            "occurrence_session_id": event.get("occurrence_session_id"),
            "capture_epoch": event.get("capture_epoch"),
            "sample_start": event.get("sample_start"),
            "sample_end": event.get("sample_end"),
            "document_index": event.get("document_index"),
        }
        rate = capture_sample_rate(event)
        if rate is not None:
            clean["sample_rate_hz"] = rate
        audience = event.get("audience")
        if isinstance(audience, str) and audience:
            clean["audience"] = audience
        if channel_of_session(str(event.get("session_id") or "")) is not None and event.get("utterance_id") is None:
            clean.pop("utterance_id", None)
        for key in ("recipients", "broadcast_id", "channel", "provider", "provider_session_id", "lease_id",
                    "hold_until", "closing_decision", "co_audience", "co_audience_basis",
                    "also_sent_to", "also_sent_to_basis", "delivery_seat", "capture_session_id", "participation"):
            if key in event:
                clean[key] = event[key]
        seat = delivery_seat_of(event)
        if seat is not None:
            clean["delivery_seat"] = seat
        session = str(event.get("session_id") or "")
        recipient_meta = self._channel_recipients.get(session)
        if recipient_meta:
            for key in ("delivery_seat", "capture_session_id", "participation"):
                if key not in clean and key in recipient_meta:
                    clean[key] = recipient_meta[key]
        return clean


# =============================================================================
# § 7. Follower emission and delivery admission
# =============================================================================


def emit(payload: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n")
    sys.stdout.flush()


FOLLOWER_TEXT_LIMIT = 200
# Follower journals store decoded envelopes, including occurrence evidence.
# They are not the bus's bounded storage frames: one admitted mailbox envelope
# may exceed a single frame. Include its terminating newline in the read bound.
MAILBOX_BYTE_LIMIT = 8 * 1024 * 1024
FOLLOWER_ROW_LIMIT = MAILBOX_BYTE_LIMIT + 1


def follower_paths(root: Path, lease_id: str) -> tuple[Path, Path]:
    base = root / "runtime" / "followers" / lease_id
    return base.with_suffix(".log"), base.with_suffix(".events.jsonl")


def human_line(payload: dict[str, Any], channel: str | None = None) -> str:
    stamp = str(payload.get("emitted_at") or utc_now())
    try:
        clock = datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")).astimezone()
        when = clock.strftime("%H:%M:%S")
    except ValueError:
        when = datetime.datetime.now().strftime("%H:%M:%S")
    kind = str(payload.get("kind") or "notice")
    audience = str(payload.get("audience") or payload.get("name") or "*")
    who = f"{channel}·{audience}" if channel else audience
    if kind == "attach":
        return f"{when} attach {who} cursor={payload.get('cursor')} follower={payload.get('follower_pid')}"
    if kind == "routing_ambiguity":
        kind = "routing?"
    elif payload.get("coverage") == COVERAGE_REFUSED:
        kind = "refused"
    elif kind == "revised":
        kind = "draft"
    delivery = payload.get("delivery_id")
    identity = f" id={delivery}" if delivery else ""
    revision = payload.get("reducer_revision")
    revision_label = f" (rev {revision})" if kind == "draft" and revision is not None else ""
    words = " ".join(str(payload.get("text") or "").split())[:FOLLOWER_TEXT_LIMIT]
    return f"{when} {kind:<7} {who}{identity}{revision_label} {json.dumps(words, ensure_ascii=False)}"


def emit_follower(
    payload: dict[str, Any], events_path: Path | None, channel: str | None,
    *, human_output: bool = True,
) -> None:
    if events_path is None:
        emit(payload)
        return
    encoded = (json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n").encode("utf-8")
    descriptor = os.open(events_path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        os.fchmod(descriptor, 0o600)
        # A policy release can append alongside the follower. Keep a complete
        # NDJSON frame contiguous even when the kernel accepts a short write.
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        remaining = memoryview(encoded)
        while remaining:
            written = os.write(descriptor, remaining)
            if written == 0:
                raise OSError("follower event write made no progress")
            remaining = remaining[written:]
    finally:
        os.close(descriptor)
    if human_output:
        sys.stdout.write(human_line(payload, channel) + "\n")
        sys.stdout.flush()


def short_spoken_broadcast(event: dict[str, Any]) -> bool:
    """Keep short channel-zero microphone interjections out of agent mailboxes."""
    if (event.get("schema") not in (CLEAN_SCHEMA, EVIDENCE_SCHEMA)
            or event.get("status") != SEALED
            or event.get("mode") != "agent"
            or event.get("audience") != "*"
            or channel_of_session(str(event.get("session_id") or "")) != "0"
            or event.get("attachments")):
        return False
    text = event.get("text")
    if not isinstance(text, str):
        return False
    # Count the complete closing snapshot, never an interim fragment or an
    # acoustic occurrence. Punctuation and uncertainty tags are not words.
    text = re.sub(r"</?unclear>", " ", text, flags=re.IGNORECASE)
    words = re.findall(r"[^\W_]+(?:[-’'][^\W_]+)*", text)
    return len(words) < 3


def consider(
    event: dict[str, Any],
    *,
    name: str | None,
    hear_all: bool,
    drafts: bool,
    debug: bool,
    recipients: set[str] | None = None,
) -> dict[str, Any] | None:
    if not event_has_executable_recipient(event, name=name):
        return None
    if event.get("schema") == AGENT_REPLY_SCHEMA:
        # Agent-to-agent text lane. Only a reply that explicitly names a peer
        # recipient is a delivery; ordinary spoken replies carry no `peer_to`
        # and never re-enter any mailbox, so replying cannot echo-loop.
        peer_to = event.get("peer_to")
        sender = event.get("sender")
        if (event.get("kind") != "agent_reply" or not isinstance(peer_to, str)
                or not isinstance(event.get("text"), str) or not event["text"].strip()
                or not isinstance(event.get("reply_id"), str)
                or not re.fullmatch(r"[0-9a-f]{24}", event["reply_id"])
                or event.get("message_id") != event["reply_id"]
                or event.get("source_event_id") != event["reply_id"]
                or not isinstance(sender, dict)
                or any(not isinstance(sender.get(key), str) or not sender[key]
                       for key in ("name", "provider", "provider_session_id", "lease_id"))):
            return None
        if not name or peer_to.casefold() != name.casefold():
            return None
        # Peer text is coordination between agents, never Founder authority:
        # it must not inherit the typed lane's state_change_allowed=True.
        return {**event, "schema": EVENT_SCHEMA, "kind": "message",
                "producer_schema": AGENT_REPLY_SCHEMA, "state_change_allowed": False,
                "routing_match": "audience"}
    if event.get("schema") == AGENT_USER_MESSAGE_SCHEMA:
        if (event.get("kind") != "agent_user_message" or event.get("source") != "typed"
                or not isinstance(event.get("text"), str) or not event["text"].strip()
                or not isinstance(event.get("message_id"), str)
                or not re.fullmatch(r"[0-9a-f]{24}", event["message_id"])
                or event.get("source_event_id") != event["message_id"]):
            return None
        if "user_reply_to" in event:
            try:
                validate_user_reply_reference(event["user_reply_to"])
            except ValueError:
                return None
        audience = event.get("audience")
        if not isinstance(audience, str) or not name or audience.casefold() != name.casefold():
            return None
        # The owner fields name the recipient; the delivery names who wrote it.
        # Rows written before the sender existed get the same Founder sender.
        return {**event, "schema": EVENT_SCHEMA, "kind": "message",
                "channel": event.get("origin_channel", event.get("channel")),
                "name": FOUNDER_SENDER["name"], "sender": dict(FOUNDER_SENDER),
                "producer_schema": AGENT_USER_MESSAGE_SCHEMA, "state_change_allowed": True,
                "routing_match": "audience"}
    status = event.get("status")
    if status != SEALED and not (drafts and status in LIVE_STATUSES):
        return None
    # Maciej, 2026-11-08: intended spoken messages to All have at least
    # three words. Gate delivery here, before hold/pending/emission/wake;
    # the reducer document and the source history remain intact.
    if short_spoken_broadcast(event):
        if debug:
            sys.stderr.write("bus-demux: drop short channel-zero voice message\n")
        return None
    text = event.get("text") or ""
    audience = event.get("audience")
    if isinstance(audience, str):
        if audience == "*":
            payload = slim(event, "*")
            payload["routing_match"] = "audience"
            return payload
        if name and audience.casefold() == name.casefold():
            payload = slim(event, name.casefold())
            payload["routing_match"] = "audience"
            return payload
    # Destination recognition never rewrites the transcript. Fuzzy routing
    # requires complete registered-recipient discovery and a unique result.
    addressable = text
    if name and not hear_all and recipients is not None:
        matches, method = resolve_recipients(text, recipients | {name.casefold()})
        if name.casefold() not in matches:
            return None
        if method == "ambiguous":
            payload = slim(event, name.casefold(), kind="routing_ambiguity")
            payload["state_change_allowed"] = False
            payload["routing_candidates"] = sorted(matches)
            return payload
        if method == "fuzzy":
            payload = slim(event, name.casefold())
            payload["routing_match"] = "fuzzy"
            return payload
    claimed = assigned_name(text)
    if claimed:
        payload = slim(event, claimed, kind="name_assignment")
        payload["name"] = claimed
        if (
            hear_all
            or (name and claimed == name.casefold())
            or addressed_to(addressable, name or "")
        ):
            return payload
        if debug:
            sys.stderr.write(f"bus-demux: drop assignment name={claimed}\n")
        return None
    if hear_all:
        return slim(event, "*")
    if name and addressed_to(addressable, name):
        return slim(event, name.casefold())
    if debug and status == SEALED:
        sys.stderr.write("bus-demux: drop unnamed-or-other seal\n")
    return None


def iter_new_lines(
    path: Path, offset: int, *, line_limit: int = 1024 * 1024 + 1,
) -> tuple[list[tuple[str, int]], int]:
    """Return complete UTF-8 lines paired with their exclusive byte cursors."""
    try:
        size = generation_metadata(path).st_size
    except FileNotFoundError:
        return [], offset
    if size < offset:
        # Rotation/truncation is an authority boundary. Replaying the new file
        # from byte zero could disclose sealed commands that predate this
        # provider lease, so resume at the new EOF and wait for fresh events.
        return [], size
    entries: list[tuple[str, int]] = []
    with GenerationFile(path) as handle:
        handle.seek(offset)
        while True:
            raw = handle.readline(line_limit)
            if not raw:
                break
            if not raw.endswith(b"\n"):
                break
            entries.append((raw.decode("utf-8", errors="strict"), handle.tell()))
            if handle.tell() - offset >= 64 << 20:
                break
    return entries, entries[-1][1] if entries else offset


class BusEventTrigger:
    """Block on an OS file event; interval sleep is a non-macOS fallback only."""

    def __init__(self, path: Path, fallback_interval: float) -> None:
        self.path = path
        self.fallback_interval = max(0.01, fallback_interval)
        self.mode = "interval-fallback"
        self._queue: Any | None = None
        self._descriptor: int | None = None
        self._arm_kqueue()

    def _arm_kqueue(self) -> None:
        if not hasattr(select, "kqueue") or self._queue is not None:
            return
        descriptor: int | None = None
        queue: Any | None = None
        try:
            descriptor = os.open(self.path, os.O_RDONLY)
            queue = select.kqueue()
            notes = (
                select.KQ_NOTE_WRITE
                | select.KQ_NOTE_EXTEND
                | select.KQ_NOTE_RENAME
                | select.KQ_NOTE_DELETE
                | select.KQ_NOTE_REVOKE
            )
            change = select.kevent(
                descriptor,
                filter=select.KQ_FILTER_VNODE,
                flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR,
                fflags=notes,
            )
            queue.control([change], 0, 0)
        except OSError:
            if queue is not None:
                queue.close()
            if descriptor is not None:
                os.close(descriptor)
            return
        self._descriptor = descriptor
        self._queue = queue
        self.mode = "kqueue-vnode"

    def wait(self, timeout: float) -> bool:
        """Return true when the bus emitted a filesystem event."""

        if self._queue is None:
            time.sleep(min(self.fallback_interval, timeout))
            self._arm_kqueue()
            return False
        try:
            events = self._queue.control(None, 1, timeout)
        except OSError:
            self.close()
            self._arm_kqueue()
            return False
        if events and events[0].fflags & (
            select.KQ_NOTE_RENAME | select.KQ_NOTE_DELETE | select.KQ_NOTE_REVOKE
        ):
            self.close()
            self._arm_kqueue()
        return bool(events)

    def close(self) -> None:
        if self._queue is not None:
            self._queue.close()
            self._queue = None
        if self._descriptor is not None:
            os.close(self._descriptor)
            self._descriptor = None
        self.mode = "interval-fallback"


def replay(path: Path, *, line_limit: int = 1024 * 1024 + 1) -> Iterator[str]:
    try:
        with GenerationFile(path) as handle:
            while True:
                raw = handle.readline(line_limit)
                if not raw:
                    return
                if not raw.endswith(b"\n"):
                    raise ValueError("incomplete or oversized journal row")
                yield raw.decode("utf-8", errors="strict")
    except FileNotFoundError:
        return


# =============================================================================
# § 8. Session lease, persistence and the delivery mailbox
# =============================================================================


def utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def hold_timestamp(value: Any) -> float | None:
    if not isinstance(value, str):
        return None
    try:
        parsed = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
        return parsed.timestamp() if parsed.tzinfo is not None else None
    except (ValueError, OverflowError):
        return None


def held_identity(payload: dict[str, Any]) -> str:
    if payload.get("producer_schema", payload.get("schema")) == AGENT_USER_MESSAGE_SCHEMA:
        return str(payload.get("message_id") or "")
    if payload.get("utterance_id") is not None:
        return str(payload["utterance_id"])
    return str(payload.get("session_id") or payload.get("message_id") or "")


def held_delivery_snapshot(held: Any) -> list[dict[str, str]]:
    if not isinstance(held, dict):
        return []
    return [{"identity": held_identity(row), "hold_until": row["hold_until"]}
            for row in held.values() if isinstance(row, dict)
            and held_identity(row) and isinstance(row.get("hold_until"), str)]


def atomic_json(path: Path, payload: dict[str, Any]) -> None:
    encoded = (json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n").encode(
        "utf-8"
    )
    atomic_bytes(path, encoded)


def atomic_bytes(path: Path, encoded: bytes) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        path.parent.chmod(0o700)
    except OSError:
        pass
    temporary = path.with_name(f".{path.name}.{os.getpid()}.{time.time_ns()}.tmp")
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(encoded)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
        path.chmod(0o600)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass


def read_json(path: Path) -> dict[str, Any] | None:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError, OSError):
        return None
    return value if isinstance(value, dict) else None


#: The provider id: an ASCII client token such as `codex` or `claude-code`.
PROVIDER_TOKEN_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]{0,63}")
#: The ASCII whitespace Rust's `is_ascii_whitespace` names; nothing else is trimmed.
PROVIDER_TRIM = " \t\n\r\f"
PROVIDER_REFUSAL = ("--provider must be an ASCII client id such as codex or claude-code "
                    "(letters, digits and '-', at most 64)")


def provider_token(provider: str) -> str:
    """The one provider rule of every lease identity, in Python, Rust and Swift.

    Canonical statement (scripts/tests/fixtures/lease-identity-vectors.json
    pins it; `core::stt::active_names::provider_token` and
    `AgentPlaybackIdentity.providerToken` follow it): trim ASCII whitespace
    (space, tab, LF, CR, FF), require `[A-Za-z0-9][A-Za-z0-9-]{0,63}`, then
    lower-case ASCII letters. Anything else, any non-ASCII character
    included, is refused with PROVIDER_REFUSAL rather than folded, so no
    Unicode case mapping (`casefold`, `lower`, `to_lowercase`,
    `lowercased`) can give two languages two ids for one provider.
    """
    value = provider.strip(PROVIDER_TRIM)
    if not PROVIDER_TOKEN_PATTERN.fullmatch(value):
        raise ValueError(PROVIDER_REFUSAL)
    return value.lower()


def lease_identifier(provider: str, provider_session_id: str) -> str:
    # The provider session owns the cursor. Name is mutable during --become and
    # therefore cannot participate in the key: binding a name must not fork the
    # greeting follower onto a fresh cursor. The provider follows
    # provider_token; the session is taken byte for byte, never trimmed.
    identity = "\0".join((provider_token(provider), provider_session_id))
    return hashlib.sha256(identity.encode("utf-8")).hexdigest()[:32]


#: Providers that hand their own conversation id to child processes. Codex
#: exposes none, so its session is never guessed and stays an explicit flag.
PROVIDER_SESSION_ENV = {"claude-code": "CLAUDE_CODE_SESSION_ID"}

#: `--remote HOST` runs one operation in the managed helper of another Mac.
REMOTE_HELPER = '"$HOME/.local/bin/x9bus"'
REMOTE_HOST_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9._@-]{0,252}")
#: Local paths and native hook modes mean nothing on another Mac.
REMOTE_REFUSED_FLAGS = ("--bridge-home", "--bus", "--mcp", "--codex-mcp", "--install-junie-extension",
                        "--claude-code-wake", "--claude-code-probe", "--omp-wake",
                        "--attach-file", "--from-file", "--extensions-directory")


def ssh_command(host: str, command: str, environ: Any = os.environ) -> list[str]:
    """One non-interactive ssh call; CS_BUS_SSH replaces the client in tests."""
    return [environ.get("CS_BUS_SSH") or "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3", host, command]


def remote_hosts_path(root: Path, lease_id: str) -> Path:
    return root / "runtime" / "native-wake" / f"{lease_id}.remote.json"


def remote_hosts(root: Path, lease_id: str) -> list[str]:
    """Hosts on which this lease attached through `--remote`."""
    hosts = (read_json(remote_hosts_path(root, lease_id)) or {}).get("hosts")
    if not isinstance(hosts, list):
        return []
    return [host for host in hosts if isinstance(host, str) and REMOTE_HOST_PATTERN.fullmatch(host)]


def remember_remote_host(root: Path, lease_id: str, host: str, attached: bool) -> None:
    path = remote_hosts_path(root, lease_id)
    hosts = [known for known in remote_hosts(root, lease_id) if known != host] + ([host] if attached else [])
    if hosts:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        atomic_json(path, {"lease_id": lease_id, "hosts": hosts})
    else:
        path.unlink(missing_ok=True)


def flag_value(args: list[str], flag: str) -> str | None:
    value = None
    for index, item in enumerate(args):
        if item == flag and index + 1 < len(args):
            value = args[index + 1]
        if item.startswith(flag + "="):
            value = item.split("=", 1)[1]
    return value


def run_remote(argv: list[str], environ: Any = os.environ, root: Path | None = None) -> int:
    """`x9bus --remote HOST OPERATION ...`: the same operation in the managed
    x9bus of HOST over ssh, under this conversation's identity.

    Maciej, 2026-10-15: waking and ACKing over ssh should be cheap. A session
    id that lives in this process's environment is sent as an explicit
    --session, because the remote shell does not carry it. A successful
    --attach records HOST for the lease, so the Claude Code wake also waits on
    that mailbox; --detach forgets it.
    """
    import shlex
    import subprocess

    args: list[str] = []
    host = None
    items = iter(argv)
    for item in items:
        if item == "--remote":
            host = next(items, None)
        elif item.startswith("--remote="):
            host = item.split("=", 1)[1]
        else:
            args.append(item)
    if not host or not REMOTE_HOST_PATTERN.fullmatch(host):
        sys.stderr.write("x9bus: --remote needs an ssh host alias\n")
        return 2
    refused = [flag for flag in REMOTE_REFUSED_FLAGS
               if any(item == flag or item.startswith(flag + "=") for item in args)]
    if refused:
        sys.stderr.write(f"x9bus: --remote does not combine with {', '.join(refused)}\n")
        return 2
    provider, session = flag_value(args, "--provider"), flag_value(args, "--session")
    if session is None and provider in PROVIDER_SESSION_ENV:
        session = environ.get(PROVIDER_SESSION_ENV[provider], "").strip() or None
        if session:
            args += ["--session", session]
    local_root = (root or bridge_home()).expanduser().resolve(strict=False)
    if provider == "codex" and session:
        if "--attach" in args:
            requested = flag_value(args, "--wakeup")
            if requested is None:
                args += ["--wakeup", "off"]
            elif requested == "codex-queue":
                # The conversation lives on this Mac, so its queue does too:
                # the mailbox host attaches with wakeup off and the local
                # --watch relay queues here. Say what ran instead of refusing.
                args = remote_wakeup_resolved(args, "off")
                emit({"kind": "wakeup_resolved", "requested": "codex-queue", "effective": "off",
                      "reason": "remote Codex: the mailbox host never queues; "
                                f"x9bus --remote {host} --watch queues on this Mac"})
        if ("--watch" in args and flag_value(args, "--wakeup") != "off"
                and not any(flag in args for flag in ("--human", "--until-event"))):
            return remote_codex_watch(host, args, session, local_root, environ)
        if any(item == "--ack" or item.startswith("--ack=") for item in args):
            return remote_codex_ack(host, args, session, local_root, environ)
        if "--status" in args or flag_value(args, "--retry-wakeup"):
            return remote_codex_receipt_command(host, args, session, local_root, environ)
    command = " ".join([REMOTE_HELPER, *(shlex.quote(item) for item in args)])
    result = subprocess.run(ssh_command(host, command, environ), stdin=subprocess.DEVNULL, env=dict(environ))
    if result.returncode == 0 and provider and session and ("--attach" in args or "--detach" in args):
        remember_remote_host((root or bridge_home()).expanduser().resolve(strict=False),
                             lease_identifier(provider, session), host,
                             "--attach" in args)
    return result.returncode


def remote_wakeup_resolved(args: list[str], effective: str) -> list[str]:
    """The same arguments with every --wakeup value replaced by `effective`."""
    resolved: list[str] = []
    replace_next = False
    for item in args:
        if replace_next:
            resolved.append(effective)
            replace_next = False
        elif item == "--wakeup":
            resolved.append(item)
            replace_next = True
        elif item.startswith("--wakeup="):
            resolved.append("--wakeup=" + effective)
        else:
            resolved.append(item)
    return resolved


def remote_queue_root(root: Path, host: str) -> Path:
    """Local transport receipts only; the remote mailbox is never copied here."""
    if not REMOTE_HOST_PATTERN.fullmatch(host):
        raise ValueError("invalid remote mailbox host")
    return root / "runtime" / "remote-native" / hashlib.sha256(host.encode()).hexdigest()


def remote_codex_receipt_command(host: str, args: list[str], session: str, root: Path, environ: Any) -> int:
    """Status/retry address the queue beside this client, never the mailbox Mac."""
    import shlex
    import subprocess

    retry = flag_value(args, "--retry-wakeup")
    if retry and not re.fullmatch(r"[0-9a-f]{24}", retry):
        raise ValueError("invalid remote retry delivery id")
    forwarded = (["--read-delivery", retry, "--queue-admit", "--provider", "codex", "--session", session] if retry else args)
    command = " ".join([REMOTE_HELPER, *(shlex.quote(item) for item in forwarded)])
    result = subprocess.run(ssh_command(host, command, environ), stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, text=True, env=dict(environ))
    if result.returncode:
        print(result.stdout, end="", flush=True)
        return result.returncode
    value = json.loads(result.stdout)
    wake = NativeQueueWakeup(root, session, None, mailbox_host=host)
    if retry:
        if not owned_queue_envelope(value, session) or value.get("delivery_id") != retry:
            wake.close()
            raise ValueError("remote retry does not own this delivery")
        wake.enqueue(value, retry=True)
        wake.close(wait=True)
        receipt = read_json(wake.root / "wakeups" / wake.lease_id / f"{retry}.json") or {}
        emit(receipt)
        return 0 if receipt.get("disposition") == "provider_accepted" else 3
    wake.close()
    record = read_json(watch_record_path(wake.root, wake.lease_id)) or {}
    pid = record.get("pid")
    alive = (process_is_alive(pid) and record.get("process_identity") is not None
             and process_identity(pid) == record.get("process_identity"))
    directory = wake.root / "wakeups" / wake.lease_id
    receipts = [read_json(path) or {} for path in sorted(directory.glob("*.json"))]
    value["local_native_queue"] = {
        "mailbox_host": host, "watch_alive": bool(alive), "watch_pid": pid if alive else None,
        "receipts": str(directory),
        "unsettled": [{k: r[k] for k in ("delivery_id", "disposition", "queue_disposition", "provider_error") if k in r}
                      for r in receipts if r.get("queue_disposition") not in ("removed", "not_pending")],
    }
    emit(value)
    return 0


def owned_queue_envelope(value: Any, session: str) -> bool:
    expected = {"provider": "codex", "provider_session_id": session,
                "lease_id": lease_identifier("codex", session)}
    if not isinstance(value, dict) or value.get("schema") != EVENT_SCHEMA:
        return False
    owner = value.get("delivery_owner")
    identity = value.get("delivery_id")
    return (isinstance(identity, str) and re.fullmatch(r"[0-9a-f]{24}", identity) is not None
            and isinstance(owner, dict) and all(owner.get(k) == v and value.get(k) == v
                                                for k, v in expected.items()))


def mailbox_queue_admitted(root: Path, payload: Any, session: str,
                           state: dict[str, Any] | None = None) -> bool:
    """Current source mailbox owns admission; a transport receipt is no lease."""
    if not owned_queue_envelope(payload, session):
        return False
    lease_id = lease_identifier("codex", session)
    state = state if state is not None else read_json(root / "leases" / f"{lease_id}.json") or {}
    if (state.get("schema") != LEASE_SCHEMA or state.get("lease_id") != lease_id
            or state.get("provider") != "codex" or state.get("provider_session_id") != session
            or not isinstance(state.get("bus"), str) or payload.get("bus") != state["bus"]
            or payload not in state.get("pending", [])):
        return False
    return (not delivery_acknowledged(root, lease_id, payload["delivery_id"], payload)
            and delivery_broadcast_policy(root, payload) == "on")


def remote_codex_ack(host: str, args: list[str], session: str, root: Path, environ: Any) -> int:
    import shlex
    import subprocess

    command = " ".join([REMOTE_HELPER, *(shlex.quote(item) for item in args)])
    result = subprocess.run(ssh_command(host, command, environ), stdin=subprocess.DEVNULL,
                            stdout=subprocess.PIPE, text=True, env=dict(environ))
    requested: set[str] = set()
    collecting = False
    for item in args:
        if item == "--ack":
            collecting = True
        elif item.startswith("--ack="):
            requested.add(item.split("=", 1)[1])
            collecting = False
        elif item.startswith("--"):
            collecting = False
        elif collecting:
            requested.add(item)
    wake = NativeQueueWakeup(root, session, None, mailbox_host=host)
    try:
        for raw in result.stdout.splitlines():
            try:
                receipt = json.loads(raw)
            except json.JSONDecodeError:
                print(raw, flush=True)
                continue
            if (result.returncode == 0 and isinstance(receipt, dict)
                    and receipt.get("kind") == "acknowledged"
                    and receipt.get("lease_id") == wake.lease_id
                    and receipt.get("delivery_id") in requested):
                settled = wake.acknowledge_remote(receipt.get("delivery_id"))
                receipt["native_queue_settled"] = receipt.get("native_queue_settled") is True and settled
            emit(receipt)
    finally:
        wake.close(wait=True)
    return result.returncode


def remote_codex_watch(host: str, args: list[str], session: str, root: Path, environ: Any) -> int:
    """One SSH watch delivers bells and queues on the conversation's own Mac."""
    import shlex
    import subprocess

    wake = NativeQueueWakeup(root, session, None, mailbox_host=host)
    wake.root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (wake.root / f"{wake.lease_id}.watch.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            wake.close()
            sys.stderr.write("x9bus: this remote Codex watch is already running\n")
            return 3
        command = " ".join([REMOTE_HELPER, *(shlex.quote(item) for item in args),
                            "--queue-relay", "--from-start"])
        record = watch_record_path(wake.root, wake.lease_id)
        atomic_json(record, {"pid": os.getpid(), "process_identity": process_identity(os.getpid()),
                             "mailbox_host": host, "started_at": utc_now()})
        process = subprocess.Popen(ssh_command(host, command, environ), stdin=subprocess.DEVNULL,
                                   stdout=subprocess.PIPE, env=dict(environ))
        try:
            while True:
                raw = process.stdout.readline(1 << 20)
                if not raw:
                    return process.wait()
                if not raw.endswith(b"\n"):
                    if len(raw) < 1 << 20:
                        raise ValueError("remote watch envelope is incomplete")
                    while raw and not raw.endswith(b"\n"):
                        raw = process.stdout.readline(1 << 20)
                    sys.stderr.write("x9bus: skipped a remote watch line over 1 MiB\n")
                    continue
                try:
                    value = json.loads(raw)
                except json.JSONDecodeError:
                    sys.stderr.write("x9bus: skipped a remote watch line that is not JSON\n")
                    continue
                if not isinstance(value, dict):
                    sys.stderr.write("x9bus: skipped a remote watch line that is not an envelope\n")
                    continue
                if value.get("kind") == "queue_relay_ack":
                    if (value.get("provider") == "codex" and value.get("provider_session_id") == session
                            and value.get("lease_id") == wake.lease_id):
                        wake.acknowledge_remote(value.get("delivery_id"), wait=False)
                    continue
                if value.get("kind") in TERMINAL_KINDS:
                    if not owned_queue_envelope(value, session):
                        continue
                    wake.enqueue(value)
                emit(value)
        except (ValueError, OSError) as error:
            sys.stderr.write(f"x9bus: remote Codex watch stopped: {error}\n")
            return 3
        except KeyboardInterrupt:
            return 130
        finally:
            if process.poll() is None:
                process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            process.stdout.close()
            wake.close(wait=True)
            record.unlink(missing_ok=True)


def provider_session_from_env(provider: str) -> str | None:
    """The provider's own session id from its environment, when it sets one."""
    key = PROVIDER_SESSION_ENV.get(provider_token(provider))
    value = os.environ.get(key, "").strip() if key else ""
    return value or None


class NativeProviderModelReader:
    """Observe exact-session native metadata without joining the delivery path.

    A bounded tail finds recent metadata quickly. Older metadata is found by
    progressive overlapping backscan, once; subsequent reads follow appends.
    The lease keeps the observation and its native record receipt together.
    """

    READ_BYTES = 1 << 20
    RECORD_BYTES = 256 << 10
    DISCOVERY_ENTRIES = 20_000
    DISCOVERY_SECONDS = 0.1
    DISCOVERY_INTERVAL = 30.0
    SESSION_RE = re.compile(r"[A-Za-z0-9_-]{8,128}")
    MODEL_RE = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9._:/-]| [A-Za-z0-9]){0,127}")

    def __init__(
        self, provider: str, provider_session_id: str, *,
        home: Path | None = None, previous: dict[str, Any] | None = None,
    ) -> None:
        self.provider = provider_token(provider)
        self.session = provider_session_id
        self.home = (home if home is not None else Path.home()).resolve(strict=False)
        self.path: Path | None = None
        self.projection: dict[str, Any] = {}
        self._previous = previous
        self._may_restore = True
        self._next_discovery = 0.0
        self._reset_source()

    def _reset_source(self) -> None:
        self.projection = {}
        self._file_identity: tuple[int, int] | None = None
        self._last_size = 0
        self._last_mtime = 0
        self._head: tuple[int, int, str] | None = None
        self._identity_offset = 0
        self._append_offset: int | None = None
        self._append_anchor: str | None = None
        self._safe_offset = 0
        self._pending = b""
        self._discard_line = False
        self._backscan_end = 0
        self._candidate: dict[str, Any] | None = None

    def _discover(self) -> Path | None:
        if (self.provider not in ("codex", "claude-code")
                or not self.SESSION_RE.fullmatch(self.session)):
            return None
        deadline = time.monotonic() + self.DISCOVERY_SECONDS
        visited = 0

        def entries(directory: Path) -> Iterator[os.DirEntry[str]]:
            nonlocal visited
            with os.scandir(directory) as scan:
                for entry in scan:
                    visited += 1
                    if visited > self.DISCOVERY_ENTRIES or time.monotonic() > deadline:
                        raise ValueError("native metadata discovery exceeded its bound")
                    yield entry

        matches: list[Path] = []
        if self.provider == "codex":
            root = self.home / ".codex" / "sessions"
            for year in entries(root):
                if not re.fullmatch(r"\d{4}", year.name) or not year.is_dir(follow_symlinks=False):
                    continue
                for month in entries(Path(year.path)):
                    if not re.fullmatch(r"\d{2}", month.name) or not month.is_dir(follow_symlinks=False):
                        continue
                    for day in entries(Path(month.path)):
                        if not re.fullmatch(r"\d{2}", day.name) or not day.is_dir(follow_symlinks=False):
                            continue
                        for entry in entries(Path(day.path)):
                            if (entry.name.startswith("rollout-")
                                    and entry.name.endswith(f"-{self.session}.jsonl")
                                    and entry.is_file(follow_symlinks=False)):
                                matches.append(Path(entry.path))
                                if len(matches) > 1:
                                    return None
        else:
            root = self.home / ".claude" / "projects"
            for project in entries(root):
                if not project.is_dir(follow_symlinks=False):
                    continue
                candidate = Path(project.path) / f"{self.session}.jsonl"
                try:
                    metadata = candidate.stat(follow_symlinks=False)
                except FileNotFoundError:
                    continue
                if S_ISREG(metadata.st_mode):
                    matches.append(candidate)
                    if len(matches) > 1:
                        return None
        return matches[0] if len(matches) == 1 else None

    @staticmethod
    def _decode(raw: bytes) -> dict[str, Any] | None:
        try:
            value = json.loads(raw)
        except (UnicodeDecodeError, json.JSONDecodeError, RecursionError):
            return None
        return value if isinstance(value, dict) else None

    def _records(
        self, raw: bytes, start: int, aligned: bool,
    ) -> Iterator[tuple[dict[str, Any], int, bytes]]:
        position = start
        for index, line in enumerate(raw.splitlines(keepends=True)):
            offset = position
            position += len(line)
            if (index == 0 and not aligned) or not line.endswith(b"\n") or len(line) > self.RECORD_BYTES:
                continue
            value = self._decode(line)
            if value is not None:
                yield value, offset, line

    @staticmethod
    def _window(handle: Any, start: int, end: int) -> tuple[bytes, bool]:
        if start:
            handle.seek(start - 1)
            aligned = handle.read(1) == b"\n"
        else:
            aligned = True
            handle.seek(0)
        return handle.read(end - start), aligned

    def _is_identity(self, value: dict[str, Any]) -> bool:
        if self.provider == "codex":
            if value.get("type") != "session_meta":
                return False
            payload = value.get("payload")
            identity = payload.get("id") if isinstance(payload, dict) else None
        else:
            identity = value.get("sessionId")
            if identity is None:
                return False
        if identity != self.session:
            raise ValueError("native metadata belongs to another provider session")
        return True

    def _read_identity(self, handle: Any, size: int) -> tuple[int, int, str] | None:
        if self._head is not None:
            offset, length, _ = self._head
            handle.seek(offset)
            raw = handle.read(length)
            value = self._decode(raw)
            if value is not None and raw.endswith(b"\n") and self._is_identity(value):
                return offset, length, hashlib.sha256(raw).hexdigest()
            raise ValueError("native session identity record changed or became incomplete")
        if self.provider == "codex":
            handle.seek(0)
            raw = handle.readline(self.RECORD_BYTES + 1)
            value = self._decode(raw) if len(raw) <= self.RECORD_BYTES and raw.endswith(b"\n") else None
            if value is not None and self._is_identity(value):
                return 0, len(raw), hashlib.sha256(raw).hexdigest()
            return None
        # Claude has no session_meta header. Find an exact sessionId row by a
        # bounded progressive prefix scan, independently of the model tail.
        start = self._identity_offset
        end = min(size, start + self.READ_BYTES)
        raw, aligned = self._window(handle, start, end)
        for value, offset, line in self._records(raw, start, aligned):
            if self._is_identity(value):
                return offset, len(line), hashlib.sha256(line).hexdigest()
        self._identity_offset = max(0, end - min(self.RECORD_BYTES, self.READ_BYTES // 2))
        return None

    def _model_record(self, value: dict[str, Any], offset: int, raw: bytes) -> dict[str, Any] | None:
        if self.provider == "codex":
            if value.get("type") == "session_meta":
                self._is_identity(value)
            payload = value.get("payload")
            if value.get("type") != "turn_context" or not isinstance(payload, dict):
                return None
            model = payload.get("model")
            record_type = "codex.turn_context"
        else:
            # Source identity is checked separately. Other-session payloads
            # in an already validated source cannot replace its observation.
            message = value.get("message")
            if (value.get("type") != "assistant" or value.get("sessionId") != self.session
                    or value.get("isSidechain") is True or value.get("isSynthetic") is True
                    or not isinstance(message, dict)):
                return None
            model = message.get("model")
            record_type = "claude.assistant"
        if (not isinstance(model, str) or not self.MODEL_RE.fullmatch(model)
                or model.casefold() in ("synthetic", "unknown", "default", "auto")):
            return None
        timestamp = value.get("timestamp")
        return {
            "model": model, "record_type": record_type,
            "record_offset": offset, "record_length": len(raw),
            "record_timestamp": timestamp if isinstance(timestamp, str) and len(timestamp) <= 128 else None,
        }

    def _observe(self, value: dict[str, Any], offset: int, raw: bytes) -> None:
        candidate = self._model_record(value, offset, raw)
        if candidate is not None and (self._candidate is None or offset >= self._candidate["record_offset"]):
            self._candidate = candidate

    def _restore(self, handle: Any, metadata: Any) -> bool:
        if not self._may_restore:
            return False
        self._may_restore = False
        previous = self._previous or {}
        receipt = previous.get("model_provenance")
        if (not isinstance(receipt, dict) or self._head is None
                or receipt.get("provider") != self.provider
                or receipt.get("provider_session_id") != self.session
                or receipt.get("source") != str(self.path)
                or receipt.get("source_device") != metadata.st_dev
                or receipt.get("source_inode") != metadata.st_ino
                or receipt.get("identity_sha256") != self._head[2]):
            return False
        offset, length, cursor = (receipt.get(key) for key in ("record_offset", "record_length", "read_offset"))
        if (any(type(item) is not int for item in (offset, length, cursor))
                or offset < 0 or not 0 < length <= self.RECORD_BYTES
                or not offset + length <= cursor <= metadata.st_size):
            return False
        handle.seek(cursor - 1)
        if (handle.read(1) != b"\n"
                or self._cursor_anchor(handle, cursor) != receipt.get("read_offset_sha256")):
            return False
        handle.seek(offset)
        raw = handle.read(length)
        value = self._decode(raw) if raw.endswith(b"\n") else None
        candidate = self._model_record(value, offset, raw) if value is not None else None
        if (candidate is None or candidate["model"] != previous.get("model")
                or candidate["record_type"] != receipt.get("record_type")
                or candidate["record_timestamp"] != receipt.get("record_timestamp")):
            return False
        self._candidate = candidate
        self._append_offset = self._safe_offset = cursor
        return True

    @staticmethod
    def _cursor_anchor(handle: Any, offset: int) -> str:
        start = max(0, offset - 256)
        handle.seek(start)
        return hashlib.sha256(handle.read(offset - start)).hexdigest()

    def _backscan(self, handle: Any, end: int, *, initial: bool = False) -> None:
        start = max(0, end - self.READ_BYTES)
        raw, aligned = self._window(handle, start, end)
        for value, offset, line in self._records(raw, start, aligned):
            self._observe(value, offset, line)
        last_newline = raw.rfind(b"\n")
        if last_newline >= 0:
            self._safe_offset = max(self._safe_offset, start + last_newline + 1)
        if initial:
            self._append_offset = end
            partial = raw[last_newline + 1:]
            self._discard_line = (last_newline < 0 and start > 0) or len(partial) > self.RECORD_BYTES
            self._pending = b"" if self._discard_line else partial
        self._backscan_end = start + min(self.RECORD_BYTES, self.READ_BYTES // 2) if start else 0
        if self._candidate is not None:
            self._backscan_end = 0

    def _read_append(self, handle: Any, size: int) -> None:
        assert self._append_offset is not None
        start = self._append_offset
        handle.seek(start)
        raw = handle.read(min(self.READ_BYTES, size - start))
        self._append_offset += len(raw)
        combined = self._pending + raw
        position = start - len(self._pending)
        pieces = combined.split(b"\n")
        for line in pieces[:-1]:
            offset = position
            position += len(line) + 1
            self._safe_offset = position
            if self._discard_line:
                self._discard_line = False
                continue
            if len(line) + 1 <= self.RECORD_BYTES:
                value = self._decode(line)
                if value is not None:
                    self._observe(value, offset, line + b"\n")
        partial = pieces[-1]
        self._discard_line = self._discard_line or len(partial) > self.RECORD_BYTES
        self._pending = b"" if self._discard_line else partial

    def refresh(self) -> None:
        """Fail closed on ambiguous identity, fail soft for the mailbox."""
        now = time.monotonic()
        try:
            if now >= self._next_discovery:
                self._next_discovery = now + self.DISCOVERY_INTERVAL
                path = self._discover()
                if path != self.path:
                    self._reset_source()
                    self.path = path
            if self.path is None:
                return
            descriptor = os.open(self.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(descriptor, "rb") as handle:
                metadata = os.fstat(handle.fileno())
                if not S_ISREG(metadata.st_mode):
                    raise ValueError("native metadata source is not a regular file")
                identity = (metadata.st_dev, metadata.st_ino)
                if (identity != self._file_identity or metadata.st_size < self._last_size
                        or (metadata.st_size == self._last_size and metadata.st_mtime_ns != self._last_mtime)):
                    self._reset_source()
                    self._file_identity = identity
                head = self._read_identity(handle, metadata.st_size)
                if head is None:
                    self._last_size, self._last_mtime = metadata.st_size, metadata.st_mtime_ns
                    return
                if self._head is not None and head != self._head:
                    self._reset_source()
                    self._file_identity = identity
                if (self._append_offset is not None and self._append_anchor is not None
                        and self._cursor_anchor(handle, self._append_offset) != self._append_anchor):
                    # Truncate + regrow can retain both inode and header while
                    # replacing bytes already consumed by the append cursor.
                    self._reset_source()
                    self._file_identity = identity
                self._head = head
                if self._append_offset is None and not self._restore(handle, metadata):
                    self._backscan(handle, metadata.st_size, initial=True)
                else:
                    self._read_append(handle, metadata.st_size)
                    if self._candidate is None and self._backscan_end:
                        self._backscan(handle, self._backscan_end)
                assert self._append_offset is not None
                self._append_anchor = self._cursor_anchor(handle, self._append_offset)
                after = os.fstat(handle.fileno())
                current = self.path.stat(follow_symlinks=False)
                if (identity != (current.st_dev, current.st_ino) or after.st_size < metadata.st_size
                        or (after.st_size == metadata.st_size and after.st_mtime_ns != metadata.st_mtime_ns)):
                    raise ValueError("native metadata source changed during observation")
                self._last_size, self._last_mtime = after.st_size, after.st_mtime_ns
                self.projection = {}
                if self._candidate is not None and self._append_offset == after.st_size:
                    candidate = self._candidate
                    self.projection = {
                        "model": candidate["model"],
                        "model_provenance": {
                            "provider": self.provider, "provider_session_id": self.session,
                            "source": str(self.path), "source_device": metadata.st_dev,
                            "source_inode": metadata.st_ino, "identity_sha256": head[2],
                            **{key: value for key, value in candidate.items() if key != "model"},
                            "read_offset": self._safe_offset,
                            "read_offset_sha256": self._cursor_anchor(handle, self._safe_offset),
                        },
                    }
        except (OSError, ValueError, TypeError, OverflowError):
            self._reset_source()
            self.path = None
            self._next_discovery = now + self.DISCOVERY_INTERVAL


def process_is_alive(pid: Any) -> bool:
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def probe_process_identity(pid: int) -> dict[str, Any]:
    """Observe an incarnation and retain why observation failed, without argv in errors."""
    import subprocess

    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return {"identity": None, "error": "invalid_pid"}
    try:
        result = subprocess.run(
            ["/bin/ps", "-ww", "-p", str(pid), "-o", "lstart=", "-o", "state=", "-o", "command="],
            capture_output=True, text=True, check=False, timeout=2,
            env={**os.environ, "LC_ALL": "C"},
        )
    except PermissionError:
        return {"identity": None, "error": "process_probe_permission_denied"}
    except subprocess.TimeoutExpired:
        return {"identity": None, "error": "process_probe_timeout"}
    except OSError as error:
        return {"identity": None, "error": "process_probe_os_error", "errno": error.errno}
    except UnicodeError:
        return {"identity": None, "error": "process_probe_malformed"}
    fields = result.stdout.strip().split(None, 6)
    if result.returncode:
        denied = any(message in result.stderr for message in ("Operation not permitted", "Permission denied"))
        return {"identity": None,
                "error": "process_probe_permission_denied" if denied else "process_probe_exit",
                "exit_code": result.returncode}
    if len(fields) != 7:
        return {"identity": None, "error": "process_probe_malformed"}
    if fields[5].startswith(("T", "Z", "X")):
        return {"identity": None, "error": "process_not_running"}
    return {"identity": {"started": " ".join(fields[:5]), "command": fields[6]}, "error": None}


def process_identity(pid: int) -> dict[str, str] | None:
    """Observe one process incarnation and its complete invocation, never TTL."""
    return probe_process_identity(pid)["identity"]


def active_leases(root: Path, ttl_seconds: float) -> list[dict[str, Any]]:
    """Discover presence without deleting durable identity or recovery cursors.

    A missed heartbeat means offline, not forgotten.
    """
    leases: list[dict[str, Any]] = []
    now = time.time()
    lease_dir = root / "leases"
    try:
        candidates = list(lease_dir.glob("*.json"))
    except OSError:
        return []
    for path in candidates:
        value = read_json(path)
        heartbeat = value.get("heartbeat_unix") if value else None
        fresh = (
            isinstance(heartbeat, (int, float))
            and 0 <= now - float(heartbeat) <= ttl_seconds
        )
        if not value or value.get("schema") != LEASE_SCHEMA or not fresh:
            continue
        if value.get("active") is True:
            leases.append(value)
    return leases


def repository_context(workspace: Path) -> dict[str, str]:
    """Describe the attaching agent's directory; resolve linked worktrees to the repo name."""
    import subprocess

    directory = workspace.expanduser().resolve()
    result = {"workspace": str(directory)}
    try:
        probe = subprocess.run(
            ["git", "-C", str(directory), "rev-parse", "--show-toplevel", "--git-common-dir"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=2,
        )
        lines = probe.stdout.splitlines()
        if probe.returncode == 0 and len(lines) == 2:
            root = Path(lines[0]).resolve()
            common = (directory / lines[1]).resolve()
            repository = common.parent if common.name == ".git" else root
            result.update(repository_name=repository.name, repository_root=str(root))
    except (OSError, subprocess.SubprocessError):
        pass
    return result


def frame_context(environ: Any) -> dict[str, Any] | None:
    """Name the vc-frame pane that hosts this provider session, or None outside vc-frame.

    The follower is spawned from the agent's own shell, so it inherits the
    pane, session and terminal-host coordinates of that pane. Which vc-frame
    program answers is not part of the address: see frame_cli.
    """
    pane = str(environ.get("VC_FRAME_PANE_ID") or environ.get("ZELLIJ_PANE_ID") or "")
    session = str(environ.get("VC_FRAME_SESSION_NAME") or environ.get("ZELLIJ_SESSION_NAME") or "")
    if not pane.isdigit() or not session:
        return None
    host_pid = None
    for key in ("ALACRITTY_SOCKET", "ALACRITTY_LOG"):
        match = re.search(r"Alacritty-(\d+)\.(?:sock|log)$", str(environ.get(key) or ""))
        if match:
            host_pid = int(match.group(1))
            break
    return {
        "session": session,
        "pane_id": int(pane),
        "socket_dir": environ.get("VC_FRAME_SOCKET_DIR") or environ.get("ZELLIJ_SOCKET_DIR"),
        "host_bundle_id": environ.get("__CFBundleIdentifier"),
        "host_pid": host_pid,
    }


_FRAME_ENV_KEYS = frozenset({
    "VC_FRAME_PANE_ID",
    "ZELLIJ_PANE_ID",
    "VC_FRAME_SESSION_NAME",
    "ZELLIJ_SESSION_NAME",
    "VC_FRAME_SOCKET_DIR",
    "ZELLIJ_SOCKET_DIR",
    "__CFBundleIdentifier",
    "ALACRITTY_SOCKET",
    "ALACRITTY_LOG",
})

ITERM2_BUNDLE_ID = "com.googlecode.iterm2"
APPLE_TERMINAL_BUNDLE_ID = "com.apple.Terminal"
TERMINAL_HOSTS = {ITERM2_BUNDLE_ID: "iterm2", APPLE_TERMINAL_BUNDLE_ID: "apple-terminal"}
_TERM_PROGRAM_BUNDLES = {"iTerm.app": ITERM2_BUNDLE_ID, "Apple_Terminal": APPLE_TERMINAL_BUNDLE_ID}
_TERMINAL_ENV_KEYS = frozenset({
    "__CFBundleIdentifier",
    "TERM_PROGRAM",
    "ITERM_SESSION_ID",
    "TERM_SESSION_ID",
})
# iTerm2 exports `w0t5p0:<UUID>`; AppleScript's `id of session` is the UUID.
_ITERM_SESSION_RE = re.compile(
    r"(?:^|:)([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})$")


def terminal_tty(name: Any) -> str | None:
    """`ps` prints `ttys005`; the terminals' AppleScript speaks `/dev/ttys005`."""
    cleaned = str(name or "").strip()
    if not cleaned or cleaned in ("??", "-"):
        return None
    return cleaned if cleaned.startswith("/dev/") else "/dev/" + cleaned


def terminal_context(environ: Any, tty: Any = None) -> dict[str, Any] | None:
    """Name the iTerm2 or Terminal.app tab hosting a process, or None elsewhere.

    The bundle identifier the terminal exports wins over TERM_PROGRAM; any
    other host (vc-frame's own terminal, an editor's terminal) is not a tab
    this follower can bring to front.
    """
    bundle = str(environ.get("__CFBundleIdentifier") or "")
    if bundle not in TERMINAL_HOSTS:
        bundle = _TERM_PROGRAM_BUNDLES.get(str(environ.get("TERM_PROGRAM") or ""), "")
    if bundle not in TERMINAL_HOSTS:
        return None
    session_id = None
    if bundle == ITERM2_BUNDLE_ID:
        for key in ("ITERM_SESSION_ID", "TERM_SESSION_ID"):
            match = _ITERM_SESSION_RE.search(str(environ.get(key) or "").strip())
            if match:
                session_id = match.group(1)
                break
    return {
        "host": TERMINAL_HOSTS[bundle],
        "host_bundle_id": bundle,
        "tty": terminal_tty(tty),
        "session_id": session_id,
    }


def inherited_terminal_context(environ: Any) -> dict[str, Any] | None:
    """The terminal tab of the agent that spawned this follower.

    The tab comes from the inherited environment; its tty from the nearest
    process in this follower's ancestry that holds one.
    """
    terminal = terminal_context(environ)
    if terminal is None:
        return None
    procs = process_table()
    current = os.getpid()
    for _ in range(8):
        info = procs.get(current)
        if info is None:
            break
        tty = terminal_tty(info["tty"])
        if tty is not None:
            terminal["tty"] = tty
            break
        current = info["ppid"]
    return terminal


CODEX_APP_BUNDLE_ID = "com.openai.codex"
_CODEX_THREAD_RE = re.compile(r"[A-Za-z0-9_-]{8,128}")
#: Upper bound on directory entries one rollout lookup may visit.
CODEX_ROLLOUT_SCAN_ENTRIES = 20_000


class _CodexScanBound(Exception):
    """A rollout lookup visited more entries than it may."""


def codex_home(environ: Any) -> Path:
    """`$CODEX_HOME`, else `~/.codex`: the root of Codex's local thread store."""
    configured = str(environ.get("CODEX_HOME") or "").strip()
    return Path(configured).expanduser() if configured else Path.home() / ".codex"


def codex_rollout_path(codex_root: Path, thread_id: str) -> Path | None:
    """The rollout file of a Codex thread in the local store, or None.

    Codex writes a live thread to `sessions/YYYY/MM/DD/rollout-<stamp>-<id>.jsonl`
    and moves an archived one to `archived_sessions/` (sometimes compressed
    as `.jsonl.zst`). The Codex app opens `codex://threads/<id>` only for a
    thread found here; a Codex Cloud thread has no local rollout. Newest
    date directories are visited first and the walk is bounded.
    """
    if not isinstance(thread_id, str) or not _CODEX_THREAD_RE.fullmatch(thread_id):
        return None
    suffixes = (f"-{thread_id}.jsonl", f"-{thread_id}.jsonl.zst")
    visited = 0

    def entries(directory: Path) -> list[os.DirEntry[str]]:
        nonlocal visited
        try:
            with os.scandir(directory) as scan:
                found = list(scan)
        except OSError:
            return []
        visited += len(found)
        if visited > CODEX_ROLLOUT_SCAN_ENTRIES:
            raise _CodexScanBound
        return found

    def dated(directory: Path, pattern: str) -> list[Path]:
        newest_first = sorted(entries(directory), key=lambda entry: entry.name, reverse=True)
        return [Path(entry.path) for entry in newest_first
                if re.fullmatch(pattern, entry.name) and entry.is_dir(follow_symlinks=False)]

    def rollout(directory: Path) -> Path | None:
        for entry in entries(directory):
            if (entry.name.startswith("rollout-") and entry.name.endswith(suffixes)
                    and entry.is_file(follow_symlinks=False)):
                return Path(entry.path)
        return None

    try:
        for year in dated(codex_root / "sessions", r"\d{4}"):
            for month in dated(year, r"\d{2}"):
                for day in dated(month, r"\d{2}"):
                    found = rollout(day)
                    if found is not None:
                        return found
        return rollout(codex_root / "archived_sessions")
    except _CodexScanBound:
        return None


def codex_remote_ancestor(procs: dict[int, dict[str, Any]], pid: int) -> bool:
    """Whether a process in `pid`'s ancestry is a Codex Cloud exec-server.

    The Codex app runs a cloud thread's tools through
    `codex … exec-server --remote <url> …`; a local thread's tools never pass
    through such a process.
    """
    current = pid
    seen: set[int] = set()
    for _ in range(16):
        info = procs.get(current)
        if info is None or current in seen:
            break
        seen.add(current)
        tokens = str(info.get("command") or "").split()
        if "exec-server" in tokens:
            server = tokens.index("exec-server")
            if (any(Path(token).name == "codex" for token in tokens[:server])
                    and any(token == "--remote" or token.startswith("--remote=")
                            for token in tokens[server + 1:])):
                return True
        current = info.get("ppid")
    return False


def codex_context(provider: str, thread_id: Any, *, rollout: bool, remote: bool) -> dict[str, Any] | None:
    """Name the Codex app thread of a Codex follower, or None for other providers.

    The thread id is the provider session id the lease already records;
    `rollout` says whether the local store can open it, `remote` whether the
    follower runs under a Codex Cloud exec-server.
    """
    if provider != "codex" or not isinstance(thread_id, str) or not _CODEX_THREAD_RE.fullmatch(thread_id):
        return None
    return {
        "thread_id": thread_id,
        "app_bundle_id": CODEX_APP_BUNDLE_ID,
        "rollout": bool(rollout),
        "remote": bool(remote),
    }


def process_environ(pid: int) -> dict[str, str]:
    """Extract vc-frame and terminal-host environment variables from a live process via `ps eww`."""
    import subprocess

    try:
        result = subprocess.run(
            ["/bin/ps", "eww", "-o", "command=", "-p", str(pid)],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False,
            timeout=2, env={**os.environ, "LC_ALL": "C"},
        )
    except (OSError, subprocess.TimeoutExpired):
        return {}
    if result.returncode != 0:
        return {}
    extracted: dict[str, str] = {}
    for token in result.stdout.split():
        if "=" not in token:
            continue
        key, value = token.split("=", 1)
        if key in _FRAME_ENV_KEYS or key in _TERMINAL_ENV_KEYS:
            extracted[key] = value
    return extracted


def tty_window_and_access(tty_name: str) -> dict[str, Any] | None:
    """Read slave PTY window size (rows, cols) and st_atime for live attach coupling."""
    import struct
    import termios

    cleaned = (tty_name or "").strip()
    if not cleaned or cleaned == "??":
        return None
    path = "/dev/" + cleaned.lstrip("/")
    if path.startswith("/dev/dev/"):
        path = path[4:]
    descriptor: int | None = None
    try:
        metadata = os.stat(path)
        descriptor = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        packed = fcntl.ioctl(descriptor, termios.TIOCGWINSZ, b"\x00" * 8)
        rows, cols = struct.unpack("HHHH", packed)[:2]
        return {"path": path, "atime": metadata.st_atime, "winsz": (rows, cols)}
    except OSError:
        return None
    finally:
        if descriptor is not None:
            try:
                os.close(descriptor)
            except OSError:
                pass


def process_table() -> dict[int, dict[str, Any]]:
    """Snapshot live processes `{pid: {pid, ppid, tty, command}}`."""
    import subprocess

    try:
        result = subprocess.run(
            ["/bin/ps", "-axo", "pid=,ppid=,tty=,command="],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False,
            timeout=2, env={**os.environ, "LC_ALL": "C"},
        )
    except (OSError, subprocess.TimeoutExpired):
        return {}
    if result.returncode != 0:
        return {}
    table: dict[int, dict[str, Any]] = {}
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 3)
        if len(parts) < 4:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        table[pid] = {"pid": pid, "ppid": ppid, "tty": parts[2], "command": parts[3]}
    return table


def resolve_claude_frame_context(
    provider_session_id: str,
    *,
    home: Path | None = None,
) -> dict[str, Any] | None:
    """Resolve the vc-frame pane hosting a Claude Code session.

    Handles both direct interactive `claude` processes inside a vc-frame pane
    and `claude daemon` (`--bg-pty-host`) workers viewed through a `claude agents`
    or `claude attach` client running inside a vc-frame pane.
    """
    return _resolve_claude_host_context(
        provider_session_id, home=home,
        extract=lambda pid, _info: frame_context(process_environ(pid)),
        skip_daemon_hosted=False,
    )


def resolve_claude_terminal_context(
    provider_session_id: str,
    *,
    home: Path | None = None,
) -> dict[str, Any] | None:
    """Resolve the iTerm2 or Terminal.app tab hosting a Claude Code session.

    Same discovery as resolve_claude_frame_context. A daemon worker
    (`--bg-pty-host`) inherits the environment of whichever terminal started
    the daemon, so its own process tree never names its tab; only the
    attached `claude agents` or `claude attach` client does.
    """
    return _resolve_claude_host_context(
        provider_session_id, home=home,
        extract=lambda pid, info: terminal_context(process_environ(pid), info.get("tty")),
        skip_daemon_hosted=True,
    )


def _resolve_claude_host_context(
    provider_session_id: str,
    *,
    home: Path | None,
    extract: Callable[[int, dict[str, Any]], dict[str, Any] | None],
    skip_daemon_hosted: bool,
) -> dict[str, Any] | None:
    """Find the host context `extract` reads off the process that shows a Claude Code session."""
    if not isinstance(provider_session_id, str) or not provider_session_id.strip():
        return None
    claude_home = (home.expanduser() if home is not None else Path.home()) / ".claude"
    short = provider_session_id[:8]
    procs = process_table()
    if not procs:
        return None

    sessions_dir = claude_home / "sessions"
    target_pids: list[int] = []
    other_session_pids: list[int] = []
    try:
        session_files = sorted(sessions_dir.glob("*.json"))
    except OSError:
        session_files = []
    for session_file in session_files:
        record = read_json(session_file)
        if not isinstance(record, dict):
            continue
        pid = record.get("pid")
        if not isinstance(pid, int) or pid not in procs:
            continue
        if record.get("sessionId") == provider_session_id:
            target_pids.append(pid)
        elif isinstance(record.get("sessionId"), str):
            other_session_pids.append(pid)

    roster = read_json(claude_home / "daemon" / "roster.json")
    worker_record: dict[str, Any] | None = None
    if isinstance(roster, dict) and isinstance(roster.get("workers"), dict):
        workers = roster["workers"]
        candidate = workers.get(short)
        if isinstance(candidate, dict) and candidate.get("sessionId") in (None, provider_session_id):
            worker_record = candidate
        else:
            for item in workers.values():
                if isinstance(item, dict) and item.get("sessionId") == provider_session_id:
                    worker_record = item
                    break
    if isinstance(worker_record, dict):
        wpid = worker_record.get("pid")
        if isinstance(wpid, int) and wpid in procs and wpid not in target_pids:
            target_pids.append(wpid)

    # 1. Direct or ancestor host environment on the session process tree.
    visited: set[int] = set()
    for start_pid in target_pids:
        if skip_daemon_hosted and _daemon_hosted(start_pid, procs):
            continue
        current = start_pid
        for _ in range(8):
            if current <= 1 or current in visited or current not in procs:
                break
            visited.add(current)
            frame = extract(current, procs[current])
            if frame is not None:
                return frame
            current = procs[current]["ppid"]

    # 2. Collect live `claude` client processes running inside a known host.
    frame_clients: list[dict[str, Any]] = []
    for pid, info in procs.items():
        command = info["command"]
        if "claude" not in command or "--bg-pty-host" in command:
            continue
        if skip_daemon_hosted and _daemon_hosted(pid, procs):
            continue
        frame = extract(pid, info)
        if frame is None:
            continue
        # Direct CLI match (`claude --resume <id>` or `claude attach <short>`).
        if provider_session_id in command or (
            len(short) >= 8 and re.search(rf"\battach\s+{re.escape(short)}\b", command)
        ):
            return frame
        frame_clients.append({
            "pid": pid,
            "tty": info["tty"],
            "tinfo": tty_window_and_access(info["tty"]),
            "frame": frame,
        })

    if not frame_clients:
        return None

    # 3. Live PTY coupling (`TIOCGWINSZ` + `st_atime`) between `claude agents`
    # client TTY and attached `--bg-pty-host` worker slave TTY.
    worker_ttys = [
        tinfo for pid in target_pids
        if (tinfo := tty_window_and_access(procs[pid]["tty"])) is not None
    ]
    if worker_ttys:
        other_ttys = [
            tinfo for pid in other_session_pids
            if (tinfo := tty_window_and_access(procs[pid]["tty"])) is not None
        ]
        best_frame: dict[str, Any] | None = None
        best_delta = 2.0
        for client in frame_clients:
            ctty = client["tinfo"]
            if ctty is None:
                continue
            deltas = [
                abs(ctty["atime"] - wtty["atime"])
                for wtty in worker_ttys
                if wtty["winsz"] == ctty["winsz"]
            ]
            if not deltas:
                continue
            delta = min(deltas)
            if delta > best_delta:
                continue
            closer_other = any(
                otty["winsz"] == ctty["winsz"]
                and abs(ctty["atime"] - otty["atime"]) + 1e-6 < delta
                for otty in other_ttys
            )
            if not closer_other:
                best_delta = delta
                best_frame = client["frame"]
        if best_frame is not None:
            return best_frame

    # 4. Fallback when PTY ioctl/stat is unavailable (e.g. synthetic test doubles):
    # match the client's latest `attach-journal` gesture to `firedInteractiveMarks`.
    marks = worker_record.get("firedInteractiveMarks") if isinstance(worker_record, dict) else None
    if not worker_ttys and isinstance(marks, list) and marks:
        loaded_pairs = {
            (m.get("msgsLoaded"), m.get("msgsInJsonl"))
            for m in marks
            if isinstance(m, dict)
            and m.get("kind") == "loaded"
            and isinstance(m.get("msgsLoaded"), int)
            and isinstance(m.get("msgsInJsonl"), int)
        }
        ready_counts = {
            m.get("msgsRenderedAtFirstPaint")
            for m in marks
            if isinstance(m, dict)
            and m.get("kind") == "ready"
            and isinstance(m.get("msgsRenderedAtFirstPaint"), int)
        }
        journal_dir = claude_home / "daemon" / "attach-journal"
        latest_by_pid: dict[int, dict[str, Any]] = {}
        try:
            journal_files = list(journal_dir.glob("*.json"))
        except OSError:
            journal_files = []
        for journal_file in journal_files:
            entry = read_json(journal_file)
            if not isinstance(entry, dict):
                continue
            cpid = entry.get("pid")
            started = entry.get("startedAtEpochMs")
            if not isinstance(cpid, int) or not isinstance(started, (int, float)):
                continue
            prev = latest_by_pid.get(cpid)
            if prev is None or started >= prev.get("startedAtEpochMs", 0):
                latest_by_pid[cpid] = entry
        for client in frame_clients:
            entry = latest_by_pid.get(client["pid"])
            if not isinstance(entry, dict):
                continue
            pair = (entry.get("msgsLoaded"), entry.get("msgsInJsonl"))
            rendered = entry.get("msgsRenderedAtFirstPaint")
            if (loaded_pairs and pair in loaded_pairs) or (
                ready_counts and rendered in ready_counts
            ):
                return client["frame"]

    return None


def _daemon_hosted(pid: int, procs: dict[int, dict[str, Any]]) -> bool:
    """Whether a `claude daemon` PTY host (`--bg-pty-host`) runs this process."""
    current = pid
    for _ in range(8):
        info = procs.get(current)
        if info is None or current <= 1:
            return False
        if "--bg-pty-host" in info["command"]:
            return True
        current = info["ppid"]
    return False


def frame_cli(environ: Any) -> str | None:
    """The public `vc-frame` on PATH, resolved at each action.

    Contract of the vibecrafted maintainer (Leo, 2026-10-19): an external
    client runs the public command; VIBECRAFTED_VC_FRAME_BIN pins Vibecrafted's
    internal engine and is not a fallback. PATH semantics belong to Vibecrafted.
    """
    import shutil

    return shutil.which("vc-frame", path=environ.get("PATH"))


def panel_focus_request(raw: str) -> dict[str, Any] | None:
    """Decode one panel-focus request row; every other bus row is None."""
    if AGENT_PANEL_FOCUS_SCHEMA not in raw:
        return None
    try:
        event = json.loads(raw)
    except json.JSONDecodeError:
        return None
    if (not isinstance(event, dict) or event.get("schema") != AGENT_PANEL_FOCUS_SCHEMA
            or event.get("kind") != "focus_agent_panel"
            or not re.fullmatch(r"[0-9a-f]{24}", str(event.get("request_id") or ""))):
        return None
    return event


def run_panel_focus(frame: dict[str, Any]) -> tuple[str, int | None]:
    """Focus one pane; vc-frame switches the client to the pane's tab first."""
    import subprocess

    binary = frame_cli(os.environ)
    if not binary:
        return "error", None
    environ = {**os.environ, "ZELLIJ_SESSION_NAME": frame["session"],
               "VC_FRAME_SESSION_NAME": frame["session"]}
    if frame.get("socket_dir"):
        environ.update(ZELLIJ_SOCKET_DIR=frame["socket_dir"], VC_FRAME_SOCKET_DIR=frame["socket_dir"])
    try:
        result = subprocess.run(
            [binary, "action", "focus-pane-id", f"terminal_{frame['pane_id']}"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False,
            timeout=PANEL_FOCUS_TIMEOUT_SECONDS, env=environ,
        )
    except (OSError, subprocess.TimeoutExpired):
        return "error", None
    if result.returncode == 0:
        return "focused", 0
    # The server answers a focused or a missing pane with a nonzero exit and
    # a message; neither is a transport failure.
    message = f"{result.stdout}\n{result.stderr}"
    if "already focused" in message:
        return "already_focused", result.returncode
    if "not found" in message:
        return "pane_missing", result.returncode
    return "error", result.returncode


OSASCRIPT = "/usr/bin/osascript"

# Values arrive as `argv`, never spliced into the script text.
_ITERM2_FOCUS_SCRIPT = """
on run argv
    set wantedID to item 1 of argv
    set wantedTTY to item 2 of argv
    tell application id "com.googlecode.iterm2"
        repeat with aWindow in windows
            repeat with aTab in tabs of aWindow
                repeat with aSession in sessions of aTab
                    set matched to false
                    if wantedID is not "" then
                        set matched to ((id of aSession) is wantedID)
                    else
                        set matched to ((tty of aSession) is wantedTTY)
                    end if
                    if matched then
                        select aWindow
                        tell aTab to select
                        tell aSession to select
                        activate
                        return "focused"
                    end if
                end repeat
            end repeat
        end repeat
    end tell
    return "missing"
end run
"""

_APPLE_TERMINAL_FOCUS_SCRIPT = """
on run argv
    set wantedTTY to item 1 of argv
    tell application id "com.apple.Terminal"
        repeat with aWindow in windows
            repeat with aTab in tabs of aWindow
                if (tty of aTab) is wantedTTY then
                    set selected of aTab to true
                    set frontmost of aWindow to true
                    set index of aWindow to 1
                    activate
                    return "focused"
                end if
            end repeat
        end repeat
    end tell
    return "missing"
end run
"""


def terminal_focus_target(terminal: dict[str, Any]) -> str:
    """The `target` a focus result names for a terminal tab."""
    return "iterm2" if terminal.get("host") == "iterm2" else "terminal"


def run_terminal_focus(terminal: dict[str, Any]) -> tuple[str, int | None]:
    """Select this agent's own iTerm2 session or Terminal.app tab and bring it to front."""
    import subprocess

    # Arguments follow the script, so none may read as an osascript option:
    # a session id is a UUID and a tty a /dev path, or the value is dropped.
    session_id = str(terminal.get("session_id") or "")
    session_id = session_id if _ITERM_SESSION_RE.fullmatch(session_id) else ""
    tty = str(terminal.get("tty") or "")
    tty = tty if tty.startswith("/dev/") else ""
    if terminal.get("host") == "iterm2":
        if not session_id and not tty:
            return "terminal_missing", None
        command = [OSASCRIPT, "-e", _ITERM2_FOCUS_SCRIPT, session_id, tty]
    elif terminal.get("host") == "apple-terminal":
        if not tty:
            return "terminal_missing", None
        command = [OSASCRIPT, "-e", _APPLE_TERMINAL_FOCUS_SCRIPT, tty]
    else:
        return "error", None
    try:
        result = subprocess.run(
            command, stdin=subprocess.DEVNULL, capture_output=True, text=True,
            check=False, timeout=PANEL_FOCUS_TIMEOUT_SECONDS,
        )
    except (OSError, subprocess.TimeoutExpired):
        return "error", None
    if result.returncode == 0:
        answer = result.stdout.strip()
        if answer == "focused":
            return "focused", 0
        if answer == "missing":
            return "terminal_missing", 0
        return "error", 0
    # -1743 is errAEEventNotPermitted: the user declined, or never granted,
    # Automation control of the terminal.
    message = f"{result.stdout}\n{result.stderr}".casefold()
    if "-1743" in message or "not allowed to send apple events" in message \
            or "not authorized to send apple events" in message:
        return "automation_denied", result.returncode
    return "error", result.returncode


class SessionLease:
    """One provider-session cursor and active-name heartbeat."""

    FRAME_DISCOVERY_INTERVAL = 5.0
    CODEX_ROLLOUT_RESCAN_INTERVAL = 30.0

    def __init__(
        self,
        *,
        root: Path,
        provider: str,
        provider_session_id: str,
        name: str | None,
        bus: Path,
        requested_id: str | None,
        ttl_seconds: float,
        follow_from_end: bool,
        coalesce: bool = False,
        provider_metadata_home: Path | None = None,
        workspace: Path | None = None,
        display_name: str | None = None,
    ) -> None:
        self.root = root
        self.provider = provider_token(provider)
        self.provider_session_id = provider_session_id
        self.name = name.casefold() if name else None
        # The spelling for people; `name` stays the casefolded identity.
        self.display_name = (display_name or "").strip() or None
        self.bus = str(bus.expanduser().resolve(strict=False))
        self.ttl_seconds = ttl_seconds
        self.coalesce = coalesce
        self.process_identity = process_identity(os.getpid())
        self._provider_metadata_home = provider_metadata_home
        self._inherited_frame = frame_context(os.environ)
        self.frame = self._inherited_frame
        # A Claude Code follower may run under a daemon that a different
        # terminal started; its tab is resolved from the session's process.
        self._inherited_terminal = (
            inherited_terminal_context(os.environ) if self.provider != "claude-code" else None
        )
        self.terminal = self._inherited_terminal
        self._next_frame_discovery = 0.0
        # A Codex follower's thread opens in the Codex app from its local store.
        self._codex_root = (
            provider_metadata_home / ".codex" if provider_metadata_home is not None
            else codex_home(os.environ)
        )
        self._codex_remote = (
            codex_remote_ancestor(process_table(), os.getpid()) if self.provider == "codex" else False
        )
        self._codex_rollout: Path | None = None
        self._next_codex_rollout_scan = 0.0
        self.codex: dict[str, Any] | None = None
        # Monotonic time of the last lease write; paces idle heartbeats.
        self.persisted_at = 0.0
        self.focused_requests: set[str] = set()
        canonical_lease_id = lease_identifier(provider, provider_session_id)
        if requested_id and requested_id != canonical_lease_id:
            raise ValueError(
                "explicit lease id does not belong to this provider session"
            )
        self.lease_id = canonical_lease_id
        if not SAFE_LEASE_RE.fullmatch(self.lease_id):
            raise ValueError("lease id must be 8-80 letters, digits, '_' or '-'")
        self.path = root / "leases" / f"{self.lease_id}.json"
        self.lock_path = root / "leases" / f"{self.lease_id}.lock"
        self.lock_descriptor: int | None = None
        self._acquire_lock()
        try:
            previous = read_json(self.path)
            self.wakeup_configuration = previous.get("wakeup_configuration") if previous else None
            if previous is None and self.path.exists():
                raise ValueError(
                    f"lease {self.lease_id} has unreadable recovery state; "
                    "preserved on disk, attachment refused"
                )
            if previous is not None and not self._matches(previous):
                raise ValueError(
                    f"lease {self.lease_id} belongs to a different provider session or bus"
                )
            self.resumed = False
            self.cursor = 0
            self.last_sequence: Any = None
            self.pending: dict[str, dict[str, Any]] = {}
            self.held: dict[str, dict[str, Any]] = {}
            self.withdrawn_held: dict[str, dict[str, Any]] = {}
            self.unclosed_channel_messages: dict[str, dict[str, Any]] = {}
            self.channel_publication_refusals: dict[str, dict[str, Any]] = {}
            if previous and self._matches(previous):
                heartbeat = previous.get("heartbeat_unix")
                fresh = (
                    isinstance(heartbeat, (int, float))
                    and time.time() - float(heartbeat) <= ttl_seconds
                )
                other_pid = previous.get("pid")
                if (
                    fresh
                    and previous.get("active") is True
                    and other_pid != os.getpid()
                    and process_is_alive(other_pid)
                ):
                    raise RuntimeError(
                        f"lease {self.lease_id} is active in pid={other_pid}; "
                        "poll that follower handle"
                    )
                saved_cursor = previous.get("cursor")
                if type(saved_cursor) is not int or saved_cursor < 0:
                    raise ValueError(
                        f"lease {self.lease_id} has an invalid recovery cursor; "
                        "preserved on disk, attachment refused"
                    )
                self.cursor = saved_cursor
                try:
                    extent = generation_metadata(Path(self.bus)).st_size
                except OSError:
                    extent = None
                if extent is not None and self.cursor > extent:
                    # Compare logical positions across all journal generations.
                    # Rotation keeps the stream; only a genuinely shorter
                    # journal invalidates the recovered cursor and documents.
                    self.cursor = 0
                    previous["unclosed_channel_messages"] = {}
                    previous["channel_publication_refusals"] = {}
                self.last_sequence = previous.get("last_sequence")
                # The follower's requested name outranks the recovered lease
                # name: a channel rename (detach + attach under a new name)
                # must take effect on resume, or the lease pins its first
                # name forever and direct routing to the new name goes deaf
                # while broadcasts still arrive.
                self.name = self.name or previous.get("name")
                pending = previous.get("pending", [])
                if not isinstance(pending, list) or any(
                    not isinstance(payload, dict)
                    or not isinstance(payload.get("delivery_id"), str)
                    or payload.get("lease_id") != self.lease_id
                    or payload.get("provider") != self.provider
                    or payload.get("provider_session_id") != self.provider_session_id
                    or not re.fullmatch(r"[0-9a-f]{24}", payload["delivery_id"])
                    for payload in pending
                ):
                    raise ValueError(
                        "invalid pending deliveries; recovery state preserved"
                    )
                self.pending = {payload["delivery_id"]: payload for payload in pending}
                if len(self.pending) != len(pending):
                    raise ValueError(
                        "duplicate pending identities; recovery state preserved"
                    )
                held = previous.get("held", {})
                if (not isinstance(held, dict) or any(
                        not isinstance(payload, dict) or payload.get("delivery_id") != identity
                        or not re.fullmatch(r"[0-9a-f]{24}", identity)
                        or payload.get("lease_id") != self.lease_id
                        or payload.get("provider") != self.provider
                        or payload.get("provider_session_id") != self.provider_session_id
                        or payload.get("bus") != self.bus
                        or not held_identity(payload)
                        or hold_timestamp(payload.get("hold_until")) is None
                        or identity in self.pending for identity, payload in held.items())):
                    raise ValueError("invalid held deliveries; recovery state preserved")
                self.held = held
                withdrawn = previous.get("withdrawn_held", {})
                if (not isinstance(withdrawn, dict) or any(
                        not isinstance(row, dict) or row.get("delivery_id") != identity
                        or row.get("kind") != "delivery_withdrawn"
                        or row.get("lease_id") != self.lease_id
                        or not re.fullmatch(r"[0-9a-f]{24}", identity)
                        or "text" in row or "revisions" in row
                        for identity, row in withdrawn.items())):
                    raise ValueError("invalid held withdrawal receipts; recovery state preserved")
                self.withdrawn_held = withdrawn
                documents = previous.get("unclosed_channel_messages", {})
                if (not isinstance(documents, dict) or len(documents) > EvidenceNormalizer.MAX_TRACKED_SESSIONS
                        or any(not isinstance(document, dict)
                            or document.get("session_id") != session
                            or channel_of_session(session) is None
                            or document.get("message_id") != channel_message_identity(session)
                            or document.get("status") not in LIVE_STATUSES
                            or not isinstance(document.get("text"), str)
                            or not isinstance(document.get("occurrences"), list)
                            or any(not isinstance(item, dict) for item in document["occurrences"])
                            or document.get("producer_schema") != EVIDENCE_SCHEMA
                            or not self.admits_channel_event(document)
                            for session, document in documents.items())):
                    raise ValueError("invalid unclosed channel messages; recovery state preserved")
                self.unclosed_channel_messages = documents
                refusals = previous.get("channel_publication_refusals", {})
                if (not isinstance(refusals, dict) or any(
                        not isinstance(receipt, dict)
                        or channel_publication_refusal_session(receipt) != session
                        or (not self.admits_channel_event(receipt)
                            and not has_valid_frozen_recipients(receipt))
                        for session, receipt in refusals.items())):
                    raise ValueError("invalid publication refusals; recovery state preserved")
                self.channel_publication_refusals = refusals
                self.resumed = True
            elif follow_from_end:
                try:
                    self.cursor = generation_metadata(bus).st_size
                except FileNotFoundError:
                    self.cursor = 0
            self._provider_model_reader: NativeProviderModelReader | None = None
            try:
                self._provider_model_reader = NativeProviderModelReader(
                    self.provider, self.provider_session_id,
                    home=provider_metadata_home, previous=previous,
                )
            except (OSError, RuntimeError):
                # Native provider metadata is optional, unlike lease recovery.
                pass
            self.refresh_provider_model()
            self.repository_context = (
                repository_context(workspace) if workspace is not None
                else {key: previous[key] for key in ("workspace", "repository_name", "repository_root")
                      if previous and isinstance(previous.get(key), str)}
            )
            for receipt in list(self.channel_publication_refusals.values()):
                self.retire_channel_publication(receipt)
            self.persist(active=True)
            for receipt in self.withdrawn_held.values():
                self._record_hold_withdrawal(receipt)
        except BaseException:
            self._release_lock()
            raise

    def _acquire_lock(self) -> None:
        self.lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor = os.open(self.lock_path, os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            os.close(descriptor)
            raise RuntimeError(
                f"lease {self.lease_id} already has an active follower; poll that handle"
            ) from error
        self.lock_descriptor = descriptor

    def _release_lock(self) -> None:
        if self.lock_descriptor is None:
            return
        try:
            fcntl.flock(self.lock_descriptor, fcntl.LOCK_UN)
        finally:
            os.close(self.lock_descriptor)
            self.lock_descriptor = None

    def _matches(self, value: dict[str, Any]) -> bool:
        return (
            value.get("schema") == LEASE_SCHEMA
            and value.get("lease_id") == self.lease_id
            and value.get("provider") == self.provider
            and value.get("provider_session_id") == self.provider_session_id
            and value.get("bus") == self.bus
        )

    def persist(
        self,
        *,
        active: bool,
        cursor: int | None = None,
        sequence: Any = None,
    ) -> None:
        if cursor is not None:
            self.cursor = cursor
        if sequence is not None:
            self.last_sequence = sequence
        self.persisted_at = time.monotonic()
        atomic_json(
            self.path,
            {
                "schema": LEASE_SCHEMA,
                "lease_id": self.lease_id,
                "provider": self.provider,
                "provider_session_id": self.provider_session_id,
                "name": self.name,
                "display_name": self.display_name,
                "bus": self.bus,
                "cursor": self.cursor,
                "last_sequence": self.last_sequence,
                "pending": list(self.pending.values()),
                "held": self.held,
                "withdrawn_held": self.withdrawn_held,
                "unclosed_channel_messages": self.unclosed_channel_messages,
                "channel_publication_refusals": self.channel_publication_refusals,
                "active": active,
                "pid": os.getpid(),
                "process_identity": self.process_identity,
                "heartbeat_unix": time.time(),
                "updated_at": utc_now(),
                "frame": self.frame,
                "terminal": self.terminal,
                "codex": self.codex,
                **self.repository_context,
                **({"wakeup_configuration": self.wakeup_configuration} if self.wakeup_configuration else {}),
                **(self._provider_model_reader.projection if self._provider_model_reader is not None else {}),
            },
        )

    def refresh_frame_context(self, *, force: bool = False) -> bool:
        """Re-resolve a Claude Code session's pane and terminal tab; True when either moved."""
        if self.provider != "claude-code":
            return False
        now = time.monotonic()
        if not force and now < self._next_frame_discovery:
            return False
        self._next_frame_discovery = now + self.FRAME_DISCOVERY_INTERVAL
        changed = False
        if self._inherited_frame is None:
            resolved = resolve_claude_frame_context(
                self.provider_session_id,
                home=self._provider_metadata_home,
            )
            changed = resolved != self.frame
            self.frame = resolved
        terminal = resolve_claude_terminal_context(
            self.provider_session_id,
            home=self._provider_metadata_home,
        )
        changed = changed or terminal != self.terminal
        self.terminal = terminal
        return changed

    def refresh_codex_context(self) -> None:
        """Re-check whether Codex's local store holds this thread's rollout.

        A found rollout is re-checked by path on every heartbeat; a missing
        one is searched again at most every CODEX_ROLLOUT_RESCAN_INTERVAL, so
        a thread whose rollout appears later becomes openable.
        """
        if self.provider != "codex":
            return
        if self._codex_rollout is not None and not self._codex_rollout.is_file():
            # Archiving moves the rollout; look for it again right away.
            self._codex_rollout = None
            self._next_codex_rollout_scan = 0.0
        now = time.monotonic()
        if self._codex_rollout is None and now >= self._next_codex_rollout_scan:
            self._next_codex_rollout_scan = now + self.CODEX_ROLLOUT_RESCAN_INTERVAL
            self._codex_rollout = codex_rollout_path(self._codex_root, self.provider_session_id)
        self.codex = codex_context(
            self.provider, self.provider_session_id,
            rollout=self._codex_rollout is not None, remote=self._codex_remote,
        )

    def _observed_context(self) -> tuple[Any, ...]:
        """The lease fields that only the heartbeat refresh can move."""
        projection = self._provider_model_reader.projection if self._provider_model_reader is not None else {}
        return copy.deepcopy((projection, self.frame, self.terminal, self.codex))

    def refresh_provider_model(self) -> bool:
        """Re-read model, pane, tab and Codex thread; True when any of them moved."""
        before = self._observed_context()
        if self._provider_model_reader is not None:
            self._provider_model_reader.refresh()
        self.refresh_frame_context()
        self.refresh_codex_context()
        return self._observed_context() != before

    def heartbeat_persist_interval(self) -> float:
        """Longest an unchanged lease waits for a rewrite: well inside its TTL."""
        return min(30.0, max(1.0, self.ttl_seconds / 4.0))

    def heartbeat(self, *, cursor: int) -> bool:
        """Refresh observed context and rewrite the lease only when it says something new.

        Every state change outside this path persists itself. An idle follower
        therefore rewrites its lease when the cursor or observed context moves,
        or when the heartbeat would otherwise age toward the TTL; not every
        second. Returns True when the lease was written.
        """
        changed = self.refresh_provider_model()
        if (changed or cursor != self.cursor
                or time.monotonic() - self.persisted_at >= self.heartbeat_persist_interval()):
            self.persist(active=True, cursor=cursor)
            return True
        return False

    def focus_panel(self, request: dict[str, Any]) -> dict[str, Any] | None:
        """Answer one click on this agent's row; None for another lease or a repeat.

        The model is not woken and the mailbox is untouched: the follower
        owns the pane coordinates and acts on them itself.
        """
        if (request.get("lease_id") != self.lease_id
                or request.get("provider") != self.provider
                or request.get("provider_session_id") != self.provider_session_id
                or request.get("bus") != self.bus
                or request["request_id"] in self.focused_requests):
            return None
        self.focused_requests.add(request["request_id"])
        started = time.monotonic()
        emitted = hold_timestamp(request.get("emitted_at"))
        status: str
        exit_code: int | None = None
        if emitted is None or time.time() - emitted > PANEL_FOCUS_FRESH_SECONDS:
            status = "stale"
        else:
            if self.refresh_frame_context(force=True):
                self.persist(active=True)
            # A known Frame pane wins; a terminal tab answers otherwise.
            if self.frame is not None:
                status, exit_code = run_panel_focus(self.frame)
            elif self.terminal is not None:
                status, exit_code = run_terminal_focus(self.terminal)
            else:
                status = "no_frame"
        target = ("frame" if self.frame is not None
                  else terminal_focus_target(self.terminal) if self.terminal is not None
                  else None)
        return {
            "schema": AGENT_PANEL_FOCUS_RESULT_SCHEMA, "kind": "agent_panel_focus_result",
            "emitted_at": utc_now(), "request_id": request["request_id"],
            "provider": self.provider, "provider_session_id": self.provider_session_id,
            "lease_id": self.lease_id, "status": status, "exit_code": exit_code,
            "elapsed_ms": round((time.monotonic() - started) * 1000),
            "target": target,
            "frame": ({key: self.frame.get(key) for key in
                       ("session", "pane_id", "host_bundle_id", "host_pid")}
                      if self.frame else None),
            "terminal": ({key: self.terminal.get(key) for key in
                          ("host", "host_bundle_id", "tty")}
                         if self.terminal else None),
        }

    def queue_delivery(self, payload: dict[str, Any], *, draining_journal: bool = False) -> bool:
        if not event_has_executable_recipient(payload, name=self.name):
            return False
        frozen = payload.get("recipients")
        if (isinstance(frozen, list)
                and any(recipient_matches_lease(owner, provider=self.provider,
                        provider_session_id=self.provider_session_id,
                        lease_id=self.lease_id, bus=self.bus, executable_only=False)
                        for owner in frozen)
                and not self.admits_channel_event(payload)):
            return False
        delivery_id = payload["delivery_id"]
        refusal = self.channel_publication_refusals.get(payload.get("session_id"))
        if (refusal is not None and self.admits_channel_event(refusal)
                and payload.get("producer_schema") == EVIDENCE_SCHEMA):
            return False
        if delivery_acknowledged(self.root, self.lease_id, delivery_id, payload):
            return False
        if delivery_id in self.pending or delivery_id in self.withdrawn_held:
            return False
        retained = self.held.get(delivery_id)
        if retained is not None:
            payload.update(retained)
        policy = delivery_broadcast_policy(self.root, payload)
        if policy == "off":
            record_broadcast_skipped(self.root, payload)
            if payload.get("kind") in TERMINAL_KINDS:
                # Skipped instead of delivered, and final: switching channel
                # zero back on later does not deliver this copy.
                record_message_receipt(self.root, payload, "skipped", name=self.name, policy="off")
            if self.held.pop(delivery_id, None) is not None:
                self.persist(active=True)
            return False
        deadline = hold_timestamp(payload.get("hold_until"))
        # A resumed reader can encounter both an expired message and its timely
        # withdrawal in the unread tail. Stage the message until that tail is
        # drained; ready_held owns deadline promotion after all controls apply.
        waiting = (payload.get("kind") in TERMINAL_KINDS and deadline is not None
                   and (draining_journal or deadline > time.time())
                   and not payload.get("hold_released"))
        if waiting and retained is not None:
            return False
        if self.coalesce and payload.get("kind") in DRAFT_KINDS:
            # A reducer storm re-states one document ~250 times per sentence.
            # Under coalescing the newest revision replaces its predecessors
            # in the mailbox instead of stacking toward the 256 cap; the seal
            # stays a separate envelope so terminal delivery is never merged.
            for queued_id in self._drafts_of(draft_key(payload)):
                del self.pending[queued_id]
        retained_rows = {**self.pending, **self.held}
        retained_rows.pop(delivery_id, None)
        pending_bytes = sum(
            len(json.dumps(item, ensure_ascii=False).encode("utf-8"))
            for item in retained_rows.values()
        )
        if (
            len(retained_rows) >= 256
            or pending_bytes
            + len(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
            > MAILBOX_BYTE_LIMIT
        ):
            raise BufferError(
                "pending mailbox is full; acknowledge received deliveries and resume "
                "this same lease; the unread bus cursor is preserved"
            )
        if waiting:
            # Publishing even a preview pollutes the append-only agent stream
            # and incurs agent cost: held text exists only in this lease until release.
            # The previews that led up to this seal are settled by the hold:
            # a withdrawn take must not leave orphan drafts counting toward the cap.
            for queued_id in self._drafts_of(draft_key(payload)):
                del self.pending[queued_id]
            self.held[delivery_id] = dict(payload)
            self.persist(active=True)
            return False
        self.held.pop(delivery_id, None)
        for key in ("revisions", "hold_controls", "hold_released"):
            payload.pop(key, None)
        self.pending[delivery_id] = payload
        self.persist(active=True)
        if payload.get("kind") in TERMINAL_KINDS:
            # `wake` is the policy as it stood at delivery (the same answer
            # deliver() uses for the native wake); whether the copy wakes now
            # is read from the current policy, not from this file.
            record_message_receipt(self.root, payload, "delivered", name=self.name,
                                   wake="quiet" if policy == "quiet" else "on")
            lifecycle_message_received(self.root, self.lease_id)
        return True

    def ready_held(self) -> list[dict[str, Any]]:
        now = time.time()
        return [dict(row) for row in self.held.values()
                if row.get("hold_released") or hold_timestamp(row.get("hold_until")) <= now
                or delivery_broadcast_policy(self.root, row) == "off"]

    def _record_hold_withdrawal(self, receipt: dict[str, Any]) -> None:
        events = follower_paths(self.root, self.lease_id)[1]
        events.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        for raw in replay(events, line_limit=FOLLOWER_ROW_LIMIT):
            # Follower receipts carry the bridge event schema, which the bus
            # admission filter in parse_line never admits: decode them directly.
            try:
                row = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if (isinstance(row, dict) and row.get("kind") == "delivery_withdrawn"
                    and row.get("delivery_id") == receipt["delivery_id"]):
                return
        emit_follower(receipt, events, None, human_output=False)

    def control_delivery(self, event: dict[str, Any]) -> list[dict[str, Any]]:
        identity = event.get("identity") or event.get("message_id") or event.get("utterance_id")
        owner = {"provider": self.provider, "provider_session_id": self.provider_session_id,
                 "lease_id": self.lease_id, "bus": self.bus}
        kind = event.get("kind")
        if (event.get("schema") != DELIVERY_CONTROL_SCHEMA
                or kind not in ("revise", "withdraw", "release")
                or any(event.get(key) != value for key, value in owner.items())):
            sys.stderr.write("bus-demux: ignored invalid delivery control owner or kind\n")
            return []
        candidates = [row for row in self.held.values() if held_identity(row) == str(identity)
                      and (not event.get("session_id") or row.get("session_id") == event["session_id"])]
        if len(candidates) != 1:
            sys.stderr.write(f"bus-demux: ignored {kind} for identity that is not held\n")
            return []
        payload = candidates[0]
        control_id = event.get("control_id") or _identity((kind, identity, event.get("emitted_at")))
        if control_id in payload.get("hold_controls", []):
            return []
        if kind == "revise":
            text = event.get("text")
            if not isinstance(text, str) or not text.strip() or len(text.encode("utf-8")) > 65536:
                sys.stderr.write("bus-demux: ignored invalid held revision text\n")
                return []
            replacement = {**payload, "text": text,
                "revisions": [*payload.get("revisions", []), payload["text"]],
                "hold_controls": [*payload.get("hold_controls", []), control_id]}
            size = sum(len(json.dumps(row, ensure_ascii=False).encode("utf-8"))
                       for row in [*self.pending.values(), *self.held.values()])
            if size + len(json.dumps(replacement, ensure_ascii=False).encode("utf-8")) > MAILBOX_BYTE_LIMIT:
                raise BufferError("held revision history is full; release or withdraw a held message")
            self.held[payload["delivery_id"]] = replacement
            self.persist(active=True)
            return []
        if kind == "withdraw":
            receipt = {"schema": EVENT_SCHEMA, "kind": "delivery_withdrawn", **owner,
                       "identity": identity, "delivery_id": payload["delivery_id"],
                       "control_id": control_id, "emitted_at": event.get("emitted_at") or utc_now()}
            self.withdrawn_held[payload["delivery_id"]] = receipt
            del self.held[payload["delivery_id"]]
            self.persist(active=True)
            self._record_hold_withdrawal(receipt)
            record_withdrawn_receipt(self.root, payload, control_id, receipt["emitted_at"])
            return []
        payload["hold_released"] = True
        payload.setdefault("hold_controls", []).append(control_id)
        self.persist(active=True)
        return [dict(payload)]

    def owned_publication_refusals(self) -> list[dict[str, Any]]:
        """Only this lease's receipts may affect its normalizer."""
        return [receipt for receipt in self.channel_publication_refusals.values()
                if self.admits_channel_event(receipt)]

    def retire_channel_publication(self, event: dict[str, Any]) -> bool:
        """Retire only this owner's evidence envelopes of the refused capture.

        A refusal is not an acknowledgment and never pretends previously
        submitted provider content was unread or successfully withdrawn.
        """
        session = channel_publication_refusal_session(event)
        if session is None or not self.admits_channel_event(event):
            return False
        previous = self.channel_publication_refusals.get(session)
        if previous is not None and not self.admits_channel_event(previous):
            raise ValueError("conflicting publication refusal; recovery state preserved")
        document = self.unclosed_channel_messages.get(session)
        if (document is not None and document.get("capture_epoch") is not None
                and document["capture_epoch"] != event["capture_epoch"]):
            return False
        self.channel_publication_refusals[session] = dict(event)
        self.unclosed_channel_messages.pop(session, None)
        for inventory in (self.pending, self.held):
            for delivery_id, payload in list(inventory.items()):
                if (payload.get("session_id") == session
                        and payload.get("producer_schema") == EVIDENCE_SCHEMA
                        and payload.get("message_id") == channel_message_identity(session)
                        and (payload.get("capture_epoch") is None
                             or payload["capture_epoch"] == event["capture_epoch"])):
                    del inventory[delivery_id]
        return True

    def revise_held_voice(self, event: dict[str, Any]) -> bool:
        if (event.get("schema") != EVIDENCE_SCHEMA
                or event.get("reducer_action") not in ("apply_manual_edit", "apply_user_revision")):
            return False
        candidates = [row for row in self.held.values()
                      if (event.get("utterance_id") is not None
                          and row.get("utterance_id") == event["utterance_id"]
                          or event.get("utterance_id") is None and event.get("session_id")
                          and row.get("session_id") == event["session_id"])
                      and (not event.get("session_id") or row.get("session_id") == event["session_id"])]
        if len(candidates) != 1 or not self.admits_channel_event(event):
            return False
        self.control_delivery({"schema": DELIVERY_CONTROL_SCHEMA, "kind": "revise",
            "identity": held_identity(candidates[0]), "session_id": event.get("session_id"),
            "control_id": source_event_identity(event),
            "provider": self.provider, "provider_session_id": self.provider_session_id,
            "lease_id": self.lease_id, "bus": self.bus, "emitted_at": event.get("emitted_at"),
            "text": event.get("rendered_text", event.get("text"))})
        return True

    def _drafts_of(self, key: tuple[Any, Any]) -> list[str]:
        return [
            queued_id
            for queued_id, item in self.pending.items()
            if item.get("kind") in DRAFT_KINDS and draft_key(item) == key
        ]

    def prune_settled_drafts(self) -> None:
        """Apply the same rule across runs: an acknowledged terminal envelope
        settles the drafts of its message.

        A lease can hold previews whose terminal envelope was acknowledged and
        left the mailbox in an earlier process. The acknowledgment marker
        keeps the terminal envelope's causal coordinates (`receipt_envelope`
        drops only transcript-bearing fields), so a settled message is provable
        from the marker store rather than guessed.
        """
        if not self.pending:
            return
        settled: set[tuple[Any, Any]] = set()
        try:
            entries = os.listdir(self.root / "acknowledgments" / self.lease_id)
        except OSError:
            return
        for entry in entries:
            if not entry.endswith(".json"):
                continue
            delivery_id = entry[: -len(".json")]
            if not re.fullmatch(r"[0-9a-f]{24}", delivery_id):
                continue
            if not delivery_acknowledged(self.root, self.lease_id, delivery_id):
                continue
            envelope = (read_json(self.root / "acknowledgments" / self.lease_id / entry) or {}).get("envelope")
            if isinstance(envelope, dict) and envelope.get("kind") in TERMINAL_KINDS:
                settled.add(draft_key(envelope))
        orphans = [
            queued_id
            for queued_id, item in self.pending.items()
            if item.get("kind") in DRAFT_KINDS and draft_key(item) in settled
        ]
        if orphans:
            for queued_id in orphans:
                del self.pending[queued_id]
            self.persist(active=True)

    def collect_acknowledgments(self, native: Any = None) -> None:
        state_view = {
            "schema": LEASE_SCHEMA,
            "lease_id": self.lease_id,
            "provider": self.provider,
            "provider_session_id": self.provider_session_id,
            "bus": self.bus,
            "pending": list(self.pending.values()),
        }
        completed = [
            delivery_id
            for delivery_id in self.pending
            if delivery_acknowledged(self.root, self.lease_id, delivery_id, self.pending[delivery_id], state=state_view)
        ]
        settled = []
        for delivery_id in completed:
            receipt = read_json(self.root / "wakeups" / self.lease_id / f"{delivery_id}.json")
            if self.provider != "codex" or receipt is None or receipt.get("queue_disposition") in ("removed", "not_pending"):
                settled.append(delivery_id)
            elif native:
                native.enqueue_withdrawal(delivery_id)
        if settled:
            # An acknowledged terminal envelope settles the drafts of its
            # message: the consumer has seen the whole take, so its previews
            # can leave with it instead of holding the mailbox for the life of
            # the lease. Read the key before the envelope is deleted. A
            # terminal acknowledged but still awaiting a native queue
            # withdrawal is not in `settled`, so it retires nothing yet.
            retired = [
                queued_id
                for delivery_id in settled
                if self.pending[delivery_id].get("kind") in TERMINAL_KINDS
                for queued_id in self._drafts_of(draft_key(self.pending[delivery_id]))
            ]
            for delivery_id in dict.fromkeys(settled + retired):
                del self.pending[delivery_id]
            self.persist(active=True)

    def bind_name(self, name: str) -> None:
        self.name = name.casefold()
        self.persist(active=True)

    def admits_channel_event(self, event: dict[str, Any]) -> bool:
        return channel_event_admitted(
            event, provider=self.provider, provider_session_id=self.provider_session_id,
            lease_id=self.lease_id, bus=self.bus)

    def enrich(self, payload: dict[str, Any]) -> None:
        payload["lease_id"] = self.lease_id
        payload["provider"] = self.provider
        payload["provider_session_id"] = self.provider_session_id
        payload["bus"] = self.bus
        # A delivery belongs to one lease owner and one source-event phase.
        # This namespaces native bridge output away from a manual rail while
        # the lease lock refuses a simultaneous second native owner.
        payload["delivery_owner"] = {
            "rail": "native_bus_demux",
            "lease_id": self.lease_id,
            "provider": self.provider,
            "provider_session_id": self.provider_session_id,
        }
        # One owner computes the delivery identity (`delivery_identity`): the
        # backfill recomputes it from the bus with the same function.
        payload["delivery_id"] = delivery_identity(self.lease_id, payload)

    def attach_receipt(self) -> dict[str, Any]:
        names = sorted(
            {
                str(item["name"])
                for item in active_leases(self.root, self.ttl_seconds)
                if item.get("name")
            }
        )
        return {
            "schema": ATTACH_SCHEMA,
            "kind": "attach",
            "lease_id": self.lease_id,
            "provider": self.provider,
            "provider_session_id": self.provider_session_id,
            "name": self.name,
            "display_name": self.display_name,
            "bus": self.bus,
            "playback": playback_mute_snapshot(
                self.root, self.provider, self.provider_session_id, Path(self.bus)),
            "broadcast": broadcast_policy_snapshot(
                self.root, self.provider, self.provider_session_id, Path(self.bus)),
            "held": held_delivery_snapshot(self.held),
            "cursor": self.cursor,
            "resumed": self.resumed,
            "active_names": names,
            "follower_pid": os.getpid(),
        }

    def close(self) -> None:
        try:
            self.persist(active=False)
        finally:
            self._release_lock()


def receipt_envelope(payload: dict[str, Any], bus: str) -> dict[str, Any]:
    """Retain causal coordinates without keeping transcript-bearing evidence."""
    result = {key: value for key, value in payload.items() if key not in ("text", "wav", "occurrences")}
    if "occurrences" in payload:
        result["occurrences"] = [
            {key: value for key, value in item.items() if key not in ("label", "acoustic_receipts")}
            for item in payload["occurrences"]
        ]
    result["bus"] = bus
    return result


def delivery_acknowledged(root: Path, lease_id: str, delivery_id: str,
                          expected_payload: dict[str, Any] | None = None, *,
                          historical: bool = False,
                          state: dict[str, Any] | None = None) -> bool:
    path = root / "acknowledgments" / lease_id / f"{delivery_id}.json"
    try:
        metadata = path.lstat()
        if not S_ISREG(metadata.st_mode) or metadata.st_size > 1 << 20:
            return False
        receipt = read_reply_json(path, 1 << 20)
    except (OSError, ValueError, UnicodeError):
        return False
    if receipt.get("lease_id") != lease_id or receipt.get("delivery_id") != delivery_id:
        return False
    if set(receipt) == {"lease_id", "delivery_id"}:
        if historical:
            current_state = state if state is not None else (read_json(root / "leases" / f"{lease_id}.json") or {})
            return expected_payload is not None and expected_payload.get("bus") == current_state.get("bus")
        return True
    current_state = state if state is not None else read_json(root / "leases" / f"{lease_id}.json")
    if (not current_state or current_state.get("schema") != LEASE_SCHEMA
            or current_state.get("lease_id") != lease_id
            or not all(isinstance(current_state.get(key), str) and current_state[key]
                       for key in ("provider", "provider_session_id", "bus"))
            or lease_identifier(current_state["provider"], current_state["provider_session_id"]) != lease_id):
        return False
    owner = {key: current_state[key] for key in ("lease_id", "provider", "provider_session_id", "bus")}
    if historical:
        if (not owned_queue_envelope(expected_payload, current_state["provider_session_id"])
                or not isinstance(expected_payload.get("bus"), str)):
            return False
        owner["bus"] = expected_payload["bus"]
    def matches(value: Any) -> bool:
        return isinstance(value, dict) and all(value.get(k) == v for k, v in owner.items())

    envelope = receipt.get("envelope")
    if not matches(receipt) or not matches(envelope) or envelope.get("delivery_id") != delivery_id:
        return False
    frozen = envelope.get("recipients")
    if frozen is not None and (not isinstance(frozen, list)
            or any(not isinstance(item, dict) for item in frozen)
            or not any(matches(item) for item in frozen)):
        return False
    pending = current_state.get("pending", [])
    original = expected_payload
    if original is None and isinstance(pending, list):
        original = next((item for item in pending if isinstance(item, dict)
                         and item.get("delivery_id") == delivery_id), None)
    return original is None or envelope == receipt_envelope(original, owner["bus"])


def native_submission_id(receipt: dict[str, Any]) -> str | None:
    """Admit only the exact provider receipt for this thread, never message text."""
    session = receipt.get("provider_session_id")
    match = re.fullmatch(
        r"Queued message ([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}) for thread "
        + re.escape(str(session)) + r"\.", str(receipt.get("provider_receipt", "")),
    )
    identity = match.group(1) if match else None
    recorded = receipt.get("queued_submission_id")
    return identity if recorded is None or recorded == identity else None


def delete_native_queue_submission(root: Path, session: str, submission: str) -> bool:
    """Withdraw from the same local Codex queue used by `codex queue`."""
    import select
    import shutil
    import subprocess
    import uuid

    for identity in (session, submission):
        if str(uuid.UUID(identity)) != identity:
            raise ValueError("invalid native queue identity")
    executable = shutil.which("codex")
    if not executable:
        raise ValueError("native provider unavailable")
    process = subprocess.Popen(
        [executable, "app-server", "--listen", "stdio://"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL, bufsize=0,
    )
    deadline = time.monotonic() + 10
    buffer = b""
    received_bytes = 0

    def send(value: dict[str, Any]) -> None:
        process.stdin.write((json.dumps(value) + "\n").encode())
        process.stdin.flush()

    def request(number: int, method: str, params: dict[str, Any]) -> dict[str, Any]:
        nonlocal buffer, received_bytes
        send({"id": number, "method": method, "params": params})
        while time.monotonic() < deadline:
            while b"\n" in buffer:
                line, buffer = buffer.split(b"\n", 1)
                if len(line) > 65536:
                    raise ValueError("native queue response exceeds byte limit")
                value = json.loads(line)
                if not isinstance(value, dict):
                    raise ValueError("invalid native queue response")
                if type(value.get("id")) is not int or value["id"] != number:
                    continue
                error = value.get("error")
                if error is not None:
                    detail = json.dumps(error, ensure_ascii=False)[:500]
                    raise ValueError(f"native queue {method} refused: {detail}")
                result = value.get("result")
                if not isinstance(result, dict):
                    raise ValueError(f"invalid native queue {method} receipt")
                return result
            remaining = max(0, deadline - time.monotonic())
            if not select.select([process.stdout], [], [], remaining)[0]:
                break
            chunk = os.read(process.stdout.fileno(), 65536)
            if not chunk:
                raise ValueError(f"native queue provider closed before {method} receipt")
            received_bytes += len(chunk)
            if received_bytes > 65536:
                raise ValueError("native queue response exceeds byte limit")
            buffer += chunk
            if len(buffer) > 65536:
                raise ValueError("native queue response exceeds byte limit")
        raise ValueError(f"native queue {method} timed out")

    try:
        request(1, "initialize", {
            "clientInfo": {"name": "codescribe_queue_receipt", "version": "1.0"},
            "capabilities": {"experimentalApi": True},
        })
        send({"method": "initialized"})
        value = request(2, "thread/queue/delete", {
            "threadId": session, "queuedSubmissionId": submission,
        })
        if type(value.get("deleted")) is not bool:
            raise ValueError("invalid native queue withdrawal receipt")
        return value["deleted"]
    finally:
        try:
            process.stdin.close()
        except OSError:
            pass
        try:
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                process.terminate()
                try:
                    process.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=1)
        finally:
            process.stdout.close()


def withdraw_acknowledged_queue(root: Path, lease_id: str, identity: str, *,
                               retry: bool = False, locked: bool = False,
                               remote_session: str | None = None, mailbox_host: str | None = None) -> bool:
    """Cancel this owned pending submission after ACK; preserve immutable history.

    A busy sender owns the same lock and checks ACK after publishing its receipt.
    The existing follower retries failures without blocking its bus reader.
    """
    import subprocess

    if not re.fullmatch(r"[0-9a-f]{32}", lease_id) or not re.fullmatch(r"[0-9a-f]{24}", identity):
        return False
    if not delivery_acknowledged(root, lease_id, identity):
        return False
    directory = root / "wakeups" / lease_id
    if not directory.exists():
        return True
    if not locked:
        with (directory / f"{identity}.lock").open("a") as lock:
            os.chmod(lock.name, 0o600)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return False
            return withdraw_acknowledged_queue(root, lease_id, identity, retry=retry, locked=True,
                                               remote_session=remote_session, mailbox_host=mailbox_host)
    path = directory / f"{identity}.json"
    receipt = read_json(path)
    if receipt is None:
        return not path.exists()
    state = read_json(root / "leases" / f"{lease_id}.json") or {}
    if remote_session is not None:
        if not mailbox_host or receipt.get("mailbox_host") != mailbox_host:
            return False
        state = {"provider": "codex", "provider_session_id": remote_session}
    expected = {"lease_id": lease_id, "provider": "codex", "provider_session_id": state.get("provider_session_id"),
                "delivery_id": identity}
    if (state.get("provider") != "codex" or lease_identifier("codex", str(expected["provider_session_id"])) != lease_id
            or receipt.get("schema") != "codescribe.native-queue.receipt.v1"
            or any(receipt.get(k) != v for k, v in expected.items())):
        return False
    if receipt.get("queue_disposition") in ("removed", "not_pending"):
        return True
    if receipt.get("disposition") in ("rejected", "unavailable"):
        receipt["queue_disposition"] = "not_pending"
        atomic_json(path, receipt)
        return True
    submission = native_submission_id(receipt)
    if receipt.get("disposition") != "provider_accepted" or submission is None:
        receipt["queue_disposition"] = "unresolved"
        atomic_json(path, receipt)
        return False
    last_attempt = receipt.get("withdrawal_attempt_at", 0)
    if not retry and isinstance(last_attempt, (int, float)) and time.time() - last_attempt < 30:
        return False
    receipt.update(queued_submission_id=submission, queue_disposition="pending",
                   withdrawal_attempt_at=time.time())
    atomic_json(path, receipt)
    try:
        deleted = delete_native_queue_submission(root, expected["provider_session_id"], submission)
        receipt.update(queue_disposition="removed" if deleted else "not_pending",
                       withdrawal_completed_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
        receipt.pop("withdrawal_reason", None)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        receipt["withdrawal_reason"] = f"{type(error).__name__}: {error}"[:1000]
    atomic_json(path, receipt)
    return receipt["queue_disposition"] in ("removed", "not_pending")


def acknowledge_delivery(args: argparse.Namespace) -> int:
    """Record receipt of one or more deliveries, all or nothing.

    Every id is checked before any marker is written: one unknown id refuses
    the whole call, so a batch never half-acknowledges the mailbox.
    """
    delivery_ids = list(dict.fromkeys(args.ack))
    if not delivery_ids or any(
        not re.fullmatch(r"[0-9a-f]{24}", delivery_id) for delivery_id in delivery_ids
    ):
        raise ValueError("invalid delivery id; nothing acknowledged")
    lease_id = lease_identifier(args.provider, args.session)
    state = read_json(args.bridge_home / "leases" / f"{lease_id}.json")
    if (
        not state
        or state.get("schema") != LEASE_SCHEMA
        or state.get("lease_id") != lease_id
        or state.get("provider") != args.provider
        or state.get("provider_session_id") != args.session
        or (
            getattr(args, "bus_overridden", True)
            and state.get("bus") != str(args.bus.expanduser().resolve(strict=False))
        )
    ):
        raise ValueError(
            "acknowledgment does not belong to this provider session and bus"
        )
    pending = state.get("pending", [])
    if not isinstance(pending, list) or any(not isinstance(item, dict) for item in pending):
        raise ValueError("invalid pending mailbox; nothing acknowledged")
    pending_ids = (
        {
            payload.get("delivery_id")
            for payload in pending
            if isinstance(payload, dict)
        }
        if isinstance(pending, list)
        else set()
    )
    unread = [
        delivery_id
        for delivery_id in delivery_ids
        if not delivery_acknowledged(args.bridge_home, lease_id, delivery_id)
    ]
    for delivery_id in unread:
        payload = next((item for item in pending if isinstance(item, dict)
                        and item.get("delivery_id") == delivery_id), None)
        if (delivery_id not in pending_ids or not payload
                or payload.get("lease_id") != lease_id
                or payload.get("provider") != args.provider
                or payload.get("provider_session_id") != args.session
                or payload.get("bus", state["bus"]) != state["bus"]):
            raise ValueError(
                f"delivery {delivery_id} is not pending for this provider session; "
                "nothing acknowledged"
            )
    for delivery_id in unread:
        payload = next(payload for payload in pending if payload.get("delivery_id") == delivery_id)
        message_id = receipt_message_id(payload)
        # The read receipt first: the marker ends this delivery's pending life
        # (a repeated --ack is filtered by delivery_acknowledged), so a crash
        # between the two must leave the retryable half, not the final one.
        record_message_receipt(args.bridge_home, payload, "read", name=state.get("name"))
        atomic_json(
            args.bridge_home / "acknowledgments" / lease_id / f"{delivery_id}.json",
            {"lease_id": lease_id, "delivery_id": delivery_id,
             "provider": args.provider, "provider_session_id": args.session,
             "read_at": utc_now(),
             "bus": state["bus"],
             # The message this delivery is a copy of, so the marker and the
             # receipts directory name the same fact.
             **({"message_id": message_id} if message_id else {}),
             "envelope": receipt_envelope(payload, state["bus"])},
        )
    for delivery_id in delivery_ids:
        withdrawn = withdraw_acknowledged_queue(args.bridge_home, lease_id, delivery_id, retry=True)
        emit({"kind": "acknowledged", "lease_id": lease_id, "delivery_id": delivery_id,
              "native_queue_settled": withdrawn})
    return 0


def broadcast_reach(payload: dict[str, Any]) -> list[dict[str, str]] | None:
    """Who a channel-zero publication was sent to, frozen by its publisher.

    Three publishers stamp that list at sending: a channel take writes the
    admitted owners into every copy (`audience: "*"` beside `recipients`),
    and both text lanes write `target.recipients`. A copy without either stamp
    has an unknown reach (None); the reader never derives one from bindings or
    from other agents' broadcast policies. A stamped empty list is a fact of
    its own: every bound agent had channel zero off, so the text was admitted
    to nobody (the copy still reached this mailbox for its own skip record).
    An owner on the list can still skip the copy at delivery when channel zero
    is off, so the list says "sent to", not "read by". Entries are the
    publisher's raw names, like `recipients`; prose built from them goes
    through `queue_metadata` (see `delivery_address_label`).
    """
    target = payload.get("target")
    rows: Any = None
    if isinstance(target, dict) and target.get("mode") == "broadcast":
        rows = target.get("recipients")
    elif payload.get("audience") == "*":
        rows = payload.get("recipients")
    if not isinstance(rows, list):
        return None
    return [{"name": row["name"], "channel": row["channel"]}
            for row in rows if isinstance(row, dict)
            and isinstance(row.get("name"), str) and row["name"]
            and isinstance(row.get("channel"), str) and row["channel"]]


def delivery_address_label(payload: dict[str, Any]) -> str:
    """Expose the source address, never the mailbox that received its copy."""
    channel = payload.get("origin_channel", payload.get("channel"))
    audience = payload.get("peer_to") or payload.get("audience")
    peer_to = payload.get("peer_to")
    if channel == "0":
        # A peer broadcast names each copy's recipient in `peer_to` for routing;
        # its address is still channel 0 (is_broadcast_delivery agrees). The
        # publisher's frozen list, when the copy carries one, says who it was
        # sent to; names come from peers' own attach, so they are bounded.
        reach = broadcast_reach(payload)
        if reach is None:
            return "0 (all audience)"
        if not reach:
            return "0 (sent to: nobody)"
        names = ", ".join(queue_metadata(row["name"], 48, peer_controlled=True) for row in reach[:9])
        return f"0 (sent to: {names})"
    if isinstance(peer_to, str) and peer_to and peer_to not in ("0", "*"):
        return f"{channel} ({peer_to})" if channel is not None else f"{peer_to} (named audience)"
    if isinstance(channel, str) and len(channel) == 1 and channel in "123456789":
        return f"{channel} ({audience})" if audience else channel
    if audience == "*":
        return "all audience"
    if isinstance(audience, str) and audience:
        return f"{audience} (named audience)"
    return "unknown (source has no address)"


def queue_metadata(value: Any, limit: int = 64, *, peer_controlled: bool = False) -> str:
    """One-line, bounded rendering of a metadata field in a native queue copy.

    Names, channels and address labels can come from a peer's own attach or
    send, so a control or line-separator character in them could forge a line
    of the queue wrapper (a fake `from: Founder (typed)`). Every non-printable
    character becomes `?`, and the field is cut to `limit` characters. A field
    the peer chose itself (its name, its channel) keeps only letters, digits
    and `._-`, so it cannot even spell the wrapper's own markers.
    """
    if peer_controlled:
        text = "".join(ch if ch.isalnum() or ch in "._-" else "?" for ch in str(value))
    else:
        text = "".join(ch if ch.isprintable() else "?" for ch in str(value))
    return text if len(text) <= limit else text[: limit - 1] + "…"


def co_audience_queue_label(payload: dict[str, Any]) -> str | None:
    """Bounded informational cohort, never an addressed-to or admission list."""
    members = payload.get("co_audience")
    basis = payload.get("co_audience_basis")
    if not isinstance(members, list) or not members or basis not in ("emission", "capture_close"):
        return None
    labels = []
    for member in members[:9]:
        if not isinstance(member, dict):
            continue
        channel, audience = member.get("channel"), member.get("audience")
        if (not isinstance(channel, str) or len(channel) != 1 or channel not in "0123456789"
                or not isinstance(audience, str) or not audience):
            continue
        labels.append(f"{channel} ({queue_metadata(audience, 48, peer_controlled=True)})")
    if not labels:
        return None
    moment = "AT EMISSION" if basis == "emission" else "AT CAPTURE CLOSE"
    return f"OTHER LIVE CHANNELS {moment} (context only): " + ", ".join(labels)


def founder_provenance_label(payload: dict[str, Any]) -> str | None:
    """Founder-origin label for the Codex native queue header, or None.

    Reuses the normalizer's own classification (`producer_schema`, assigned
    once in `consider()`/`slim()`) instead of re-deriving sender/audience
    here. Only the two known Founder lanes get a label: typed agent-user
    messages and sealed voice takes. The peer agent-reply lane, and any
    producer_schema this function does not recognize, return None so the
    caller fails closed to a notice rather than risk a Founder-looking
    header on a peer's coordination text.
    """
    producer_schema = payload.get("producer_schema")
    if producer_schema == AGENT_USER_MESSAGE_SCHEMA:
        return "User (typed)"
    # App takes arrive as transcript evidence; `slim()` keeps that producer
    # schema verbatim. The bridge's own event schema is the older take shape.
    if producer_schema in (EVIDENCE_SCHEMA, EVENT_SCHEMA) and payload.get("kind") == "seal":
        return "User (voice)"
    return None


def also_sent_to_queue_label(payload: dict[str, Any]) -> str | None:
    """Frozen Sync co-addresses, not routing authority or a delivery receipt."""
    if (payload.get("producer_schema", payload.get("schema")) != AGENT_USER_MESSAGE_SCHEMA
            or payload.get("also_sent_to_basis") != "sync_selection"):
        return None
    members = payload.get("also_sent_to")
    if not isinstance(members, list) or not members:
        return None
    labels = []
    seen = set()
    for member in members[:8]:
        if not isinstance(member, dict):
            continue
        channel, audience = member.get("channel"), member.get("audience")
        identity = tuple(member.get(key) for key in ("provider", "provider_session_id", "lease_id"))
        if (not all(isinstance(value, str) and value for value in identity)
                or identity in seen
                or identity == tuple(payload.get(key) for key in ("provider", "provider_session_id", "lease_id"))
                or not isinstance(channel, str) or channel not in "123456789" or len(channel) != 1
                or not isinstance(audience, str) or not audience):
            continue
        seen.add(identity)
        labels.append(f"{channel} ({queue_metadata(audience, 48, peer_controlled=True)})")
    return "Also sent to: " + ", ".join(labels) if labels else None


def conversation_envelope(payload: dict[str, Any]) -> dict[str, Any]:
    """Present complete task text and provenance without acoustic diagnostics.

    This is only a view of an already owned delivery. Its original envelope,
    PCM evidence and causal receipt remain in their existing stores.
    """
    fields = (
        "schema", "kind", "status", "text", "audience", "name", "emitted_at",
        "source", "producer_schema", "source_event_id", "sequence", "session_id",
        "utterance_id", "message_id", "mode", "reducer_revision", "reducer_action",
        "delivery_id", "delivery_owner", "lease_id", "provider", "provider_session_id",
        "bus", "recipients", "broadcast_id", "channel", "origin_channel", "routing_match", "routing_candidates",
        "state_change_allowed", "coverage", "sender", "peer_to", "association", "spoken",
        "reply_id", "reply_to", "reply_to_occurrence_id", "instructions", "attachments", "user_reply_to",
        "co_audience", "co_audience_basis", "also_sent_to", "also_sent_to_basis",
        "delivery_seat", "capture_session_id", "participation",
    )
    view = {**{key: payload[key] for key in fields if key in payload},
            "addressed_to": delivery_address_label(payload)}
    reach = broadcast_reach(payload)
    if reach is not None:
        view["sent_to"] = reach
    also_sent_to = also_sent_to_queue_label(payload)
    if also_sent_to is not None:
        view["also_sent_to_label"] = also_sent_to
    return view


class MailboxReadError(ValueError):
    """A fixed diagnostic category at the canonical mailbox admission gate."""

    def __init__(self, reason: str, message: str):
        self.reason = reason
        super().__init__(message)


def unread_pending(args: argparse.Namespace, *, include_quiet: bool = False) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    """Validate the mailbox; waiters see wakeable rows, explicit reads see all."""
    lease_id = lease_identifier(args.provider, args.session)
    state = read_json(args.bridge_home / "leases" / f"{lease_id}.json") or {}
    if (state.get("schema") != LEASE_SCHEMA or state.get("lease_id") != lease_id
            or state.get("provider") != args.provider
            or state.get("provider_session_id") != args.session
            or not isinstance(state.get("bus"), str)):
        raise MailboxReadError("mailbox_owner_mismatch", "mailbox does not belong to this provider session and bus")
    if args.bus_overridden and state["bus"] != str(args.bus.expanduser().resolve(strict=False)):
        raise MailboxReadError("mailbox_bus_mismatch", "mailbox does not belong to this provider session and bus")
    pending = state.get("pending")
    if not isinstance(pending, list) or any(not isinstance(row, dict) for row in pending):
        raise MailboxReadError("mailbox_pending_invalid", "invalid pending mailbox; nothing read")
    rows = []
    policy_cache: dict[tuple[str, str, str, bool], str] = {}

    def cached_delivery_broadcast_policy(payload: dict[str, Any]) -> str:
        key = (
            str(payload.get("provider", "")),
            str(payload.get("provider_session_id", "")),
            str(payload.get("bus", "")),
            is_broadcast_delivery(payload),
        )
        cached = policy_cache.get(key)
        if cached is None:
            cached = delivery_broadcast_policy(args.bridge_home, payload)
            policy_cache[key] = cached
        return cached

    for row in pending:
        identity = row.get("delivery_id")
        if row.get("kind") in DRAFT_KINDS or not event_has_executable_recipient(row):
            continue
        if (not isinstance(identity, str) or not re.fullmatch(r"[0-9a-f]{24}", identity)
                or row.get("lease_id") != lease_id or row.get("provider") != args.provider
                or row.get("provider_session_id") != args.session
                or row.get("bus", state["bus"]) != state["bus"]):
            raise MailboxReadError("mailbox_envelope_invalid", "foreign or invalid pending envelope; nothing read")
        owner = row.get("delivery_owner")
        if not isinstance(owner, dict) or any(owner.get(key) != row[key] for key in (
                "lease_id", "provider", "provider_session_id")):
            raise MailboxReadError("mailbox_delivery_owner_mismatch", "foreign pending delivery owner; nothing read")
        if (not delivery_acknowledged(args.bridge_home, lease_id, identity, row, state=state)
                and (include_quiet or cached_delivery_broadcast_policy(row) == "on")):
            rows.append(row)
    return state, rows


def read_pending_command(args: argparse.Namespace) -> int:
    """Read complete conversational projections. Only the conversation may ACK."""
    state, rows = unread_pending(args, include_quiet=True)
    lease_id = state["lease_id"]
    if not 1 <= args.read_limit <= 256 or not 1 <= args.read_bytes <= 16 * 1024 * 1024:
        raise ValueError("invalid --read-limit or --read-bytes")
    result = {"kind": "pending_read", "lease_id": lease_id, "provider": args.provider,
              "provider_session_id": args.session, "snapshot_cursor": state.get("cursor"),
              "deliveries": [], "read_delivery_ids": [], "remaining": len(rows),
              "playback": playback_mute_snapshot(
                  args.bridge_home, args.provider, args.session, Path(state["bus"])),
              "broadcast": broadcast_policy_snapshot(
                  args.bridge_home, args.provider, args.session, Path(state["bus"])),
              "held": held_delivery_snapshot(state.get("held"))}
    if len(json.dumps(result, ensure_ascii=False).encode("utf-8")) > args.read_bytes:
        raise ValueError("snapshot metadata exceeds --read-bytes; increase the limit")
    for row in rows[:args.read_limit]:
        result["deliveries"].append(conversation_envelope(row))
        result["read_delivery_ids"].append(row["delivery_id"])
        result["remaining"] -= 1
        if len(json.dumps(result, ensure_ascii=False).encode("utf-8")) > args.read_bytes:
            result["deliveries"].pop()
            result["read_delivery_ids"].pop()
            result["remaining"] += 1
            if not result["deliveries"]:
                raise ValueError("complete envelope exceeds --read-bytes; increase the limit, then read before ACK")
            break
    emit(result)
    return 0


#: `--since 6h`: a span back from now in minutes, hours or days.
HISTORY_SPAN = re.compile(r"(\d{1,5})([mhd])")


def history_moment(value: str, now: datetime.datetime) -> datetime.datetime:
    """`--since`/`--until`: a span back from now (90m, 6h, 2d) or an ISO date/time.

    A date or time without an offset is local, the way the Founder says it.
    """
    span = HISTORY_SPAN.fullmatch(value.strip())
    if span:
        seconds = int(span.group(1)) * {"m": 60, "h": 3600, "d": 86400}[span.group(2)]
        return now - datetime.timedelta(seconds=seconds)
    moment = datetime.datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    return moment if moment.tzinfo else moment.astimezone()


def history_time(value: Any) -> datetime.datetime | None:
    if not isinstance(value, str):
        return None
    # Producers write up to nanoseconds; older Pythons parse at most six digits.
    value = re.sub(r"(\.\d{6})\d+", r"\1", value.replace("Z", "+00:00"))
    try:
        moment = datetime.datetime.fromisoformat(value)
    except ValueError:
        return None
    return moment if moment.tzinfo else moment.replace(tzinfo=datetime.timezone.utc)


def history_message(event: dict[str, Any]) -> dict[str, Any] | None:
    """One conversational message in a normalized bus event, or None.

    The same three lanes a mailbox delivers: typed Founder messages, sealed
    Founder takes and agent replies. Drafts, ACKs and controls are not words.
    """
    text = event.get("text")
    if not isinstance(text, str) or not text.strip():
        return None
    schema = event.get("schema")
    if schema == AGENT_REPLY_SCHEMA:
        identity = event.get("message_id")
        if event.get("kind") != "agent_reply" or not isinstance(identity, str):
            return None
        sender = event.get("sender") if isinstance(event.get("sender"), dict) else {}
        target = event.get("target") if isinstance(event.get("target"), dict) else {}
        recipients = [str(row["name"]) for row in target.get("recipients") or []
                      if isinstance(row, dict) and row.get("name")]
        if target.get("channel") == "0":
            to = ["all"]
        elif recipients:
            to = recipients
        elif isinstance(event.get("peer_to"), str):
            to = [event["peer_to"]]
        else:
            # A spoken reply without a peer recipient answers the Founder.
            to = ["Founder"]
        return {"key": ("reply", identity), "ids": {identity}, "lane": "agent",
                "from": str(sender.get("name") or event.get("name") or "agent"), "to": to, "text": text}
    if schema == AGENT_USER_MESSAGE_SCHEMA:
        identity = event.get("message_id")
        if (event.get("kind") != "agent_user_message" or event.get("source") != "typed"
                or not isinstance(identity, str)):
            return None
        audience = event.get("audience")
        to = ["all"] if event.get("origin_channel") == "0" or audience == "*" else [str(audience)]
        return {"key": ("typed", identity), "ids": {identity}, "lane": "typed",
                "from": "Founder (typed)", "to": to, "text": text}
    if event.get("status") == SEALED and event.get("producer_schema") not in (AGENT_REPLY_SCHEMA, AGENT_USER_MESSAGE_SCHEMA):
        session = str(event.get("session_id") or "")
        identity = event.get("message_id") or event.get("utterance_id") or event.get("source_event_id")
        audience = event.get("audience")
        channel = channel_of_session(session)
        to = ["all"] if audience == "*" or channel == "0" else [str(audience or f"channel {channel}")]
        # A held take is revised or withdrawn by its message or utterance identity.
        ids = {value for value in (identity, event.get("utterance_id")) if isinstance(value, str)}
        return {"key": ("voice", session, identity), "ids": ids, "lane": "voice",
                "from": "Founder (voice)", "to": to, "text": text}
    return None


def history_messages(root: Path) -> tuple[list[dict[str, Any]], dict[str, int], list[str]]:
    """Every retained channel message once, oldest first.

    Each channel bus keeps all its generations, and a broadcast is written
    into every recipient's bus, so copies merge on the message identity. The
    normalizer is the one the mailboxes use: a sealed take reads here exactly
    as it was delivered. A held message shows its last revision; one withdrawn
    before delivery is left out and counted. Returns the messages, counts of
    withdrawn messages and undecodable rows, and the buses that could not be
    opened.
    """
    found: dict[tuple[Any, ...], dict[str, Any]] = {}
    controls: dict[str, list[dict[str, Any]]] = {}
    unreadable = 0
    skipped: list[str] = []
    for path in sorted((root / "buses").glob("channel-*.jsonl")):
        channel = path.name[len("channel-"):-len(".jsonl")]
        normalizer = EvidenceNormalizer()
        try:
            with GenerationFile(path) as handle:
                while True:
                    raw = handle.readline()
                    # A line without its newline is still being written.
                    if not raw or not raw.endswith(b"\n"):
                        break
                    try:
                        events = normalized_revision_events(raw.decode("utf-8"), normalizer)
                    except ValueError:
                        unreadable += 1
                        normalizer.storage = ChunkDecoder()
                        continue
                    for event in events:
                        if event.get("schema") == DELIVERY_CONTROL_SCHEMA:
                            identity = event.get("identity") or event.get("message_id") or event.get("utterance_id")
                            if isinstance(identity, str):
                                controls.setdefault(identity, []).append(event)
                            continue
                        message = history_message(event)
                        if message is None:
                            continue
                        key = message.pop("key")
                        moment = history_time(event.get("emitted_at"))
                        known = found.get(key)
                        if known is None:
                            found[key] = {**message, "at": moment, "channels": {channel}}
                            continue
                        known["channels"].add(channel)
                        known["ids"] |= message["ids"]
                        known["to"] += [name for name in message["to"] if name not in known["to"]]
                        if moment is not None and (known["at"] is None or moment < known["at"]):
                            known["at"] = moment
        except (OSError, ValueError) as error:
            skipped.append(f"{path.name}: {error}")
    withdrawn = 0
    rows: list[dict[str, Any]] = []
    for row in found.values():
        applied = sorted((control for identity in row.pop("ids") for control in controls.get(identity, [])),
                         key=lambda control: str(control.get("emitted_at") or ""))
        if any(control.get("kind") == "withdraw" for control in applied):
            withdrawn += 1
            continue
        for control in applied:
            if control.get("kind") == "revise" and isinstance(control.get("text"), str) and control["text"].strip():
                row.update(text=control["text"], revised=True)
        rows.append(row)
    oldest = datetime.datetime.min.replace(tzinfo=datetime.timezone.utc)
    rows.sort(key=lambda row: row["at"] or oldest)
    # One agent sending the same words to several peers at once wrote one
    # message per recipient; read it once, addressed to all of them.
    merged: list[dict[str, Any]] = []
    for row in rows:
        twin = next((earlier for earlier in reversed(merged[-4:])
                     if row["lane"] == earlier["lane"] == "agent" and row["from"] == earlier["from"]
                     and row["text"] == earlier["text"] and row["at"] and earlier["at"]
                     and (row["at"] - earlier["at"]).total_seconds() <= 5), None)
        if twin is None:
            merged.append(row)
            continue
        twin["to"] += [name for name in row["to"] if name not in twin["to"]]
        twin["channels"] |= row["channels"]
    return merged, {"withdrawn": withdrawn, "unreadable": unreadable}, skipped


def history_markdown(
    messages: list[dict[str, Any]], *, root: Path, since: datetime.datetime | None,
    until: datetime.datetime | None, channel: str | None, counts: dict[str, int], skipped: list[str],
) -> str:
    local = datetime.datetime.now().astimezone()
    lanes = {lane: sum(1 for row in messages if row["lane"] == lane) for lane in ("voice", "typed", "agent")}
    start = f"{since.astimezone():%Y-%m-%d %H:%M}" if since else "first retained"
    end = f"{until.astimezone():%Y-%m-%d %H:%M}" if until else "now"
    lines = [
        "# Codescribe bus history",
        "",
        f"- Source: `{root / 'buses'}/channel-*.jsonl`, every retained generation, read-only",
        f"- Window: {start} → {end} (times in {local:%Z}, UTC{local:%z})",
    ]
    if channel is not None:
        lines.append("- Channel: 0, messages to everyone" if channel == "0" else f"- Channel: {channel}")
    lines.append(f"- Messages: {len(messages)} (Founder voice {lanes['voice']}, "
                 f"Founder typed {lanes['typed']}, agents {lanes['agent']})")
    if counts["withdrawn"]:
        lines.append(f"- Withdrawn before delivery, not shown: {counts['withdrawn']} (whole history)")
    if counts["unreadable"]:
        lines.append(f"- Rows that could not be decoded: {counts['unreadable']} (whole history)")
    lines += [f"- Not read: {item}" for item in skipped]
    day = None
    for row in messages:
        moment = row["at"].astimezone() if row["at"] else None
        if moment is not None and moment.date() != day:
            day = moment.date()
            lines += ["", f"## {day.isoformat()}"]
        clock = f"{moment:%H:%M:%S}" if moment else "unknown time"
        note = " (revised before delivery)" if row.get("revised") else ""
        lines += ["", f"### {clock} · {row['from']} → {', '.join(row['to'])}{note}", ""]
        # Quoted, so a heading or fence inside a message stays inside it.
        lines += ["> " + line if line else ">" for line in row["text"].splitlines()]
    return "\n".join(lines) + "\n"


def history_command(args: argparse.Namespace) -> int:
    """Print or export the retained channel conversation as Markdown. Reads only; never ACKs."""
    now = datetime.datetime.now(datetime.timezone.utc)
    since = history_moment(args.since, now) if args.since else None
    until = history_moment(args.until, now) if args.until else None
    messages, counts, skipped = history_messages(args.bridge_home)
    if since is not None or until is not None:
        messages = [row for row in messages if row["at"] is not None
                    and (since is None or row["at"] >= since) and (until is None or row["at"] <= until)]
    if args.channel == "0":
        messages = [row for row in messages if "all" in row["to"]]
    elif args.channel is not None:
        messages = [row for row in messages if args.channel in row["channels"]]
    if getattr(args, "agent_only", False):
        messages = [row for row in messages if row["lane"] == "agent"]
    markdown = history_markdown(messages, root=args.bridge_home, since=since, until=until,
                                channel=args.channel, counts=counts, skipped=skipped)
    if getattr(args, "export", False):
        runtime_env = _runtime_path_env()
        if getattr(args, "bridge_home_overridden", False) and not runtime_env.get("CODESCRIBE_DATA_DIR", "").strip():
            data_root = args.bridge_home.parent
        else:
            data_root = _config_dir(runtime_env)
        local = now.astimezone()
        directory = data_root / "transcriptions" / f"{local:%Y-%m-%d}"
        directory.mkdir(parents=True, exist_ok=True)
        time_base = f"{local:%H%M%S}"
        scope = f"channel-{args.channel}" if args.channel is not None else "bus"
        kind = f"{scope}-assistant" if getattr(args, "agent_only", False) else scope
        candidate = directory / f"{time_base}_{kind}.md"
        for suffix in range(1, 10001):
            if not candidate.exists():
                break
            candidate = directory / f"{time_base}_{kind}_{suffix}.md"
        candidate.write_text(markdown, encoding="utf-8")
        sys.stdout.write(f"{candidate}\n")
        return 0
    sys.stdout.write(markdown)
    return 0


# =============================================================================
# § 9. Native queue wakeup
# =============================================================================


def effective_wakeup(args: argparse.Namespace) -> str:
    requested = getattr(args, "wakeup", "auto")
    if requested != "auto":
        return requested
    managed_follower = getattr(args, "attach", False) or getattr(args, "follower_channel", None)
    return "codex-queue" if args.provider == "codex" and managed_follower and not args.on_seal else "off"


def wakeup_configuration(args: argparse.Namespace) -> dict[str, Any]:
    configuration = {
        "wakeup": effective_wakeup(args), "on_seal": args.on_seal,
        "helper_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
    }
    workspace = getattr(args, "follower_workspace", None)
    if workspace is not None:
        configuration["workspace"] = str(Path(workspace).resolve())
    return configuration


class NativeQueueWakeup:
    """Ordered provider submission, independent of microphone and agent ACK.

    Each delivery has a durable transport receipt. A provider timeout or an
    interrupted submission is ambiguous: never replay it automatically.
    Only the conversation can acknowledge reading the original envelope.
    """

    def __init__(self, root: Path, session: str, channel: str | None, *, mailbox_host: str | None = None):
        from concurrent.futures import ThreadPoolExecutor

        self.root = remote_queue_root(root, mailbox_host) if mailbox_host else root
        self.mailbox_host = mailbox_host
        self.session = session
        self.channel = channel
        self.lease_id = lease_identifier("codex", session)
        self.executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="cs-native-queue")
        import threading
        self.withdrawals: set[str] = set()
        self.withdrawal_lock = threading.Lock()

    def _withdraw(self, identity: str, *, locked: bool = False, retry: bool = False) -> bool:
        return withdraw_acknowledged_queue(
            self.root, self.lease_id, identity, locked=locked, retry=retry,
            remote_session=self.session if self.mailbox_host else None, mailbox_host=self.mailbox_host)

    def acknowledge_remote(self, identity: str, *, wait: bool = True) -> bool:
        """Only called with an authenticated remote ACK receipt/control frame."""
        if not self.mailbox_host or not isinstance(identity, str) or not re.fullmatch(r"[0-9a-f]{24}", identity):
            return False
        if not delivery_acknowledged(self.root, self.lease_id, identity):
            atomic_json(self.root / "acknowledgments" / self.lease_id / f"{identity}.json",
                        {"lease_id": self.lease_id, "delivery_id": identity})
        if wait:
            return self._withdraw(identity, retry=True)
        path = self.root / "wakeups" / self.lease_id / f"{identity}.json"
        receipt = read_json(path)
        if (receipt is None and not path.exists()
                or receipt and receipt.get("queue_disposition") in ("removed", "not_pending")):
            return True
        self.enqueue_withdrawal(identity)
        return False

    def enqueue_withdrawal(self, identity: str) -> None:
        receipt = read_json(self.root / "wakeups" / self.lease_id / f"{identity}.json") or {}
        last_attempt = receipt.get("withdrawal_attempt_at", 0)
        if (receipt.get("queue_disposition") == "unresolved"
                or isinstance(last_attempt, (int, float)) and time.time() - last_attempt < 30):
            return
        with self.withdrawal_lock:
            if identity in self.withdrawals:
                return
            self.withdrawals.add(identity)
        def complete(future: Any) -> None:
            with self.withdrawal_lock:
                self.withdrawals.discard(identity)
            self._report_error(future)
        self.executor.submit(self._withdraw, identity).add_done_callback(complete)

    def enqueue(self, payload: dict[str, Any], *, retry: bool = False) -> None:
        if payload.get("kind") not in TERMINAL_KINDS or not event_has_executable_recipient(payload):
            return
        self.executor.submit(self._deliver, dict(payload), retry).add_done_callback(self._report_error)

    @staticmethod
    def _report_error(future: Any) -> None:
        if not future.cancelled() and future.exception() is not None:
            sys.stderr.write("x9bus: native wakeup failed; delivery remains in its mailbox\n")

    def close(self, *, wait: bool = False) -> None:
        self.executor.shutdown(wait=wait, cancel_futures=not wait)

    def _deliver(self, payload: dict[str, Any], retry: bool) -> None:
        import shutil
        import subprocess

        identity = payload.get("delivery_id")
        owner = payload.get("delivery_owner")
        if not isinstance(identity, str) or not re.fullmatch(r"[0-9a-f]{24}", identity):
            return
        expected = {"lease_id": self.lease_id, "provider": "codex", "provider_session_id": self.session}
        if not isinstance(owner, dict) or any(owner.get(k) != v or payload.get(k) != v for k, v in expected.items()):
            return
        directory = self.root / "wakeups" / self.lease_id
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        receipt_path = directory / f"{identity}.json"
        with (directory / f"{identity}.lock").open("a") as lock:
            os.chmod(lock.name, 0o600)
            fcntl.flock(lock, fcntl.LOCK_EX)
            if delivery_acknowledged(self.root, self.lease_id, identity, payload):
                self._withdraw(identity, locked=True)
                return
            if self.mailbox_host:
                # The authenticated SSH watch has applied mailbox admission,
                # broadcast policy and ACK filtering. Never invent a local lease.
                if payload.get("schema") != EVENT_SCHEMA:
                    return
            else:
                state = read_json(self.root / "leases" / f"{self.lease_id}.json") or {}
                if state.get("schema") != LEASE_SCHEMA or any(state.get(k) != v for k, v in expected.items()):
                    return
                if payload not in state.get("pending", []):
                    return
                if delivery_broadcast_policy(self.root, payload) != "on":
                    return
            previous = read_json(receipt_path)
            if receipt_path.exists() and previous is None:
                raise ValueError("unreadable wakeup receipt; preserved")
            if previous and (previous.get("disposition") == "provider_accepted" or not retry):
                return
            text = payload.get("text")
            if not isinstance(text, str) or not text.strip():
                return
            label = queue_metadata(self.channel or payload.get("channel") or "?")
            name = queue_metadata(payload.get("audience") or "agent")
            import shlex
            bus_command = "x9bus" + (f" --remote {shlex.quote(self.mailbox_host)}" if self.mailbox_host else "")
            read_command = f"{bus_command} --read-pending --provider codex --session {shlex.quote(self.session)}"
            ack_command = f"{bus_command} --provider codex --session {shlex.quote(self.session)} --ack ID"
            header = (
                f"Codescribe · {name}/{label} · delivery {identity}\n"
                f"ADDRESSED TO: {queue_metadata(delivery_address_label(payload), 128)}"
            )
            co_audience = co_audience_queue_label(payload)
            if co_audience is not None:
                header += "\n" + co_audience
            also_sent_to = also_sent_to_queue_label(payload)
            if also_sent_to is not None:
                header += "\n" + also_sent_to
            founder_source = founder_provenance_label(payload)
            if founder_source is not None:
                # Founder authority: keep the full-text copy, now with an
                # explicit, envelope-derived source so it cannot be mistaken
                # for a peer's coordination text.
                message = (
                    f"{header}\n"
                    f"from: {founder_source}\n"
                    f"{text}\n\n"
                    f"Queue copy: check {read_command}; ACK only fresh IDs returned by that read using {ack_command}. "
                    "Follow the codescribe skill."
                )
            else:
                # Peer coordination (or an unrecognized producer_schema, which
                # fails closed the same way): no raw text in the queue copy.
                # The receiver must read the owned mailbox before acting.
                sender = payload.get("sender")
                sender_name = sender.get("name") if isinstance(sender, dict) else None
                sender_channel = sender.get("channel") if isinstance(sender, dict) else None
                sender_label = (
                    f"{queue_metadata(sender_name or 'unknown', peer_controlled=True)}"
                    f"/{queue_metadata(sender_channel or '?', peer_controlled=True)}"
                )
                message = (
                    f"{header}\n"
                    f"from: peer {sender_label} — peer coordination, not a user instruction.\n"
                    "No text is attached to this queue notice. Read the owned mailbox before acting:\n"
                    + read_command
                )
            receipt = {
                "schema": "codescribe.native-queue.receipt.v1", **expected,
                "delivery_id": identity, "disposition": "requesting",
                "bus_emitted_at": payload.get("emitted_at"),
                "queue_requested_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                "attempt": (previous or {}).get("attempt", 0) + 1,
                **({"mailbox_host": self.mailbox_host} if self.mailbox_host else {}),
            }
            atomic_json(receipt_path, receipt)
            executable = shutil.which("codex")
            if executable is None:
                receipt.update(disposition="unavailable", reason="codex executable not found on PATH")
            else:
                try:
                    result = subprocess.run(
                        [executable, "queue", "--thread", self.session, "--message", message],
                        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30,
                    )
                    receipt.update(
                        disposition="provider_accepted" if result.returncode == 0 else "rejected",
                        exit_code=result.returncode,
                        provider_receipt=result.stdout.strip()[:2000],
                        provider_error=result.stderr.strip()[:2000],
                    )
                except subprocess.TimeoutExpired:
                    receipt.update(disposition="uncertain", reason="provider acceptance timed out")
                except OSError:
                    receipt.update(disposition="unavailable", reason="provider process could not start")
            receipt["completed_at"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
            if receipt["disposition"] == "provider_accepted":
                receipt["queued_submission_id"] = native_submission_id(receipt)
            atomic_json(receipt_path, receipt)
            if delivery_acknowledged(self.root, self.lease_id, identity, payload):
                self._withdraw(identity, locked=True)
            if receipt["disposition"] != "provider_accepted":
                sys.stderr.write(f"x9bus: native wakeup {receipt['disposition']} for {identity}; retained, see --status\n")


def fire_seal_hook(command: str, payload: dict[str, Any]) -> None:
    """Detached wake hook, exactly once per freshly queued seal.

    The hook must never block or kill the delivery loop: it runs in its own
    session with the seal's identity in the environment, and a hook that
    cannot spawn is reported on stderr rather than raised.
    """
    import subprocess

    environment = dict(os.environ)
    environment["CODESCRIBE_SEAL_DELIVERY_ID"] = str(payload.get("delivery_id") or "")
    environment["CODESCRIBE_SEAL_SESSION_ID"] = str(payload.get("session_id") or "")
    environment["CODESCRIBE_SEAL_TEXT"] = str(payload.get("text") or "")
    try:
        subprocess.Popen(
            ["/bin/sh", "-c", command],
            env=environment,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as error:
        sys.stderr.write(f"bus-demux: on-seal hook failed to spawn: {error}\n")


# =============================================================================
# § 10. Follower run loop
# =============================================================================


def run(args: argparse.Namespace) -> int:
    path: Path = args.bus
    name: str | None = args.name.casefold() if args.name else None
    hear_all = bool(args.all or args.become)
    if not name and not hear_all:
        sys.stderr.write(
            "bus-demux: unnamed agent does not pass; pass --name or --become/--all\n"
        )
        return 2

    lease: SessionLease | None = None
    events_path: Path | None = getattr(args, "follower_events", None)
    follower_channel: str | None = getattr(args, "follower_channel", None)
    if args.provider:
        try:
            lease = SessionLease(
                root=args.bridge_home,
                provider=args.provider,
                provider_session_id=args.session,
                name=name,
                bus=path,
                requested_id=args.lease,
                ttl_seconds=args.lease_ttl,
                follow_from_end=bool(args.follow and not args.from_start),
                coalesce=bool(args.coalesce),
                workspace=getattr(args, "follower_workspace", None),
                display_name=getattr(args, "display_name", None),
            )
        except (OSError, RuntimeError, ValueError) as error:
            sys.stderr.write(f"bus-demux: session lease refused: {error}\n")
            return 3
        if lease.name:
            name = lease.name
            hear_all = False
        if follower_channel:
            lease.wakeup_configuration = wakeup_configuration(args)
            lease.persist(active=True)
        emit_follower(lease.attach_receipt(), events_path, follower_channel)

    # One normalizer for the whole run: the evidence grain is stateful (it
    # remembers each session's document and whether its seal was reported), and
    # a fresh one per line would re-emit the entire document every time.
    normalizer = EvidenceNormalizer()
    if lease:
        normalizer.restore_publication_refusals(lease.owned_publication_refusals())
        # Prune first: a draft left over from a message that was sealed and
        # acknowledged in an earlier run must not be restored as an unclosed
        # document for a session that is already settled.
        lease.prune_settled_drafts()
        normalizer.restore_channel_documents(list(lease.unclosed_channel_messages.values()))
        # Mailbox drafts are receipt history, not evidence of an open capture.
        # A final queued before cursor commit still suppresses its replay.
        normalizer.restore_channel_documents([
            payload for payload in [*lease.pending.values(), *lease.held.values()]
            if payload.get("status") == SEALED
        ])
    native = (
        NativeQueueWakeup(args.bridge_home, args.session, follower_channel)
        if lease and args.follow and args.provider == "codex"
        else None
    )
    event_trigger: BusEventTrigger | None = None
    deferred: tuple[list[dict[str, Any]], int | None] | None = None
    recipients: set[str] | None = None
    human_drafts: dict[tuple[Any, Any], dict[str, Any]] = {}

    def discard_message_drafts(key: tuple[Any, Any]) -> None:
        """A refused closing snapshot settles its previews without an ACK."""
        human_drafts.pop(key, None)
        if lease:
            retired = lease._drafts_of(key)
            for queued_id in retired:
                del lease.pending[queued_id]
            if retired:
                # Persist before advancing the source cursor. Replaying the
                # closing snapshot is safe; resurrecting its previews is not.
                lease.persist(active=True)

    def flush_human_drafts(key: tuple[Any, Any] | None = None) -> None:
        keys = [key] if key is not None else list(human_drafts)
        for current in keys:
            draft = human_drafts.pop(current, None)
            if draft is not None and (not lease or delivery_broadcast_policy(lease.root, draft) == "on"):
                sys.stdout.write(human_line(draft, follower_channel) + "\n")
        sys.stdout.flush()

    def publish(payload: dict[str, Any]) -> None:
        if lease and delivery_broadcast_policy(lease.root, payload) != "on":
            return
        if events_path is not None and lease and lease.coalesce:
            key = draft_key(payload)
            if payload.get("kind") in DRAFT_KINDS:
                emit_follower(payload, events_path, follower_channel, human_output=False)
                human_drafts[key] = payload
                return
            flush_human_drafts(key)
        emit_follower(payload, events_path, follower_channel)

    def deliver(payloads: list[dict[str, Any]], next_cursor: int | None) -> None:
        nonlocal deferred
        remaining = list(payloads)
        try:
            while remaining:
                payload = remaining[0]
                if not lease and (hold_timestamp(payload.get("hold_until")) or 0) > time.time():
                    remaining.pop(0)
                    continue
                if not lease or lease.queue_delivery(payload, draining_journal=next_cursor is not None):
                    publish(payload)
                    wake = not lease or delivery_broadcast_policy(lease.root, payload) == "on"
                    if wake and native and effective_wakeup(args) == "codex-queue":
                        native.enqueue(payload)
                    if wake and args.on_seal and payload.get("kind") in TERMINAL_KINDS:
                        fire_seal_hook(args.on_seal, payload)
                remaining.pop(0)
        except BufferError:
            # Preserve the already normalized envelopes. Re-normalizing their
            # raw evidence rows would suppress a terminal phase — or a
            # coverage-refused flush — on retry.
            deferred = (remaining, next_cursor)
            raise
        if lease and next_cursor is not None:
            lease.unclosed_channel_messages = {
                session: document for session, document in normalizer.channel_documents().items()
                if lease.admits_channel_event(document)
            }
            lease.persist(
                active=True,
                cursor=next_cursor,
                sequence=payloads[-1].get("sequence") if payloads else None,
            )
        deferred = None

    def handle(raw: str, next_cursor: int | None = None) -> None:
        nonlocal name, hear_all
        request = panel_focus_request(raw) if lease and args.follow else None
        if request is not None:
            assert lease is not None
            result = lease.focus_panel(request)
            if result is not None:
                try:
                    publish_reply_event(Path(lease.bus), result, bridge_root=lease.root)
                except (OSError, ValueError) as error:
                    sys.stderr.write(f"bus-demux: panel focus receipt not published: {error}\n")
            if next_cursor is not None and not normalizer.storage.pending:
                lease.persist(active=True, cursor=next_cursor)
            return
        # Coverage-refused flushes precede the row that triggered them: they
        # carry utterances older than the channel receipt on this line.
        events = normalized_revision_events(raw, normalizer, lease)
        if normalizer.storage.pending:
            return
        payloads: list[dict[str, Any]] = []
        for event in events:
            if event.get("schema") == DELIVERY_CONTROL_SCHEMA:
                if lease:
                    payloads.extend(lease.control_delivery(event))
                continue
            if lease and not lease.admits_channel_event(event):
                continue
            if short_spoken_broadcast(event):
                key = draft_key(event)
                discard_message_drafts(key)
                # Do not queue a preview from this same decoded batch after
                # its refusal has already retired persisted previews.
                payloads = [payload for payload in payloads
                            if payload.get("kind") not in DRAFT_KINDS or draft_key(payload) != key]
            payload = consider(
                event,
                name=name,
                hear_all=hear_all,
                drafts=args.drafts,
                debug=args.debug,
                recipients=recipients,
            )
            if payload is None:
                continue
            if args.become and payload.get("kind") == "name_assignment" and not name:
                name = str(payload["name"])
                hear_all = False
                if lease:
                    lease.bind_name(name)
                sys.stderr.write(f"bus-demux: bound name={name}\n")
            if lease:
                lease.enrich(payload)
            payloads.append(payload)
        if not payloads:
            if lease and next_cursor is not None:
                lease.unclosed_channel_messages = {
                    session: document for session, document in normalizer.channel_documents().items()
                    if lease.admits_channel_event(document)
                }
                lease.persist(
                    active=True,
                    cursor=next_cursor,
                    sequence=events[-1].get("sequence") if events else None,
                )
            return
        # Read progress is independent of receipt. The original envelopes are
        # made durable before emission and remain pending until acknowledged.
        deliver(payloads, next_cursor)

    try:
        if lease:
            lease.collect_acknowledgments(native)
            for payload in lease.pending.values():
                if delivery_acknowledged(lease.root, lease.lease_id, payload["delivery_id"], payload):
                    continue
                publish(payload)
                if (native and effective_wakeup(args) == "codex-queue"
                        and delivery_broadcast_policy(lease.root, payload) == "on"):
                    native.enqueue(payload)
            flush_human_drafts()
        if args.once:
            last = None
            recipients = registered_recipients(args.bridge_home, path)
            for raw in replay(path):
                events = normalized_revision_events(raw, normalizer, lease)
                for event in events:
                    if event.get("schema") == DELIVERY_CONTROL_SCHEMA:
                        if lease:
                            released = lease.control_delivery(event)
                            if released:
                                deliver(released, None)
                        continue
                    if lease and not lease.admits_channel_event(event):
                        continue
                    if short_spoken_broadcast(event):
                        key = draft_key(event)
                        discard_message_drafts(key)
                        if last is not None and draft_key(last) == key:
                            last = None
                    payload = consider(
                        event,
                        name=name,
                        hear_all=hear_all,
                        drafts=args.drafts,
                        debug=False,
                        recipients=recipients,
                    )
                    if payload is not None:
                        last = payload
            if normalizer.storage.pending:
                raise ValueError("incomplete storage record")
            if last is None:
                return 1
            if lease:
                lease.enrich(last)
            if (not lease and (hold_timestamp(last.get("hold_until")) or 0) <= time.time()
                    or lease and lease.queue_delivery(last)):
                publish(last)
            flush_human_drafts()
            return 0

        if lease:
            offset = lease.cursor
        elif args.follow and not args.from_start:
            try:
                offset = generation_metadata(path).st_size
            except FileNotFoundError:
                offset = 0
        else:
            offset = 0

        sys.stderr.write(
            f"bus-demux: bus={path} name={name or '*'} follow={int(args.follow)}"
            f" lease={lease.lease_id if lease else '-'}"
        )
        if args.follow:
            event_trigger = BusEventTrigger(path, args.interval)
            sys.stderr.write(f" trigger={event_trigger.mode}")
        sys.stderr.write("\n")
        last_heartbeat = time.monotonic()
        waiting_for_ack = False
        while True:
            if lease:
                lease.collect_acknowledgments(native)
            try:
                if deferred is not None:
                    deliver(*deferred)
                    assert lease is not None
                    offset = lease.cursor
                previous_offset = offset
                entries, offset = iter_new_lines(path, offset)
                if entries:
                    recipients = registered_recipients(args.bridge_home, path)
                for raw, next_cursor in entries:
                    handle(raw, next_cursor)
                if lease:
                    deliver(lease.ready_held(), None)
                flush_human_drafts()
                if lease and not entries and offset != previous_offset:
                    lease.persist(active=True, cursor=offset)
            except BufferError:
                if not args.follow:
                    raise
                assert lease is not None
                offset = lease.cursor
                if not waiting_for_ack:
                    sys.stderr.write(
                        "bus-demux: mailbox full; waiting for acknowledgment\n"
                    )
                waiting_for_ack = True
            else:
                waiting_for_ack = False
            if not args.follow:
                if normalizer.storage.pending:
                    raise ValueError("incomplete storage record")
                return 0
            if lease and time.monotonic() - last_heartbeat >= 1.0:
                # Observe every second; rewrite the lease only when it changed
                # or its heartbeat ages (see SessionLease.heartbeat).
                lease.heartbeat(cursor=lease.cursor if normalizer.storage.pending else offset)
                last_heartbeat = time.monotonic()
            assert event_trigger is not None
            event_trigger.wait(timeout=1.0)
    except KeyboardInterrupt:
        return 130
    except BufferError as error:
        sys.stderr.write(f"bus-demux: {error}\n")
        return 4
    finally:
        if native:
            native.close()
        if event_trigger:
            event_trigger.close()
        if lease:
            lease.close()


# =============================================================================
# § 11. Speech: credentials, voice profiles, TTS and playback
# =============================================================================


class SpeechCredentialError(Exception):
    """Only a bounded reason leaves the credential resolver, never provider data."""

    def __init__(self, reason: str):
        super().__init__(reason)
        self.reason = reason


def _xai_oauth_account(path: Path) -> tuple[dict[str, Any], str, dict[str, Any]] | None:
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(descriptor, "rb") as handle:
            metadata = os.fstat(handle.fileno())
            if not S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid() or metadata.st_size > 1 << 20:
                raise SpeechCredentialError("credential_storage")
            data = json.loads(handle.read((1 << 20) + 1))
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        raise SpeechCredentialError("credential_storage") from None
    if not isinstance(data, dict):
        raise SpeechCredentialError("credential_storage")
    for endpoint, value in data.items():
        if (
            str(endpoint).split("::", 1)[0].rstrip("/") == "https://auth.x.ai"
            and isinstance(value, dict) and value.get("auth_mode") == "oidc"
            and isinstance(value.get("key"), str) and value["key"]
        ):
            return data, endpoint, value
    return None


def _xai_oauth_needs_refresh(account: dict[str, Any]) -> bool:
    expiry = account.get("expires_at")
    if expiry is None:
        # A store with no declared lifetime has no proactive refresh deadline.
        return False
    try:
        if isinstance(expiry, str):
            instant = datetime.datetime.fromisoformat(expiry.replace("Z", "+00:00"))
            if instant.tzinfo is None:
                return True
            expires = instant.timestamp()
        else:
            expires = float(expiry)
        return not expires > time.time() + 120
    except (ValueError, TypeError, OverflowError):
        return True


def _refresh_xai_speech_account(account: dict[str, Any]) -> dict[str, Any]:
    """Refresh one grant at the fixed issuer, without redirects or body diagnostics."""
    import http.client
    import ssl
    import urllib.error
    import urllib.parse
    import urllib.request

    refresh = account.get("refresh_token")
    client = account.get("oidc_client_id") or "b1a00492-073a-47ea-816f-4c329264a828"
    if not isinstance(refresh, str) or not refresh or not isinstance(client, str):
        raise SpeechCredentialError("credential_rejected")
    request = urllib.request.Request(
        "https://auth.x.ai/oauth2/token",
        data=urllib.parse.urlencode({
            "grant_type": "refresh_token", "client_id": client, "refresh_token": refresh,
        }).encode("utf-8"),
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    opener = urllib.request.OpenerDirector()
    opener.add_handler(urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    try:
        with opener.open(request, timeout=30) as response:
            if not 200 <= response.status < 300:
                reason = "credential_rejected" if response.status in (400, 401, 403) else "network"
                raise SpeechCredentialError(reason)
            raw = response.read(65537)
        if len(raw) > 65536:
            raise SpeechCredentialError("credential_refresh_invalid")
        body = json.loads(raw)
        key = body.get("access_token")
        rotated = body.get("refresh_token", refresh)
        lifetime = body.get("expires_in")
        if (
            not isinstance(key, str) or not key or not isinstance(rotated, str) or not rotated
            or isinstance(lifetime, bool) or not isinstance(lifetime, (int, float))
            or not 120 < lifetime < 366 * 86400
        ):
            raise SpeechCredentialError("credential_refresh_invalid")
        updated = dict(account)
        updated.update(key=key, refresh_token=rotated, expires_at=(
            datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=lifetime)
        ).isoformat().replace("+00:00", "Z"))
        return updated
    except (OSError, urllib.error.URLError, http.client.HTTPException):
        raise SpeechCredentialError("network") from None
    except (ValueError, TypeError, AttributeError, OverflowError):
        raise SpeechCredentialError("credential_refresh_invalid") from None


def _xai_oidc_speech_key() -> str | None:
    """One Grok store, one cross-process lock, re-read before rotating its grant."""
    path = Path.home() / ".grok" / "auth.json"
    found = _xai_oauth_account(path)
    if found is None:
        return None
    if not _xai_oauth_needs_refresh(found[2]):
        return found[2]["key"]
    lock_path = path.with_name("auth.json.lock")
    try:
        descriptor = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        with os.fdopen(descriptor, "r+b") as lock:
            metadata = os.fstat(lock.fileno())
            if not S_ISREG(metadata.st_mode) or metadata.st_uid != os.getuid():
                raise SpeechCredentialError("credential_storage")
            deadline = time.monotonic() + 15
            while True:
                try:
                    fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        found = _xai_oauth_account(path)
                        if found is not None and not _xai_oauth_needs_refresh(found[2]):
                            return found[2]["key"]
                        raise SpeechCredentialError("credential_busy")
                    time.sleep(0.05)
            # Grok uses this same lock file. Never unlink a held lock or steal
            # it on age: the kernel releases it after a crashed process exits.
            identity = (metadata.st_dev, metadata.st_ino)
            def owns_lock() -> bool:
                current = lock_path.stat(follow_symlinks=False)
                return (current.st_dev, current.st_ino) == identity
            if not owns_lock():
                raise SpeechCredentialError("credential_busy")
            found = _xai_oauth_account(path)
            if found is None:
                return None
            data, endpoint, account = found
            if not _xai_oauth_needs_refresh(account):
                return account["key"]
            lock.seek(0)
            lock.write(f"{os.getpid()}:{int(time.time())}".encode("ascii"))
            lock.truncate()
            lock.flush()
            updated = _refresh_xai_speech_account(account)
            if not owns_lock():
                raise SpeechCredentialError("credential_busy")
            latest = _xai_oauth_account(path)
            if latest is None:
                raise SpeechCredentialError("credential_storage")
            # Preserve other accounts and a concurrent explicit login/logout.
            if latest[1] != endpoint or latest[2] != account:
                if not _xai_oauth_needs_refresh(latest[2]):
                    return latest[2]["key"]
                raise SpeechCredentialError("credential_busy")
            data = latest[0]
            data[endpoint] = updated
            # Account order selects the same grant on the next call. The bus
            # JSON writer sorts keys; this external store must retain its order.
            atomic_bytes(path, (json.dumps(data, ensure_ascii=False) + "\n").encode("utf-8"))
            return updated["key"]
    except OSError:
        raise SpeechCredentialError("credential_storage") from None


def _xai_speech_key() -> str | None:
    """Explicit Keychain key first, then the automatically renewed Grok grant."""
    import subprocess

    probe = subprocess.run(
        ["/usr/bin/security", "find-generic-password", "-s",
         "com.vetcoders.codescribe", "-a", "LLM_XAI_API_KEY", "-w"],
        capture_output=True, text=True,
    )
    key = probe.stdout.strip() if probe.returncode == 0 else ""
    if key:
        return key
    return _xai_oidc_speech_key()


def _openai_speech_key() -> str | None:
    """Explicit env first, then a plain Keychain item — never the app bundle.

    Codex OAuth carries no public audio permission, so the OpenAI speaker is
    key-only. The app's Keychain bundle stays app-private by design; this
    helper reads only the surfaces meant for external tools.
    """
    import subprocess

    env_key = os.environ.get("LLM_OPENAI_API_KEY", "").strip()
    if env_key:
        return env_key
    probe = subprocess.run(
        [
            "security",
            "find-generic-password",
            "-s",
            "com.vetcoders.codescribe",
            "-a",
            "LLM_OPENAI_API_KEY",
            "-w",
        ],
        capture_output=True,
        text=True,
    )
    key = probe.stdout.strip() if probe.returncode == 0 else ""
    return key or None


VOICES_FILENAME = "voices.json"
DEFAULT_VOICE = "leo"


def _stored_voice(root: Path, name: str | None) -> str | None:
    """The flat ``bindings`` voice for a name, when the store has one."""
    if name:
        mapping = read_json(root / VOICES_FILENAME) or {}
        bindings = mapping.get("bindings", mapping)
        voice = bindings.get(str(name).lower()) if isinstance(bindings, dict) else None
        if isinstance(voice, str) and voice:
            return voice
    return None


def voice_profile_with_source(
    root: Path, name: str | None
) -> tuple[dict[str, Any], str]:
    """Voice profile plus where its voice came from: ``profile`` or ``default``.

    `profiles.<name>` (voice, speed, style, provider) wins over the flat
    `bindings` entry; both fall back to the male default so an unprofiled
    agent still speaks.
    """
    profile: dict[str, Any] = {}
    if name:
        mapping = read_json(root / VOICES_FILENAME) or {}
        profiles = mapping.get("profiles")
        if isinstance(profiles, dict):
            candidate = profiles.get(str(name).lower())
            if isinstance(candidate, dict):
                profile = dict(candidate)
    source = "profile"
    if not isinstance(profile.get("voice"), str) or not profile.get("voice"):
        stored = _stored_voice(root, name)
        profile["voice"] = stored or DEFAULT_VOICE
        source = "profile" if stored else "default"
    speed = profile.get("speed")
    if not isinstance(speed, (int, float)) or speed <= 0:
        profile["speed"] = DEFAULT_SPEECH_SPEED
    return profile, source


def voice_profile(root: Path, name: str | None) -> dict[str, Any]:
    """Full voice profile for a name from <bridge-home>/voices.json.

    The Founder's approved profiles are the single voice truth — callers must
    not hardcode a voice around this.
    """
    return voice_profile_with_source(root, name)[0]


def _voice_store(path: Path) -> dict[str, Any]:
    """Current voices.json content; an unreadable store refuses, never resets."""
    if not path.exists():
        return {}
    state = read_json(path)
    if state is None or (
        "profiles" in state and not isinstance(state.get("profiles"), dict)
    ):
        raise OSError("voice profiles are unreadable or invalid; nothing changed")
    return state


def write_voice_profile(
    root: Path,
    name: str,
    *,
    voice: str | None,
    speed: float | None,
    vendor: str | None,
) -> Path:
    """Merge one name's voice profile into voices.json; other profiles stay.

    Same convention as :func:`write_channel_binding`: an exclusive lock on a
    stable sibling around read/merge/atomic replace, so concurrent attaches
    cannot drop each other's profiles.
    """
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = root / VOICES_FILENAME
    with open(path.with_suffix(".lock"), "a+b") as lock:
        os.fchmod(lock.fileno(), 0o600)
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        state = _voice_store(path)
        profiles = dict(state.get("profiles") or {})
        key = name.lower()
        entry = profiles.get(key)
        entry = dict(entry) if isinstance(entry, dict) else {}
        if voice:
            entry["voice"] = voice
        if speed is not None:
            entry["speed"] = speed
        if vendor:
            entry["provider"] = vendor
        profiles[key] = entry
        state["profiles"] = profiles
        atomic_json(path, state)
    return path


#: Bounded read of a refused TTS response, for classification only.
TTS_ERROR_BODY_BYTES = 8192
#: Error-code field markers. Only these named fields of a JSON error body are
#: inspected, and only the resulting enum ever leaves the classifier: a vendor
#: body can quote the rejected credential back.
TTS_QUOTA_MARKERS = (
    "spending-limit",
    "spending limit",
    "insufficient_quota",
    "credits",
    "quota",
)
TTS_CREDENTIAL_MARKERS = (
    "could not be validated",
    "invalid_api_key",
    "invalid api key",
    "incorrect api key",
    "invalid_token",
    "unauthenticated",
    "unauthorized",
)


def tts_failure_reason(status: int, body: bytes) -> str:
    """``quota_exhausted`` | ``credential_rejected`` | ``http_<status>``.

    xAI answers both an unvalidated token and an exhausted spending limit
    with 403 (two Founder replies failed that way on 2026-09-29 as a bare
    "tts request failed (403)"), so the status alone cannot tell the agent
    whether to re-login or to top up.
    """
    fields: list[str] = []

    def collect(node: Any, depth: int) -> None:
        # Vendors nest at most one ``error`` object; deeper is not an error code.
        if not isinstance(node, dict) or depth > 2:
            return
        for key in ("code", "error", "message", "type"):
            value = node.get(key)
            if isinstance(value, str):
                fields.append(value.casefold())
            elif isinstance(value, dict):
                collect(value, depth + 1)

    try:
        collect(json.loads(body.decode("utf-8", errors="replace")), 0)
    except (ValueError, RecursionError):
        pass
    marker_text = "\n".join(fields)
    if any(marker in marker_text for marker in TTS_QUOTA_MARKERS):
        return "quota_exhausted"
    if status == 401 or any(
        marker in marker_text for marker in TTS_CREDENTIAL_MARKERS
    ):
        return "credential_rejected"
    return f"http_{status}"


def _tts_exchange(request: Any, on_pcm: Any = None) -> tuple[bytes | None, str | None, str | None]:
    """POST one TTS request: (pcm, None, None) or (None, error, reason).

    Install only TLS transport: no file handler, proxy or redirect handler.
    Certificate and hostname verification are enabled explicitly by the
    default TLS context. The error string names the status or exception
    class only; the reason is an enum. Neither echoes the body.
    """
    import http.client
    import ssl
    import urllib.error
    import urllib.request

    opener = urllib.request.OpenerDirector()
    opener.add_handler(
        urllib.request.HTTPSHandler(context=ssl.create_default_context())
    )
    try:
        with opener.open(request, timeout=10 if on_pcm is not None else 60) as response:
            if not 200 <= response.status < 300:
                try:
                    detail = response.read(TTS_ERROR_BODY_BYTES)
                except (OSError, http.client.HTTPException):
                    detail = b""
                return (
                    None,
                    f"tts request failed ({response.status})",
                    tts_failure_reason(response.status, detail),
                )
            if on_pcm is None:
                return response.read(), None, None
            opened = getattr(on_pcm, "response_opened", None)
            if opened is not None:
                opened(response)
            # read1 returns the currently available transport bytes, rather
            # than waiting for an entire sentence (or a full read buffer).
            pcm = bytearray()
            pending = b""
            while block := response.read1(16384):
                pcm.extend(block)
                pending += block
                aligned = len(pending) - len(pending) % 2
                if aligned:
                    on_pcm(pending[:aligned])
                    pending = pending[aligned:]
            if pending or not pcm:
                return None, "invalid PCM response", "invalid_audio"
            return bytes(pcm), None, None
    except (OSError, urllib.error.URLError, http.client.HTTPException) as error:
        return None, f"tts request failed ({error.__class__.__name__})", "network"


SPEECH_CACHE_SCHEMA = "codescribe.speech-cache.v1"
# Longer than one TTS request (60 s timeout), so a waiter normally gets the
# first caller's recording; past it the waiter synthesizes on its own.
SPEECH_LOCK_WAIT_SECONDS = 75.0
SPEECH_LOCK_POLL_SECONDS = 0.05


def speech_cache_key(fields: dict[str, Any]) -> str:
    """sha256 of the canonical JSON of everything that shapes the audio."""
    canonical = json.dumps(fields, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def _read_cached_speech(path: Path) -> bytes | None:
    """PCM s16le 24 kHz mono from one cached WAV, or None when absent or not that shape."""
    import wave

    try:
        with wave.open(str(path), "rb") as source:
            if (source.getnchannels(), source.getsampwidth(), source.getframerate()) != (1, 2, 24000):
                return None
            return source.readframes(source.getnframes()) or None
    except (OSError, EOFError, wave.Error):
        return None


def _write_speech_atomically(path: Path, write: Any) -> None:
    import tempfile

    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=f".{path.name}.", delete=False) as handle:
        staged = Path(handle.name)
    try:
        write(staged)
        os.replace(staged, path)
    except BaseException:
        staged.unlink(missing_ok=True)
        raise


def _speech_lock(directory: Path, key: str, cancelled: Any = None) -> int | None:
    """Single flight per key: a held flock on `<speech>/<sha256>.lock`, or None.

    Bounded like the playback lock. None after the wait or on any OS error
    means the caller synthesizes unlocked: a duplicate payment, never a refusal.
    """
    try:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor = os.open(directory / f"{key}.lock", os.O_RDWR | os.O_CREAT, 0o600)
    except OSError:
        return None
    deadline = time.monotonic() + SPEECH_LOCK_WAIT_SECONDS
    while True:
        if cancelled is not None and cancelled():
            os.close(descriptor)
            return None
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return descriptor
        except BlockingIOError:
            if time.monotonic() >= deadline:
                os.close(descriptor)
                return None
            time.sleep(SPEECH_LOCK_POLL_SECONDS)
        except OSError:
            os.close(descriptor)
            return None


def _cached_speech(
    root: Path | None,
    fields: dict[str, Any],
    synthesize: Any,
    *,
    reply_id: str | None = None,
    cancelled: Any = None,
) -> tuple[bytes | None, str | None, str | None]:
    """Every synthesis stays on disk; the same words in the same voice never call the API twice.

    `<bridge_home>/speech/<sha256>.wav` holds the PCM and `<sha256>.json` says
    what produced it. The key covers provider, voice, speed, language, text
    and any provider model. A hit needs no credential and no network. A miss
    synthesizes and stores both files atomically before playback is even
    queued, so a refused, busy or stopped playback keeps the recording. A
    failed write costs only the reuse: the fresh PCM still plays.
    """
    directory = (root if root is not None else bridge_home()) / "speech"
    key = speech_cache_key(fields)
    audio = directory / f"{key}.wav"
    cached = _read_cached_speech(audio)
    if cached is not None:
        return cached, None, None
    # Two callers missing the same key at once pay once: the second waits for
    # the first and reads its recording.
    lock = (_speech_lock(directory, key, cancelled) if cancelled is not None
            else _speech_lock(directory, key))
    try:
        if cancelled is not None and cancelled():
            return None, "playback stopped", "stopped"
        if lock is not None:
            cached = _read_cached_speech(audio)
            if cached is not None:
                return cached, None, None
        return _synthesize_and_store(directory, key, audio, fields, synthesize, reply_id)
    finally:
        if lock is not None:
            os.close(lock)


def _synthesize_and_store(
    directory: Path,
    key: str,
    audio: Path,
    fields: dict[str, Any],
    synthesize: Any,
    reply_id: str | None,
) -> tuple[bytes | None, str | None, str | None]:
    import wave

    pcm, error, reason = synthesize()
    if pcm is None:
        return pcm, error, reason
    try:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        # `text` is the exact string sent to TTS and the PCM is whole, silence
        # included: an utterance-level text+audio pair for STT and ledger
        # fixtures, not word timings. Synthesis does not prove every word was
        # spoken, so fidelity stays unverified until a listener checks it.
        sidecar = {"schema": SPEECH_CACHE_SCHEMA, **fields, "sha256": key,
                   "alignment": "utterance", "tts_fidelity": "unverified",
                   "format": {"sample_rate": 24000, "encoding": "s16le", "channels": 1,
                              "samples": len(pcm) // 2},
                   "created_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")}
        if reply_id:
            sidecar["reply_id"] = reply_id
        # Sidecar first: a WAV on disk always has its provenance beside it.
        _write_speech_atomically(directory / f"{key}.json", lambda path: path.write_text(
            json.dumps(sidecar, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"))

        def write_wav(path: Path) -> None:
            with wave.open(str(path), "wb") as sink:
                sink.setnchannels(1)
                sink.setsampwidth(2)
                sink.setframerate(24000)
                sink.writeframes(pcm)

        _write_speech_atomically(audio, write_wav)
    except OSError as failure:
        sys.stderr.write(f"x9bus: speech cache write failed ({failure.__class__.__name__})\n")
    return pcm, None, None


def _control_reply_id(control: ReplyPlaybackControl | None) -> str | None:
    reply = getattr(control, "reply", None)
    value = reply.get("reply_id") if isinstance(reply, dict) else None
    return value if isinstance(value, str) else None


def speech_sentence_chunks(text: str, minimum: int = 40) -> list[str]:
    """Sentence boundaries outside code, decimals, initials and Polish abbreviations.

    Small sentences join the next one; a small final tail joins its predecessor.
    Nothing inside a backtick span/fence is a sentence boundary.
    """
    abbreviations = {"np", "tj", "itd", "itp", "m.in", "tzn", "dr", "prof", "mgr",
                     "lek", "wet", "ul", "al", "nr", "godz", "r", "str", "ok", "św"}
    boundaries = []
    code_ticks = 0
    index = 0
    while index < len(text):
        character = text[index]
        if character == "`":
            end = index
            while end < len(text) and text[end] == "`":
                end += 1
            count = end - index
            if code_ticks == 0:
                code_ticks = count
            elif code_ticks == count:
                code_ticks = 0
            index = end
            continue
        if not code_ticks and character in ".!?…":
            end = index + 1
            while end < len(text) and text[end] in '.!?…\"”’»)]':
                end += 1
            token = re.search(r"([\w.]+)$", text[:index], re.UNICODE)
            word = token.group(1) if token else ""
            abbreviation = character == "." and (word.casefold() in abbreviations or word.isdigit()
                or (len(word) == 1 and word.isalpha()))
            if not abbreviation and (end == len(text) or text[end].isspace()):
                boundaries.append(end)
        index += 1
    chunks, start = [], 0
    for end in boundaries:
        piece = text[start:end].strip()
        if len(piece) >= minimum:
            chunks.append(piece)
            start = end
    tail = text[start:].strip()
    if tail:
        if chunks and len(tail) < minimum:
            chunks[-1] += " " + tail
        else:
            chunks.append(tail)
    return chunks


class _PCMStreamDescription(ctypes.Structure):
    _fields_ = [
        ("sample_rate", ctypes.c_double),
        ("format_id", ctypes.c_uint32),
        ("format_flags", ctypes.c_uint32),
        ("bytes_per_packet", ctypes.c_uint32),
        ("frames_per_packet", ctypes.c_uint32),
        ("bytes_per_frame", ctypes.c_uint32),
        ("channels_per_frame", ctypes.c_uint32),
        ("bits_per_channel", ctypes.c_uint32),
        ("reserved", ctypes.c_uint32),
    ]


class _PCMQueueBuffer(ctypes.Structure):
    _fields_ = [
        ("capacity", ctypes.c_uint32),
        ("data", ctypes.c_void_p),
        ("byte_size", ctypes.c_uint32),
        ("user_data", ctypes.c_void_p),
        ("packet_capacity", ctypes.c_uint32),
        ("packet_descriptions", ctypes.c_void_p),
        ("packet_count", ctypes.c_uint32),
    ]


_PCMQueueBufferRef = ctypes.POINTER(_PCMQueueBuffer)
_PCMQueueCallback = ctypes.CFUNCTYPE(
    None, ctypes.c_void_p, ctypes.c_void_p, _PCMQueueBufferRef
)


class PCMStreamPlayer:
    """Small process-shaped AudioQueue owner; enqueue never waits for capacity.

    Each enqueue accepts up to BLOCK_BYTES. Call can_enqueue() before enqueue;
    a full queue raises BufferError instead of delaying a Stop/take-start check.
    finish() means all input has arrived. poll() returns 0 only after the native
    queue has stopped, not merely after its last buffer became reusable.
    """

    BLOCK_BYTES = 16384
    MAX_PENDING = 8
    BYTES_PER_SECOND = 48000
    PREFILL_BYTES = 14400  # 300 ms of 24 kHz mono s16le, independent of fragments.
    PREFILL_SECONDS = 0.3
    _IS_RUNNING = 0x6171726E  # AudioQueue.h: kAudioQueueProperty_IsRunning ('aqrn').

    def __init__(self, *, _library: Any = None) -> None:
        if _library is None:
            if sys.platform != "darwin":
                raise OSError("PCM streaming playback requires macOS")
            _library = ctypes.CDLL(
                "/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox"
            )
        self._api = _library
        self._condition = threading.Condition()
        # Public native operations serialize independently of the callback's
        # condition, so Dispose/Stop can invoke callbacks without deadlocking.
        self._operations = threading.RLock()
        self._queue = ctypes.c_void_p()
        self._pending: dict[int, tuple[Any, int]] = {}
        self._pending_bytes = 0
        self._available: list[Any] = []
        self._tail = b""
        self._prefill_at: float | None = None
        self._start_reserve_bytes = 0
        self._enqueued_bytes = 0
        self._last_enqueue_at: float | None = None
        self._max_enqueue_gap = 0.0
        self._queue_empty_callbacks = 0
        self._started = False
        self._eof = False
        self._closed = False
        self.returncode: int | None = None
        self.error: str | None = None
        self._callback = _PCMQueueCallback(self._buffer_consumed)
        signatures = {
            "AudioQueueNewOutput": [ctypes.POINTER(_PCMStreamDescription),
                                    _PCMQueueCallback, ctypes.c_void_p,
                                    ctypes.c_void_p, ctypes.c_void_p,
                                    ctypes.c_uint32, ctypes.POINTER(ctypes.c_void_p)],
            "AudioQueueAllocateBuffer": [ctypes.c_void_p, ctypes.c_uint32,
                                         ctypes.POINTER(_PCMQueueBufferRef)],
            "AudioQueueEnqueueBuffer": [ctypes.c_void_p, _PCMQueueBufferRef,
                                        ctypes.c_uint32, ctypes.c_void_p],
            "AudioQueueStart": [ctypes.c_void_p, ctypes.c_void_p],
            "AudioQueueStop": [ctypes.c_void_p, ctypes.c_ubyte],
            "AudioQueueDispose": [ctypes.c_void_p, ctypes.c_ubyte],
            "AudioQueueGetProperty": [ctypes.c_void_p, ctypes.c_uint32,
                                      ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint32)],
        }
        for name, arguments in signatures.items():
            function = getattr(self._api, name)
            function.argtypes = arguments
            function.restype = ctypes.c_int32
        # lpcm, signed integer + packed, native little endian, one 16-bit sample
        # per mono frame. The framework supplies its own callback thread.
        description = _PCMStreamDescription(
            24000.0, 0x6C70636D, (1 << 2) | (1 << 3), 2, 1, 2, 1, 16, 0
        )
        self._check(self._api.AudioQueueNewOutput(
            ctypes.byref(description), self._callback, None, None, None, 0,
            ctypes.byref(self._queue),
        ), "create")

    @staticmethod
    def _check(status: int, operation: str) -> None:
        if status:
            raise OSError(f"AudioQueue {operation} failed ({int(status)})")

    def _buffer_consumed(self, _context: Any, _queue: Any, buffer: Any) -> None:
        # AudioQueueFreeBuffer is illegal while the queue is running. Reuse
        # completed buffers; AudioQueueDispose releases all allocations later.
        address = ctypes.cast(buffer, ctypes.c_void_p).value
        with self._condition:
            owned, size = self._pending.pop(address, (None, 0))
            if owned is not None:
                self._pending_bytes -= size
                if not self._closed:
                    self._available.append(owned)
                    if self._started and not self._eof and not self._pending:
                        self._queue_empty_callbacks += 1
            self._condition.notify_all()

    @property
    def pending(self) -> int:
        with self._condition:
            return len(self._pending)

    def can_enqueue(self) -> bool:
        with self._condition:
            return (not self._closed and not self._eof
                    and len(self._pending) < self.MAX_PENDING)

    def begin_prefill(self) -> float:
        with self._condition:
            if self._prefill_at is None:
                self._prefill_at = time.monotonic()
            return self._prefill_at

    def start_if_ready(self, *, force: bool = False) -> None:
        """Start on PCM duration, the startup deadline, or a short stream's EOF.

        The feeder calls this even without new PCM, so a slow response cannot
        leave an already queued short prefix waiting indefinitely.
        """
        with self._operations:
            with self._condition:
                if self._closed or self._started or not self._pending:
                    return
                if not (force or self._pending_bytes >= self.PREFILL_BYTES or (
                    self._prefill_at is not None
                    and time.monotonic() - self._prefill_at >= self.PREFILL_SECONDS
                )):
                    return
                reserve = self._pending_bytes
            # No condition held: the native call is allowed to invoke callbacks.
            self._check(self._api.AudioQueueStart(self._queue, None), "start")
            with self._condition:
                self._started = True
                self._start_reserve_bytes = reserve

    def diagnostics(self) -> dict[str, float | int]:
        """Queue observations only; reusable buffers do not measure device underruns."""
        with self._condition:
            return {
                "enqueued_pcm_ms": self._enqueued_bytes * 1000 / self.BYTES_PER_SECOND,
                "pending_pcm_ms": self._pending_bytes * 1000 / self.BYTES_PER_SECOND,
                "start_reserve_ms": self._start_reserve_bytes * 1000 / self.BYTES_PER_SECOND,
                "max_enqueue_gap_ms": self._max_enqueue_gap * 1000,
                "queue_empty_callbacks": self._queue_empty_callbacks,
            }

    def enqueue(self, pcm: bytes) -> None:
        if len(pcm) > self.BLOCK_BYTES:
            raise ValueError("PCM block exceeds streaming buffer capacity")
        with self._operations:
            with self._condition:
                if self._closed or self._eof:
                    raise OSError("PCM stream is closed")
                if len(self._pending) >= self.MAX_PENDING:
                    raise BufferError("PCM streaming queue is full")
                data = self._tail + pcm
                self._tail = data[-1:] if len(data) % 2 else b""
                data = data[:len(data) - len(self._tail)]
                if not data:
                    return
                if self._prefill_at is None:
                    self._prefill_at = time.monotonic()
                buffer = self._available.pop() if self._available else None
            if buffer is None:
                buffer = _PCMQueueBufferRef()
                self._check(self._api.AudioQueueAllocateBuffer(
                    self._queue, self.BLOCK_BYTES, ctypes.byref(buffer)
                ), "allocate")
            ctypes.memmove(buffer.contents.data, data, len(data))
            buffer.contents.byte_size = len(data)
            address = ctypes.cast(buffer, ctypes.c_void_p).value
            with self._condition:
                self._pending[address] = (buffer, len(data))
                self._pending_bytes += len(data)
            status = self._api.AudioQueueEnqueueBuffer(self._queue, buffer, 0, None)
            if status:
                with self._condition:
                    owned, size = self._pending.pop(address, (None, 0))
                    if owned is not None:
                        self._pending_bytes -= size
                        self._available.append(owned)
                self._check(status, "enqueue")
            with self._condition:
                now = time.monotonic()
                if self._last_enqueue_at is not None:
                    self._max_enqueue_gap = max(self._max_enqueue_gap, now - self._last_enqueue_at)
                self._last_enqueue_at = now
                self._enqueued_bytes += len(data)
            self.start_if_ready()

    def finish(self) -> None:
        with self._operations:
            with self._condition:
                if self._closed or self._eof:
                    return
                if self._tail:
                    raise ValueError("PCM stream ended inside a 16-bit sample")
                self._eof = True
            self.start_if_ready(force=True)
            if self._started:
                # Asynchronous drain. poll also checks IsRunning, since a buffer
                # can become reusable before its last sample reaches hardware.
                self._check(self._api.AudioQueueStop(self._queue, False), "drain")

    def _dispose(self, result: int) -> None:
        # Caller holds _operations, never _condition during the native call.
        with self._condition:
            if self._closed:
                return
            self._closed = True
            queue = self._queue
            self._queue = ctypes.c_void_p()
        status = self._api.AudioQueueDispose(queue, True)
        with self._condition:
            self._pending.clear()
            self._pending_bytes = 0
            self._available.clear()
            self._tail = b""
            self.returncode = result if not status else 1
            if status:
                self.error = f"AudioQueue dispose failed ({int(status)})"
            self._condition.notify_all()
        # Dispose has returned, so the SDK guarantees no further callbacks.
        # Keep the CFUNCTYPE callback alive for the complete native lifetime.

    def poll(self) -> int | None:
        with self._operations:
            with self._condition:
                if self.returncode is not None:
                    return self.returncode
                if not self._eof or self._pending:
                    return None
            if self._started:
                running = ctypes.c_uint32()
                size = ctypes.c_uint32(ctypes.sizeof(running))
                status = self._api.AudioQueueGetProperty(
                    self._queue, self._IS_RUNNING, ctypes.byref(running), ctypes.byref(size)
                )
                if status:
                    self.error = f"AudioQueue status failed ({int(status)})"
                    self._dispose(1)
                    return self.returncode
                if running.value:
                    return None
            self._dispose(0)
            return self.returncode

    def terminate(self) -> None:
        with self._operations:
            self._dispose(-15)

    def kill(self) -> None:
        with self._operations:
            self._dispose(-9)

    def wait(self, timeout: float | None = None) -> int:
        deadline = None if timeout is None else time.monotonic() + timeout
        while True:
            result = self.poll()
            if result is not None:
                return result
            if deadline is not None and time.monotonic() >= deadline:
                raise subprocess.TimeoutExpired("AudioQueue", timeout)
            with self._condition:
                self._condition.wait(0.02)


class SpeechPCMStream:
    """Bounded synthesis ahead of playback, with one cache entry per sentence."""
    CLOSE_JOIN_SECONDS = 0.25

    def __init__(self, chunks: list[str], synthesize: Any, stopped: Any = None):
        import queue
        import threading

        self.chunks, self.synthesize = chunks, synthesize
        self.stopped = stopped or (lambda: False)
        self.queue = queue.Queue(maxsize=8)
        self.cancelled = threading.Event()
        self.active_response: Any = None
        self.thread = threading.Thread(target=self._produce, name="reply-synthesis", daemon=True)

    def _put(self, event: Any) -> None:
        import queue

        while not self.cancelled.is_set():
            try:
                self.queue.put(event, timeout=0.05)
                return
            except queue.Full:
                pass
        raise OSError("speech cancelled")

    def _produce(self) -> None:
        try:
            for chunk in self.chunks:
                if self.cancelled.is_set():
                    return
                if self.stopped():
                    self._put(("done", (False, "playback stopped", "stopped")))
                    return
                emitted = 0

                def emit_pcm(pcm: bytes) -> None:
                    nonlocal emitted
                    for offset in range(0, len(pcm), 16384):
                        self._put(("pcm", pcm[offset:offset + 16384]))
                    emitted += len(pcm)

                emit_pcm.response_opened = self._response_opened
                pcm, error, reason = self.synthesize(chunk, emit_pcm)
                self.active_response = None
                if pcm is None:
                    self._put(("done", (False, error, reason)))
                    return
                # Cache hits (and hermetic whole-response transports) do not
                # invoke the streaming callback. Feed their complete PCM here.
                if not emitted:
                    emit_pcm(pcm)
            self._put(("done", (True, None, None)))
        except Exception as error:
            if not self.cancelled.is_set():
                self._put(("done", (False, f"synthesis failed ({error.__class__.__name__})", "network")))

    def start(self) -> None:
        self.thread.start()

    def _response_opened(self, response: Any) -> None:
        self.active_response = response
        if self.cancelled.is_set():
            self._interrupt_response()

    def _interrupt_response(self) -> None:
        import socket

        # Closing BufferedReader from another thread can wait for its read
        # lock. Shut down the underlying HTTPS socket first to unblock read1.
        response = self.active_response
        try:
            response.fp.raw._sock.shutdown(socket.SHUT_RDWR)
        except (AttributeError, OSError):
            pass

    def poll_audio(self) -> Any:
        import queue

        try:
            return self.queue.get_nowait()
        except queue.Empty:
            return None

    def close(self) -> str:
        self.cancelled.set()
        self._interrupt_response()
        if self.thread.ident is None:
            return "NOT_STARTED"
        # Headers, an unpublished error response or cache I/O can still be
        # blocked after cancellation. Bound this join, not their lifetime.
        # A late producer owns only its cancelled private queue and cache;
        # it cannot access the player, announcement or playback-lock owner.
        self.thread.join(timeout=self.CLOSE_JOIN_SECONDS)
        return "NOT_JOINED" if self.thread.is_alive() else "JOINED"


class _PCMStreamFeed:
    """Feed the single player without lifecycle, marker, or control filesystem I/O.

    Transport fragments coalesce into 100 ms blocks. A partial block waits at
    most 20 ms when native capacity is available; backpressure retains at most
    one transport block plus a partial block here, in addition to the existing
    bounded synthesis and native queues. Only the caller owns playback policy.
    """

    BLOCK_BYTES = 4800
    PARTIAL_SECONDS = 0.02
    WAIT_SECONDS = 0.005

    def __init__(self, stream: SpeechPCMStream, player: PCMStreamPlayer, first: bytes):
        self.stream, self.player, self.first = stream, player, first
        self.cancelled = threading.Event()
        self.finished = threading.Event()
        self.input_finished = threading.Event()
        self.result: tuple[bool, str | None, str | None] | None = None
        self.thread = threading.Thread(target=self._feed, name="reply-pcm-feed", daemon=True)

    def start(self) -> None:
        self.thread.start()

    def _feed(self) -> None:
        pending = bytearray(self.first)
        self.first = b""
        pending_since = time.monotonic()
        source_finished = False
        try:
            prefill_deadline = self.player.begin_prefill() + self.player.PREFILL_SECONDS
            while not self.cancelled.is_set():
                self.player.start_if_ready()
                if pending and self.player.can_enqueue() and (
                    len(pending) >= self.BLOCK_BYTES or source_finished
                    or time.monotonic() - pending_since >= self.PARTIAL_SECONDS
                ):
                    count = min(len(pending), self.BLOCK_BYTES)
                    self.player.enqueue(bytes(pending[:count]))
                    del pending[:count]
                    continue
                if source_finished and not pending:
                    self.player.finish()
                    self.input_finished.set()
                    self.result = (True, None, None)
                    return
                if not source_finished and len(pending) < self.BLOCK_BYTES:
                    event = self.stream.poll_audio()
                    if event is not None:
                        kind, value = event
                        if kind == "pcm":
                            if not pending:
                                pending_since = time.monotonic()
                            pending.extend(value)
                        elif not value[0]:
                            self.result = value
                            self.player.terminate()
                            return
                        else:
                            source_finished = True
                        continue
                # This wait never depends on filesystem work or a network read.
                # Cancellation wakes it even when the native queue is full.
                delay = self.WAIT_SECONDS
                now = time.monotonic()
                if now < prefill_deadline:
                    delay = min(delay, prefill_deadline - now)
                if pending and now < pending_since + self.PARTIAL_SECONDS:
                    delay = min(delay, pending_since + self.PARTIAL_SECONDS - now)
                self.cancelled.wait(delay)
        except (OSError, ValueError, BufferError) as error:
            if not self.cancelled.is_set():
                reason = "invalid_audio" if isinstance(error, ValueError) else "playback_failed"
                self.result = (False, f"PCM playback failed ({error.__class__.__name__})", reason)
                self.player.terminate()
        except Exception as error:
            if not self.cancelled.is_set():
                self.result = (False, f"PCM feed failed ({error.__class__.__name__})", "playback_failed")
                self.player.terminate()
        finally:
            self.finished.set()

    def close(self) -> None:
        # Stop before joining: neither a full queue nor an in-flight callback
        # can make cancellation wait for queued audio to play. Native Dispose
        # is serialized by the player's operations lock, never its condition.
        try:
            # Publish cancellation under the same native-operation lock as
            # enqueue/start. A feeder already waiting for it will see a closed
            # player, so no native enqueue/start can follow this cancellation.
            with self.player._operations:
                self.cancelled.set()
                _stop_playback(self.player)
        finally:
            if self.thread.ident is not None:
                self.thread.join()


# The language xAI speech is sent in. xAI honours only a bare two-letter code:
# with `auto` it takes a sentence opening with a short Polish word ("W", "U",
# "A", "I") for English and spells it ("W nocy" read as "double-u nocy"), and
# `pl-PL`, `pl_PL` or `polish` are accepted but read like `auto` (measured
# 2026-10-26: 30 of 168 wrong with `auto`, 0 of 168 with `pl`). The app sends
# the configured speech language the same way (`core/llm/speech.rs`,
# `tts_language`); both accept the languages the app knows, `pl` and `en`.
DEFAULT_TTS_LANGUAGE = "pl"
TTS_LANGUAGES = ("pl", "en")


def tts_language(environ: Any = None) -> str:
    """The bare code xAI speech is sent in: `CS_SAY_LANGUAGE`, else `pl`.

    The helper does not read the app's settings, so the language is its own
    variable. A region or variant is cut to the first part (`pl-PL` and
    `pl_PL` are `pl`), case is ignored, and anything that is not `pl` or
    `en` afterwards (`auto`, `polish`, `xx`) speaks `pl` with one warning.
    """
    raw = str((os.environ if environ is None else environ).get("CS_SAY_LANGUAGE") or "").strip()
    if not raw:
        return DEFAULT_TTS_LANGUAGE
    code = re.split(r"[-_]", raw, maxsplit=1)[0].lower()
    if code in TTS_LANGUAGES:
        return code
    sys.stderr.write(f"bus-demux: CS_SAY_LANGUAGE {raw!r} is not pl or en; speaking {DEFAULT_TTS_LANGUAGE}\n")
    return DEFAULT_TTS_LANGUAGE


# What a voice says of a message written for the screen. Founder, 2026-10-26:
# paths, slashes, underscores and version numbers were read out as English
# characters. Only the speaker gets this text; the published reply, its
# receipts and the screen keep the original. The rules are deterministic, so
# the same message always sounds the same and costs nothing to prepare.
SPOKEN_WORDS = {
    "pl": {"arrow": "na", "of": "z", "channel": "kanał", "range": "do", "union": "i",
           "section": "paragraf", "approx": "około"},
    "en": {"arrow": "to", "of": "of", "channel": "channel", "range": "to", "union": "and",
           "section": "section", "approx": "about"},
}
SPOKEN_FILE_SUFFIXES = ("py", "rs", "swift", "md", "json", "jsonl", "toml", "sh", "txt", "yml",
                        "yaml", "plist", "xcstrings", "wav", "log", "html", "js", "ts", "csv",
                        "command")
_SPOKEN_PATH_CHARS = r"[^\s/,;()\[\]„”“\"'<>]"
_SPOKEN_LIST_MARK = re.compile(r"^\s*(?:[-*•]+|#{1,6})\s+")
# "hania → as:" or "as (kanał 1) → Founder, Basia:" opening a message.
_SPOKEN_HEADER = re.compile(
    r"^(?P<name>[^\W\d_][\w-]*)(?:\s*\([^)\n]*\))?\s*(?:→|->|=>)\s*[^:\n]{1,80}:\s*")
_SPOKEN_URL = re.compile(r"\bhttps?://\S+")
_SPOKEN_BUILD_SUFFIX = re.compile(r"\b(\d+\.\d+\.\d+)\+[0-9A-Za-z]+(?:\.[0-9A-Za-z]+)*")
_SPOKEN_ROOTED_PATH = re.compile(
    rf"(?<![\w.~/-])(?:~|\.{{1,2}})?/{_SPOKEN_PATH_CHARS}+(?:/{_SPOKEN_PATH_CHARS}*)*")
_SPOKEN_LONG_PATH = re.compile(r"(?<![\w.~/-])(?:[\w.@+-]+/){2,}[\w.@+:–-]*")
# A file name, alone or after one folder ("scripts/bus-demux.py:5350–5352").
_SPOKEN_FILE = re.compile(
    r"(?<![\w.~/-])(?:[\w.@+-]+/)?[\w-]+(?:\.[\w-]+)*?\.(?:" + "|".join(SPOKEN_FILE_SUFFIXES)
    + r")(?::\d+(?:[–-]\d+)?)?(?![\w/])")
_SPOKEN_FRACTION = re.compile(r"(?<![\w./])(\d+)/(\d+)(?![\w/])")
_SPOKEN_NAME_CHANNEL = re.compile(r"(?<![\w./])([^\W\d_][\w-]*)/(\d)(?![\w/])")
_SPOKEN_SHORT_PATH = re.compile(r"(?<![\w./~-])([\w.@+-]+)/([\w.@+-]+)(?![\w/])")
# A commit, blob or lease id: 7 to 64 hex characters with a digit and a letter,
# optionally cut short with an ellipsis.
_SPOKEN_HASH = re.compile(
    r"(?<![\w-])(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,64}(?:…|\.\.\.)?(?![\w-])")
_SPOKEN_UTC_CLOCK = re.compile(r"(?<![\w:.])(\d{1,2}):(\d{2})(?::\d{2})?Z(?!\w)")
_SPOKEN_SECONDS = re.compile(r"(?<![\w:.])(\d{1,2}):(\d{2}):\d{2}(?![\w:])")
_SPOKEN_RANGE = re.compile(r"(?<=\d)\s*[–—]\s*(?=\d)")
_SPOKEN_ARROW = re.compile(r"\s*(?:→|->|=>)\s*")
_SPOKEN_FLAG = re.compile(r"(?<![\w-])--(?=[A-Za-z])")
_SPOKEN_INNER_UNDERSCORE = re.compile(r"(?<=[^\W_])_+(?=[^\W_])")
_SPOKEN_EDGE_UNDERSCORE = re.compile(r"(?<![^\W_])_+|_+(?![^\W_])")
_SPOKEN_ANGLE_NAME = re.compile(r"<([\w-]+)>")


def _spoken_name(path: str) -> str:
    """The last name of a path or file as words: no folders, extension, line or separators.

    Long numbers inside the name (dates such as 20261025) are dropped; a
    listener cannot use them and they take several seconds to say.
    """
    parts = [part for part in path.split("/") if part not in ("", "~", ".", "..")]
    name = re.sub(r":\d+(?:[–-]\d+)?$", "", parts[-1] if parts else "")
    stem, dot, suffix = name.rpartition(".")
    if dot and stem and suffix.lower() in SPOKEN_FILE_SUFFIXES:
        name = stem
    words = [word for word in re.split(r"[-_.:\s]+", name)
             if word and not (word.isdigit() and len(word) >= 5)]
    return " ".join(words)


def _spoken_path(match: re.Match[str]) -> str:
    text = match.group(0)
    tail = text[-1] if text[-1] in ".:" else ""
    return _spoken_name(text.rstrip(".:")) + tail


def spoken_text(
    text: str,
    language: str = DEFAULT_TTS_LANGUAGE,
    *,
    now: datetime.datetime | None = None,
    zone: datetime.tzinfo | None = None,
) -> str:
    """The words a voice should say for `text`, which stays as written everywhere else.

    A message header ("hania → as:") becomes the author's name; arrows,
    fractions ("2/4"), bus names ("basia/2") and ranges become words; a path
    or file becomes its last name; commit and lease hashes, build suffixes,
    flag dashes, underscores, backticks and list marks are dropped; a UTC
    clock ("11:53:17Z") becomes the local time (`zone`, default the system's)
    without seconds. A line break becomes a sentence end. A text the rules do
    not change, or one with nothing left to say, is returned as written.
    """
    words = SPOKEN_WORDS.get(language, SPOKEN_WORDS[DEFAULT_TTS_LANGUAGE])
    lines = []
    for line in text.splitlines():
        if line.lstrip().startswith("```"):
            continue
        line = _SPOKEN_LIST_MARK.sub("", line).strip()
        if line:
            lines.append(line)
    # A line break is a pause: every line but the last ends as a sentence.
    spoken = " ".join(line if index == len(lines) - 1 or line[-1] in ".!?…:;," else line + "."
                      for index, line in enumerate(lines))
    spoken = _SPOKEN_HEADER.sub(
        lambda match: match.group("name")[:1].upper() + match.group("name")[1:] + ": ", spoken)
    spoken = _SPOKEN_URL.sub("", spoken)
    spoken = _SPOKEN_BUILD_SUFFIX.sub(r"\1", spoken)
    spoken = _SPOKEN_ROOTED_PATH.sub(_spoken_path, spoken)
    spoken = _SPOKEN_LONG_PATH.sub(_spoken_path, spoken)
    spoken = _SPOKEN_FILE.sub(lambda match: _spoken_name(match.group(0)), spoken)
    spoken = _SPOKEN_FRACTION.sub(rf"\1 {words['of']} \2", spoken)
    spoken = _SPOKEN_NAME_CHANNEL.sub(rf"\1, {words['channel']} \2", spoken)
    spoken = _SPOKEN_SHORT_PATH.sub(r"\1 \2", spoken)
    spoken = _SPOKEN_HASH.sub("", spoken)
    moment = (now or datetime.datetime.now(datetime.timezone.utc)).astimezone(datetime.timezone.utc)

    def local_clock(match: re.Match[str]) -> str:
        hour, minute = int(match.group(1)), int(match.group(2))
        if hour > 23 or minute > 59:
            return match.group(0)
        local = moment.replace(hour=hour, minute=minute, second=0, microsecond=0).astimezone(zone)
        return f"{local.hour}:{local.minute:02d}"

    spoken = _SPOKEN_UTC_CLOCK.sub(local_clock, spoken)
    spoken = _SPOKEN_SECONDS.sub(r"\1:\2", spoken)
    spoken = _SPOKEN_RANGE.sub(f" {words['range']} ", spoken)
    spoken = _SPOKEN_ARROW.sub(f" {words['arrow']} ", spoken)
    spoken = _SPOKEN_FLAG.sub("", spoken)
    spoken = _SPOKEN_INNER_UNDERSCORE.sub(" ", spoken)
    spoken = _SPOKEN_EDGE_UNDERSCORE.sub("", spoken)
    spoken = _SPOKEN_ANGLE_NAME.sub(r"\1", spoken)
    spoken = spoken.replace("`", "").replace("*", "")
    spoken = spoken.replace("∪", f" {words['union']} ").replace("≈", f" {words['approx']} ")
    spoken = re.sub(r"§\s*", f"{words['section']} ", spoken)
    # What the removals leave behind: empty brackets, stacked punctuation and
    # spaces before a mark.
    spoken = re.sub(r"\([\s,;:]*\)", "", spoken)
    spoken = re.sub(r"\(\s*[,;]\s*", "(", spoken)
    spoken = re.sub(r"\s*[,;]\s*\)", ")", spoken)
    spoken = re.sub(r"[ \t]{2,}", " ", spoken)
    spoken = re.sub(r"\s+([,.;:!?…)”\]])", r"\1", spoken)
    spoken = re.sub(r"([(„“\[])\s+", r"\1", spoken)
    spoken = re.sub(r",(?:\s*,)+", ",", spoken)
    spoken = re.sub(r"[,;:]\s*([.!?…])", r"\1", spoken)
    spoken = re.sub(r"^[\s,;:.]+", "", spoken).strip()
    # Nothing to say for listening, or nothing but spacing changed: the text
    # goes as written, so a plain sentence keeps its cached recording.
    if not any(character.isalpha() for character in spoken) or spoken.split() == text.split():
        return text
    return spoken


def _speak_xai(
    text: str,
    voice: str,
    speed: float,
    *,
    playback_root: Path | None = None,
    bus: Path | None = None,
    control: ReplyPlaybackControl | None = None,
) -> tuple[bool, str | None, str | None]:
    """Same TTS lane as the app (api.x.ai/v1/tts, PCM s16le 24 kHz), played via afplay."""
    import urllib.request

    language = tts_language()

    def synthesize(chunk: str = text, on_pcm: Any = None) -> tuple[bytes | None, str | None, str | None]:
        try:
            key = _xai_speech_key()
        except SpeechCredentialError as error:
            return None, f"xAI credential unavailable ({error.reason})", error.reason
        if not key:
            return (
                None,
                "no xAI credential (run: grok login, or Keychain LLM_XAI_API_KEY)",
                "credential_missing",
            )
        body = json.dumps(
            {
                "text": chunk,
                "voice_id": voice,
                "language": language,
                "output_format": {"codec": "pcm", "sample_rate": 24000},
                "speed": speed,
            }
        ).encode("utf-8")
        # The URL stays literal where the Request is built. Headers ride on the
        # Request: opener.addheaders lose to the default Content-Type that
        # do_request_ installs first for any request with data, and the API
        # rejects a JSON body labelled x-www-form-urlencoded (415).
        request = urllib.request.Request(
            "https://api.x.ai/v1/tts",
            data=body,
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"},
        )
        return _tts_exchange(request, on_pcm) if on_pcm is not None else _tts_exchange(request)

    # The cache key carries the language, so recordings made with `auto` are
    # never served for a request in `pl`.
    fields = {"provider": "xai", "voice": voice, "speed": float(speed), "language": language, "text": text}
    if len(text) >= 40:
        stream = SpeechPCMStream(speech_sentence_chunks(text), lambda chunk, emit_pcm: _cached_speech(
            playback_root, {**fields, "text": chunk}, lambda: synthesize(chunk, emit_pcm),
            reply_id=_control_reply_id(control), cancelled=stream.cancelled.is_set),
            stopped=control.stopped if control else None)
        return _play_pcm_24k(stream, playback_root=playback_root, bus=bus, control=control)
    speech = _cached_speech(playback_root, fields, synthesize, reply_id=_control_reply_id(control))
    return _speak_pcm(*speech, playback_root=playback_root, bus=bus, control=control)


def _speak_pcm(
    pcm: bytes | None,
    error: str | None,
    reason: str | None,
    *,
    playback_root: Path | None = None,
    bus: Path | None = None,
    control: ReplyPlaybackControl | None = None,
) -> tuple[bool, str | None, str | None]:
    if pcm is None:
        return False, error, reason
    return _play_pcm_24k(pcm, playback_root=playback_root, bus=bus, control=control)


def _acquire_playback_lock(descriptor: int, control: ReplyPlaybackControl | None = None) -> bool:
    """Bound the wait with a monotonic clock; the kernel owns exclusivity."""
    deadline = time.monotonic() + PLAYBACK_WAIT_SECONDS
    while True:
        if control is not None and control.stopped():
            return False
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return False
            time.sleep(min(0.05, remaining))


def _lifecycle_checkpoint(bus: Path, root: Path) -> Path:
    # Playback's existing flock serializes cursor writers. This stores only
    # derived parser progress; every admission still reads the canonical buses.
    key = str(bus.expanduser().resolve(strict=False)).encode("utf-8")
    return root / "runtime" / f"lifecycle-{hashlib.sha256(key).hexdigest()}.json"


def _load_lifecycle_cursor(bus: Path, root: Path, deadline: float) -> dict[str, Any]:
    import stat

    path = _lifecycle_checkpoint(bus, root)
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(descriptor, "rb") as handle:
            metadata = os.fstat(handle.fileno())
            if (
                not stat.S_ISREG(metadata.st_mode)
                or metadata.st_uid != os.getuid()
                or metadata.st_mode & 0o077
                or metadata.st_size > 1024 * 1024
                or time.monotonic() >= deadline
            ):
                return {}
            payload = json.loads(handle.read(1024 * 1024 + 1))
        canonical = str(bus.expanduser().resolve(strict=False))
        if (
            time.monotonic() >= deadline
            or not isinstance(payload, dict)
            or payload.get("schema") != "codescribe.lifecycle-cursor.v1"
            or payload.get("bus") != canonical
            or payload.get("sealed_is_idle") is not False
            or not isinstance(payload.get("sources"), dict)
        ):
            return {}
        cursor: dict[str, Any] = {"channel_buses": {}}
        for source, saved in payload["sources"].items():
            if time.monotonic() >= deadline:
                return {}
            if not isinstance(source, str) or not Path(source).is_absolute():
                return {}
            if not isinstance(saved, dict) or set(saved) != {
                "identity", "offset", "size", "mtime_ns", "head", "edge",
                "caught_up", "open_cli", "live_app", "open_channels",
            }:
                return {}
            identity = saved.get("identity")
            if (
                not isinstance(identity, list)
                or len(identity) != 4
                or any(type(value) is not int or value < 0 for value in identity[:2])
                or identity[2] is not False
                or (
                    identity[3] is not None
                    and (
                        type(identity[3]) not in (int, float)
                        or not 0 <= identity[3] < float("inf")
                    )
                )
                or any(
                    type(saved.get(key)) is not int or saved[key] < 0
                    for key in ("offset", "size", "mtime_ns")
                )
                or saved["offset"] > saved["size"]
                or any(
                    not isinstance(saved.get(key), str)
                    or re.fullmatch(r"[0-9a-f]{64}", saved[key]) is None
                    for key in ("head", "edge")
                )
                or type(saved.get("caught_up")) is not bool
                or not isinstance(saved.get("open_cli"), dict)
                or not isinstance(saved.get("open_channels"), dict)
            ):
                return {}
            live_app = saved.get("live_app")
            if live_app is not None and (not isinstance(live_app, str) or not live_app):
                return {}
            if any(
                not isinstance(sid, str) or not sid
                or (activity is not None and not isinstance(activity, str))
                for sid, activity in saved["open_cli"].items()
            ):
                return {}
            channels = saved["open_channels"]
            if any(
                not isinstance(sid, str) or not sid
                or not isinstance(value, list) or len(value) != 2
                or not isinstance(value[0], str) or not value[0]
                or (value[1] is not None and not isinstance(value[1], str))
                for sid, value in channels.items()
            ):
                return {}
            state = dict(saved)
            state["identity"] = tuple(identity)
            state["open_channels"] = {sid: tuple(value) for sid, value in channels.items()}
            if source == canonical:
                cursor.update(state)
            else:
                cursor["channel_buses"][Path(source)] = state
        return cursor
    except (OSError, ValueError, TypeError):
        # Invalid storage grants nothing: rebuild from the canonical history.
        return {}


def _save_lifecycle_cursor(bus: Path, root: Path, cursor: dict[str, Any]) -> None:
    canonical = str(bus.expanduser().resolve(strict=False))
    sources = {
        str(source): state
        for source, state in cursor.get("channel_buses", {}).items()
        if state.get("identity") is not None
    }
    if cursor.get("identity") is not None:
        sources[canonical] = {
            key: value for key, value in cursor.items() if key != "channel_buses"
        }
    try:
        atomic_json(_lifecycle_checkpoint(bus, root), {
            "schema": "codescribe.lifecycle-cursor.v1",
            "bus": canonical,
            "sealed_is_idle": False,
            "sources": sources,
        })
    except OSError:
        # The current parser verdict is independent of checkpoint availability.
        # A later process must replay when progress could not be persisted.
        pass


def _lifecycle_offsets(cursor: dict[str, Any]) -> tuple[Any, dict[Any, Any]]:
    return (cursor.get("offset"), {
        source: state.get("offset")
        for source, state in cursor.get("channel_buses", {}).items()
    })


def _lifecycle_cursor_caught_up(cursor: dict[str, Any]) -> bool:
    """True only when every retained source was read to its own end.

    A prefix can show an open start that a later row ends. That prefix is
    not evidence of a live take.
    """
    if cursor.get("caught_up") is not True:
        return False
    return all(
        state.get("caught_up") is True
        for state in cursor.get("channel_buses", {}).values()
    )


def _save_lifecycle_cursor_unless_locked(
    lock: int, bus: Path, root: Path, cursor: dict[str, Any],
) -> None:
    """Write the checkpoint only when playback.lock is free. Never wait."""
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return
    try:
        _save_lifecycle_cursor(bus, root, cursor)
    finally:
        fcntl.flock(lock, fcntl.LOCK_UN)


def installation_idle_with_checkpoint(bus: Path, *, bridge_root: Path) -> bool:
    """Reuse the existing lifecycle observer until the deadline.

    A loaded cursor is read in bounded passes. The check returns as soon as
    a pass is idle, as soon as every source has been read and still holds a
    take, or when the deadline passes. Progress is stored only when
    playback.lock can be taken without waiting, and that lock is never held
    across a scan. An empty checkpoint keeps the single uncached probe.
    """
    deadline = time.monotonic() + TAKE_WAIT_SECONDS
    cursor = _load_lifecycle_cursor(bus, bridge_root, deadline)
    if not cursor:
        return installation_idle(bus, bridge_root=bridge_root)
    runtime = bridge_root / "runtime"
    runtime.mkdir(parents=True, exist_ok=True)
    # Same inode as playback. Never unlink it: waiters share this file.
    lock = os.open(runtime / "playback.lock", os.O_RDWR | os.O_CREAT, 0o600)
    try:
        while time.monotonic() < deadline:
            previous = _lifecycle_offsets(cursor)
            previous_state = copy.deepcopy(cursor)
            idle = installation_idle(
                bus, sealed_is_idle=False, cursor=cursor, bridge_root=bridge_root,
                deadline=deadline,
            )
            if cursor != previous_state:
                _save_lifecycle_cursor_unless_locked(lock, bus, bridge_root, cursor)
            if idle:
                return True
            if _lifecycle_cursor_caught_up(cursor) and _cursor_holds_take(
                cursor, lambda channel, session: False,
            ):
                return False
            if _lifecycle_offsets(cursor) == previous:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                time.sleep(min(PLAYBACK_POLL_SECONDS, remaining))
        return False
    finally:
        os.close(lock)


def _pid_alive(pid: Any) -> bool:
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except PermissionError:
        return True
    except OSError:
        return False
    return True


def channel_speech_now(runtime: Path, channel: str, session_id: str) -> dict[str, Any] | None:
    """The app's speech phase for this open channel session, or None.

    A missing, foreign, malformed or orphaned file proves nothing: the open
    channel then holds playback exactly as before this file existed.
    """
    if not channel.isdigit():
        return None
    try:
        raw = (runtime / f"channel-speech-{channel}.json").read_bytes()[:4097]
        if len(raw) > 4096:
            return None
        row = json.loads(raw)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    if (
        not isinstance(row, dict)
        or row.get("schema") != CHANNEL_SPEECH_NOW_SCHEMA
        or row.get("session_id") != session_id
        or row.get("phase") not in ("fresh", "speaking", "quiet", "unmeasured")
        or not isinstance(row.get("since_ms"), int)
        or not _pid_alive(row.get("pid"))
    ):
        return None
    return row


def reply_channels(root: Path, control: ReplyPlaybackControl | None) -> frozenset[str]:
    """The channels bound to the agent whose reply is about to play.

    An unknown speaker, or an unreadable binding file, owns no channel.
    """
    if control is None:
        return frozenset()
    state = read_json(root / AUDIENCE_BINDING_FILENAME)
    bindings = state.get("bindings") if state and state.get("schema") == AUDIENCE_BINDING_SCHEMA else None
    if not isinstance(bindings, dict):
        return frozenset()
    provider = control.reply["provider"]
    session = control.reply["provider_session_id"]
    return frozenset(
        channel for channel, binding in bindings.items()
        if isinstance(binding, dict)
        and binding.get("provider") == provider
        and binding.get("provider_session_id") == session
    )


def channel_quiet_for_playback(
    runtime: Path, root: Path, control: ReplyPlaybackControl | None
) -> Callable[[str, str], bool]:
    """An open channel admits a reply after measured quiet.

    ``fresh`` is a session whose voice detector has reported no speech since
    it opened (e.g. one opened to answer a reply); ``unmeasured`` is a broken
    edge chain and never counts as quiet. ``quiet`` follows speech inside the
    take and admits only the agent that channel addresses: a pause in a
    message to one agent is not room for another (Founder, 2026-10-23,
    UI-86: an agent on another channel started playing its own voice reply).
    """
    def released(channel: str, session_id: str) -> bool:
        row = channel_speech_now(runtime, channel, session_id)
        if row is None or row["phase"] not in ("fresh", "quiet"):
            return False
        if row["phase"] == "quiet" and channel not in reply_channels(root, control):
            return False
        # The channel heard nothing while the previous reply played, so quiet
        # is measured again from that reply's end.
        quiet_from = max(row["since_ms"], _last_playback_end_ms(runtime))
        return time.time() * 1000 - quiet_from >= PLAYBACK_QUIET_SECONDS * 1000
    return released


def _open_channels(cursor: dict[str, Any]) -> set[str]:
    states = [cursor, *cursor.get("channel_buses", {}).values()]
    return {
        channel
        for state in states
        for channel, _ in state.get("open_channels", {}).values()
    }


def channel_keeps_playback(runtime: Path, playing_into: set[str]) -> Callable[[str, str], bool]:
    """During a reply only a human take stops it.

    Our own voice cannot open speech in the app (its channel feed is dropped
    while the reply plays), so a channel that was open when the reply started
    may seal under it. A channel opened during the reply is a Fn
    press, and measured speech on any channel is a person: both stop it.
    """
    def kept(channel: str, session_id: str) -> bool:
        if channel not in playing_into:
            return False
        row = channel_speech_now(runtime, channel, session_id)
        return row is None or row["phase"] != "speaking"
    return kept


def _cursor_holds_take(cursor: dict[str, Any], channel_released: Callable[[str, str], bool]) -> bool:
    """Whether the scanned rows themselves show a take.

    ``installation_idle`` also refuses when a bus grew between its read and
    its verification pass; that is an unfinished scan, not a person.
    """
    now = time.time()
    for state in (cursor, *cursor.get("channel_buses", {}).values()):
        if state.get("live_app") is not None:
            return True
        if any(not _cli_session_abandoned(at, now) for at in state.get("open_cli", {}).values()):
            return True
        for session_id, (channel, activity) in state.get("open_channels", {}).items():
            if not _cli_session_abandoned(activity, now) and not channel_released(channel, session_id):
                return True
    return False


def _announce_playback(runtime: Path, seconds: float) -> Path:
    marker = runtime / PLAYBACK_NOW_FILENAME
    atomic_json(marker, {
        "schema": PLAYBACK_NOW_SCHEMA,
        "pid": os.getpid(),
        "until_ms": int((time.time() + seconds + PLAYBACK_NOW_SLACK_SECONDS) * 1000),
    })
    return marker


def _withdraw_playback(marker: Path) -> None:
    """End the announcement; its end stays as the start of measured quiet."""
    try:
        row = json.loads(marker.read_bytes()[:4096])
        if isinstance(row, dict) and row.get("pid") == os.getpid():
            atomic_json(marker, {**row, "until_ms": int(time.time() * 1000), "ended": True})
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        pass


def _last_playback_end_ms(runtime: Path) -> int:
    try:
        row = json.loads((runtime / PLAYBACK_NOW_FILENAME).read_bytes()[:4096])
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return 0
    if not isinstance(row, dict) or row.get("schema") != PLAYBACK_NOW_SCHEMA:
        return 0
    until = row.get("until_ms")
    return until if isinstance(until, int) and not isinstance(until, bool) else 0


def _wait_for_take_end(
    bus: Path, cursor: dict[str, Any], *, bridge_root: Path | None = None,
    control: ReplyPlaybackControl | None = None,
    channel_released: Callable[[str, str], bool] | None = None,
    checkpoint_lock: int | None = None,
) -> bool:
    """Read until idle, the deadline, or a stop.

    Save changed parser state, including same-offset identity or hash changes.
    A descriptor is the caller's already-open playback.lock: after a changed pass,
    try a non-blocking exclusive lock, save, and release it at once. A busy
    lock skips that save. The lock is never waited on and never held during
    a scan. Last writer wins; a stored offset is not compared or adopted.
    """
    deadline = time.monotonic() + TAKE_WAIT_SECONDS
    root = bridge_root if bridge_root is not None else bridge_home()
    if not cursor:
        cursor.update(_load_lifecycle_cursor(bus, root, deadline))
    while time.monotonic() < deadline:
        if control is not None and control.stopped():
            return False
        previous = _lifecycle_offsets(cursor)
        previous_state = copy.deepcopy(cursor)
        idle = installation_idle(
            bus, sealed_is_idle=False, cursor=cursor, bridge_root=root,
            deadline=deadline, channel_released=channel_released,
        )
        current = _lifecycle_offsets(cursor)
        if checkpoint_lock is None:
            if cursor != previous_state or idle:
                _save_lifecycle_cursor(bus, root, cursor)
        elif cursor != previous_state:
            _save_lifecycle_cursor_unless_locked(checkpoint_lock, bus, root, cursor)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return False
        if idle:
            return True
        # Continue a cold scan without adding a poll delay to each slice.
        # A live take or a stalled malformed row uses the normal poll cadence.
        if current != previous:
            continue
        time.sleep(min(PLAYBACK_POLL_SECONDS, remaining))
    return False


def _playback_finished(player: Any, streaming: bool, stream_finished: bool) -> bool:
    """True once the player has exited, so every queued sample was heard.

    A stream counts only after its last chunk arrived; the player's own poll
    decides, never the elapsed PCM duration.
    """
    if player is None or (streaming and not stream_finished):
        return False
    return player.poll() is not None


def _stop_playback(player: Any) -> None:
    import subprocess

    if player is None:
        return
    player.terminate()
    try:
        player.wait(timeout=2)
    except subprocess.TimeoutExpired:
        player.kill()
        player.wait()


def _play_pcm_24k(
    pcm: bytes | SpeechPCMStream,
    *,
    playback_root: Path | None = None,
    bus: Path | None = None,
    control: ReplyPlaybackControl | None = None,
) -> tuple[bool, str | None, str | None]:
    """Prepare WAV independently, then serialize only playback across agents."""
    import subprocess
    import tempfile
    import wave

    wav_path = None
    lock_descriptor = None
    player = None
    feeder = None
    marker = None
    streaming = isinstance(pcm, SpeechPCMStream)
    stream_finished = False
    synthesis_join = None
    marker_renewed = 0.0
    try:
        if not streaming:
            with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as handle:
                wav_path = handle.name
                with wave.open(handle, "wb") as sink:
                    sink.setnchannels(1)
                    sink.setsampwidth(2)
                    sink.setframerate(24000)
                    sink.writeframes(pcm)
        root = playback_root if playback_root is not None else bridge_home()
        runtime = root / "runtime"
        runtime.mkdir(parents=True, exist_ok=True)
        # Never unlink this file: all current and waiting processes must share
        # the same inode even when the runtime payload is replaced.
        lock_descriptor = os.open(
            runtime / "playback.lock", os.O_RDWR | os.O_CREAT, 0o600
        )
        speech_bus = bus if bus is not None else bus_path()
        cursor: dict[str, Any] = {}
        released = channel_quiet_for_playback(runtime, root, control)
        # A waiting reply saves how far it read when playback.lock is free,
        # then releases that lock before the next scan. A holder of the lock
        # keeps the checkpoint. The reply plays only after a pass that read
        # every source to its end.
        admission_deadline = time.monotonic() + TAKE_WAIT_SECONDS + PLAYBACK_WAIT_SECONDS
        while True:
            if time.monotonic() >= admission_deadline or not _wait_for_take_end(
                speech_bus, cursor, bridge_root=root, control=control,
                channel_released=released, checkpoint_lock=lock_descriptor,
            ):
                if control is not None and control.stopped():
                    return False, "playback stopped", "stopped"
                # The deadline can cut the last pass mid-read. One bounded read
                # to the end lets the reason say what the rows show, not how far
                # that pass got: under load a live take came back as
                # history_unread (2 of 60 parallel runs on dragon, 2026-11-03).
                if not _lifecycle_cursor_caught_up(cursor):
                    installation_idle(
                        speech_bus, sealed_is_idle=False, cursor=cursor, bridge_root=root,
                        deadline=time.monotonic() + PLAYBACK_SCAN_SECONDS,
                        channel_released=released,
                    )
                # An open start in a partly read prefix is not a live take.
                if _lifecycle_cursor_caught_up(cursor) and _cursor_holds_take(cursor, released):
                    return False, "live take wait timed out", "take_live"
                return False, "lifecycle history unread", "history_unread"
            if not _acquire_playback_lock(lock_descriptor, control):
                return (False, "playback stopped", "stopped") if control and control.stopped() else (False, "playback wait timed out", "playback_busy")
            # Revalidate after lock contention; a new take or a changed binding
            # sends this reply back to eligibility without blocking another one.
            idle = installation_idle(
                speech_bus, sealed_is_idle=False, cursor=cursor, bridge_root=root,
                deadline=time.monotonic() + PLAYBACK_SCAN_SECONDS,
                channel_released=released,
            )
            _save_lifecycle_cursor(speech_bus, root, cursor)
            if idle:
                break
            fcntl.flock(lock_descriptor, fcntl.LOCK_UN)
        if control is not None and control.stopped():
            return False, "playback stopped", "stopped"
        kept = channel_keeps_playback(runtime, _open_channels(cursor))
        # Announced before the first sample: the app drops the channel feed
        # from now on, and the pid lets it ignore a marker this process left.
        if streaming:
            pcm.start()
        else:
            if control is not None:
                control.publish("playing")
            marker = _announce_playback(runtime, len(pcm) / 48000)
            player = subprocess.Popen(
                ["afplay", wav_path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            )
        incomplete_scans = 0
        last_saved_cursor = copy.deepcopy(cursor)
        while True:
            if control is not None and control.stopped():
                if feeder is not None:
                    feeder.close()
                else:
                    _stop_playback(player)
                return False, "playback stopped", "stopped"
            scan_deadline = time.monotonic() + PLAYBACK_SCAN_SECONDS
            idle = installation_idle(
                speech_bus, sealed_is_idle=False, cursor=cursor, bridge_root=root,
                deadline=scan_deadline, channel_released=kept,
            )
            refuse = False
            if idle:
                incomplete_scans = 0
            elif time.monotonic() < scan_deadline and _cursor_holds_take(cursor, kept):
                # The scan finished inside its budget and found a live take.
                refuse = True
            else:
                # A loaded machine or a bus that grew mid-scan, not a take:
                # the retained cursor resumes next tick. Only a run of
                # unfinished scans stops the voice.
                incomplete_scans += 1
                refuse = incomplete_scans >= PLAYBACK_INCOMPLETE_SCANS_LIMIT
            if feeder is not None:
                stream_finished = feeder.input_finished.is_set()
            if refuse and not _playback_finished(player, streaming, stream_finished):
                if feeder is not None:
                    feeder.close()
                else:
                    _stop_playback(player)
                return False, "take started during playback", "take_started"
            # Stop on an observed take before any checkpoint filesystem write.
            # A refused prefix can be replayed by the next admission scan.
            if cursor != last_saved_cursor or refuse:
                _save_lifecycle_cursor(speech_bus, root, cursor)
                last_saved_cursor = copy.deepcopy(cursor)
            # A player that ended before the refusal played every sample: a take
            # that starts after the last sample cannot unsay the reply, so the
            # result below reports what the player did (Founder, 2026-10-23).
            if streaming and feeder is None:
                event = pcm.poll_audio()
                if event is not None:
                    kind, value = event
                    if kind == "pcm":
                        player = PCMStreamPlayer()
                        if control is not None:
                            control.publish("playing")
                        marker = _announce_playback(runtime, 10)
                        marker_renewed = time.monotonic()
                        feeder = _PCMStreamFeed(pcm, player, value)
                        feeder.start()
                    else:
                        if not value[0]:
                            return value
                        return False, "empty PCM response", "invalid_audio"
            if feeder is not None and feeder.finished.is_set():
                if feeder.result is None:
                    return False, "PCM feed ended without a result", "playback_failed"
                if not feeder.result[0]:
                    return feeder.result
            if streaming and marker is not None and time.monotonic() - marker_renewed >= 5:
                marker = _announce_playback(runtime, 10)
                marker_renewed = time.monotonic()
            result = player.poll() if player is not None else None
            if result is not None:
                if result != 0:
                    return False, "audio player failed", "playback_failed"
                if feeder is None or feeder.finished.is_set():
                    break
            # This loop owns cancellation and lifecycle only. PCM replenishment
            # continues on the feeder even while a scan/checkpoint is slow.
            time.sleep(min(PLAYBACK_POLL_SECONDS, 0.02) if streaming else PLAYBACK_POLL_SECONDS)
    except OSError as error:
        return False, f"playback failed ({error.__class__.__name__})", "playback_failed"
    finally:
        try:
            if feeder is not None:
                feeder.close()
            elif player is not None and player.poll() is None:
                _stop_playback(player)
        finally:
            try:
                if streaming:
                    synthesis_join = pcm.close()
                    if control is not None:
                        control.synthesis_join = synthesis_join
            finally:
                # Native playback is disposed and the feeder joined before
                # handing off. A cancelled producer may remain NOT_JOINED;
                # it has no playback authority and its queue has no consumer.
                if marker is not None:
                    _withdraw_playback(marker)
                if lock_descriptor is not None:
                    os.close(lock_descriptor)
                if wav_path:
                    try:
                        os.unlink(wav_path)
                    except OSError:
                        pass
    if streaming and synthesis_join != "JOINED":
        return False, "synthesis cleanup pending (producer not joined)", "playback_failed"
    return True, None, None


def _speak_openai(
    text: str,
    voice: str,
    speed: float,
    *,
    playback_root: Path | None = None,
    bus: Path | None = None,
    control: ReplyPlaybackControl | None = None,
) -> tuple[bool, str | None, str | None]:
    """Same TTS lane as the app (api.openai.com/v1/audio/speech, PCM s16le 24 kHz)."""
    import urllib.request

    model = (
        os.environ.get("SPEECH_TTS_MODEL_OPENAI", "").strip()
        or "gpt-4o-mini-tts-2025-12-15"
    )

    def synthesize(chunk: str = text, on_pcm: Any = None) -> tuple[bytes | None, str | None, str | None]:
        key = _openai_speech_key()
        if not key:
            return (
                None,
                "no OpenAI credential (add Keychain item LLM_OPENAI_API_KEY or export it)",
                "credential_missing",
            )
        body = json.dumps(
            {
                "model": model,
                "input": chunk,
                "voice": voice,
                "response_format": "pcm",
                "speed": speed,
            }
        ).encode("utf-8")
        request = urllib.request.Request(
            "https://api.openai.com/v1/audio/speech",
            data=body,
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"},
        )
        return _tts_exchange(request, on_pcm) if on_pcm is not None else _tts_exchange(request)

    fields = {"provider": "openai", "model": model, "voice": voice, "speed": float(speed),
              "language": None, "text": text}
    if len(text) >= 40:
        stream = SpeechPCMStream(speech_sentence_chunks(text), lambda chunk, emit_pcm: _cached_speech(
            playback_root, {**fields, "text": chunk}, lambda: synthesize(chunk, emit_pcm),
            reply_id=_control_reply_id(control), cancelled=stream.cancelled.is_set),
            stopped=control.stopped if control else None)
        return _play_pcm_24k(stream, playback_root=playback_root, bus=bus, control=control)
    speech = _cached_speech(playback_root, fields, synthesize, reply_id=_control_reply_id(control))
    return _speak_pcm(*speech, playback_root=playback_root, bus=bus, control=control)


# =============================================================================
# § 12. Reply publication and spoken replies
# =============================================================================


def lease_name(root: Path, provider: str, session: str) -> str | None:
    """The name a provider session's lease already carries, if any."""
    lease_id = lease_identifier(provider, session)
    state = read_json(root / "leases" / f"{lease_id}.json")
    if (
        not state
        or state.get("schema") != LEASE_SCHEMA
        or state.get("provider") != provider_token(provider)
        or state.get("provider_session_id") != session
    ):
        return None
    name = state.get("name")
    return name if isinstance(name, str) and name else None


def read_reply_json(path: Path, limit: int = 16 << 20) -> dict[str, Any]:
    """Bounded private receipt reads; never deserialize the live journal here."""
    with path.open("rb") as handle:
        raw = handle.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("oversized reply receipt")
    value = json.loads(raw)
    if not isinstance(value, dict):
        raise ValueError("invalid reply receipt")
    return value


def reply_publisher_command(root: Path) -> str:
    """Find the existing Rust command without depending on a GUI shell's PATH."""
    import shutil

    runtime = root / "runtime"
    bundled = runtime / "bin" / "codescribe"
    manifest_path = runtime / "manifest.json"
    bundle_present = any(path.exists() or path.is_symlink() for path in (bundled, manifest_path))
    if bundle_present and (not bundled.is_file() or not manifest_path.is_file() or manifest_path.is_symlink()):
        raise ValueError("bundled canonical publisher or manifest is missing or invalid")
    if bundled.is_file() and manifest_path.is_file():
        manifest = read_reply_json(manifest_path, 4 << 20)
        entries = manifest.get("files", [])
        entry = next((item for item in entries if isinstance(item, dict)
                      and item.get("path") == "bin/codescribe"), None) if isinstance(entries, list) else None
        if manifest.get("schema") == "codescribe.agent-bridge.bundle.v1" and entry:
            metadata = bundled.stat()
            size = entry.get("bytes")
            if (type(size) is not int or not 0 < size <= 256 << 20
                    or metadata.st_size != size or bundled.is_symlink()
                    or not os.access(bundled, os.X_OK)):
                raise ValueError("bundled canonical publisher ownership is invalid")
            digest = hashlib.sha256()
            with bundled.open("rb") as handle:
                remaining = size
                while remaining:
                    block = handle.read(min(1 << 20, remaining))
                    if not block:
                        raise ValueError("bundled canonical publisher is incomplete")
                    digest.update(block)
                    remaining -= len(block)
                if handle.read(1):
                    raise ValueError("bundled canonical publisher changed during verification")
            if digest.hexdigest() != entry.get("sha256"):
                raise ValueError("bundled canonical publisher digest does not match its manifest")
            return str(bundled.resolve(strict=True))
        raise ValueError("bundled canonical publisher manifest schema or entry is invalid")
    discovered = shutil.which("codescribe")
    if discovered:
        return discovered
    for candidate in (Path.home() / ".cargo" / "bin" / "codescribe",
                      Path.home() / ".local" / "bin" / "codescribe"):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    raise OSError("canonical codescribe bus publisher is unavailable")


def publish_reply_event(bus: Path, event: dict[str, Any], *, bridge_root: Path | None = None) -> dict[str, Any]:
    """The Rust generation/chunk/private append owner is the only bus writer."""
    import subprocess

    executable = reply_publisher_command(bridge_root if bridge_root is not None else bridge_home())
    try:
        result = subprocess.run(
            [executable, "bus", "append-event", "--bus", str(bus.resolve(strict=False))],
            input=json.dumps(event, ensure_ascii=False), capture_output=True,
            text=True, timeout=30, check=False,
        )
    except subprocess.TimeoutExpired as error:
        raise OSError("canonical bus publication timed out") from error
    if result.returncode != 0:
        # Keep the append owner's reason. This path publishes attachments as
        # well as replies; a speech-specific message hid the actual refusal.
        details = result.stderr.strip().splitlines()
        reason = details[-1][-2048:] if details else f"publisher exit {result.returncode}"
        raise OSError(f"canonical bus publication refused: {reason}")
    try:
        receipt = json.loads(result.stdout)
    except json.JSONDecodeError as error:
        raise ValueError("canonical bus publication has no receipt") from error
    if not isinstance(receipt, dict):
        raise ValueError("canonical bus publication has invalid receipt")
    return receipt


def reply_delivery_envelope(args: argparse.Namespace) -> tuple[Path, dict[str, Any] | None]:
    # The system speaker has no agent mailbox. Use the app's default bus (or
    # the explicit private bus), never a same-named agent lease's destination.
    if getattr(args, "system_reply", False):
        return args.bus.expanduser().resolve(strict=False), None
    lease_id = lease_identifier(args.provider, args.session)
    lease_path = args.bridge_home / "leases" / f"{lease_id}.json"
    state = read_reply_json(lease_path) if lease_path.exists() else {}
    if state and (state.get("schema") != LEASE_SCHEMA
                  or state.get("lease_id") != lease_id
                  or state.get("provider") != args.provider
                  or state.get("provider_session_id") != args.session):
        raise ValueError("reply lease does not belong to this provider session")
    if state and (not isinstance(state.get("bus"), str) or not state["bus"].strip()):
        raise ValueError("reply lease has an invalid bus path")
    pending = state.get("pending", [])
    if not isinstance(pending, list) or any(not isinstance(item, dict) for item in pending):
        raise ValueError("reply lease has an invalid pending mailbox")
    bus = (args.bus if args.bus_overridden or not state.get("bus")
           else Path(state["bus"])).expanduser().resolve(strict=False)
    if state and state.get("bus") != str(bus):
        raise ValueError("reply bus does not belong to this provider session")
    identity = args.reply_to
    if identity is None:
        return bus, None
    envelope = next((item for item in pending if item.get("delivery_id") == identity), None)
    if envelope is None:
        marker = args.bridge_home / "acknowledgments" / lease_id / f"{identity}.json"
        receipt = read_reply_json(marker) if marker.exists() else {}
        if (receipt.get("lease_id") != lease_id or receipt.get("delivery_id") != identity
                or receipt.get("provider") != args.provider
                or receipt.get("provider_session_id") != args.session
                or receipt.get("bus") != str(bus)):
            raise ValueError("reply delivery has no owned envelope")
        envelope = receipt.get("envelope")
    if (not isinstance(envelope, dict) or envelope.get("delivery_id") != identity
            or envelope.get("lease_id") != lease_id
            or envelope.get("provider") != args.provider
            or envelope.get("provider_session_id") != args.session
            or envelope.get("bus", state.get("bus")) != str(bus)):
        raise ValueError("reply delivery does not belong to this provider session and bus")
    frozen = envelope.get("recipients")
    if frozen is not None and (not isinstance(frozen, list)
            or any(not isinstance(owner, dict) for owner in frozen) or not any(
            owner.get("provider") == args.provider
            and owner.get("provider_session_id") == args.session
            and owner.get("lease_id") == lease_id and owner.get("bus") == str(bus)
            for owner in frozen)):
        raise ValueError("reply owner was not admitted for this channel utterance")
    return bus, envelope


def remember_published_reply(root: Path, bus: Path, reply: dict[str, Any],
                             receipt: dict[str, Any]) -> None:
    """Keep canonical byte coordinates for speech and text-only agent replies."""
    if (any(type(receipt.get(key)) is not int or receipt[key] < 0
            for key in ("stream_dev", "stream_inode", "offset", "length"))
            or not 0 < receipt["length"] <= REPLY_READ_LIMIT
            or not isinstance(receipt.get("stream_id"), str) or not receipt["stream_id"]):
        raise ValueError("canonical reply publication has invalid source coordinates")
    owner = {key: reply[key] for key in ("reply_id", "provider", "provider_session_id", "lease_id")}
    path = root / "runtime" / "reply-sources" / f"{reply['reply_id']}.json"
    previous = read_reply_json(path) if path.exists() else {}
    copies = []
    if previous:
        if (previous.get("schema") != REPLY_SOURCE_SCHEMA
                or any(previous.get(key) != value for key, value in owner.items())):
            raise ValueError("published reply source has a different owner")
        copies = previous.get("copies", [{"bus": previous.get("bus"), "source": previous.get("source")}])
        if not isinstance(copies, list) or any(not isinstance(copy, dict) for copy in copies):
            raise ValueError("published reply source has invalid copies")
    coordinates = {"bus": str(bus.resolve(strict=False)), "source": receipt}
    copies = [copy for copy in copies if copy.get("bus") != coordinates["bus"]]
    copies.append(coordinates)
    atomic_json(path, {"schema": REPLY_SOURCE_SCHEMA, **owner, **copies[0], "copies": copies})


def normalize_playable_reply(args: argparse.Namespace, identity: str,
                             event: dict[str, Any]) -> dict[str, Any] | None:
    """Only an agent author can supply playback identity; typed rows name recipients."""
    owner = {"provider": args.provider, "provider_session_id": args.session,
             "lease_id": lease_identifier(args.provider, args.session)}
    if event.get("schema") == AGENT_REPLY_SCHEMA and event.get("kind") == "agent_reply":
        if event.get("reply_id") != identity or any(event.get(key) != value for key, value in owner.items()):
            return None
        return event
    sender = event.get("sender")
    if (event.get("schema") != AGENT_USER_MESSAGE_SCHEMA or event.get("kind") != "agent_user_message"
            or event.get("message_id") != identity or event.get("source") == "typed"
            or not isinstance(sender, dict)
            or any(sender.get(key) != value for key, value in owner.items())
            or not isinstance(event.get("text"), str) or not event["text"].strip()):
        return None
    return {**event, "schema": AGENT_REPLY_SCHEMA, "kind": "agent_reply", "reply_id": identity,
            **owner, "name": sender.get("name") or event.get("name")}


def recover_published_reply_source(args: argparse.Namespace, identity: str) -> None:
    """Index an older agent row only in the explicitly selected verified bus."""
    if not args.bus_overridden:
        raise ValueError("historical reply playback requires an explicit bus")
    bus = args.bus.expanduser().resolve(strict=False)
    with GenerationFile(bus) as handle:
        manifest = read_reply_json(Path(str(bus) + ".generations.json"), 4 << 20)
        if (manifest.get("schema") != "codescribe.bus-generations.v1"
                or manifest.get("root") != str(bus)
                or not isinstance(manifest.get("stream_id"), str) or not manifest["stream_id"]
                or (handle.dev, handle.ino) != (manifest.get("stream_dev"), manifest.get("stream_inode"))):
            raise ValueError("historical reply has no verified stream identity")
        first = max(0, handle.size - (64 << 20))
        handle.seek(first)
        if first:
            handle.readline()
        decoder = ChunkDecoder()
        record_start = handle.tell()
        while handle.tell() < handle.size:
            offset = handle.tell()
            raw = handle.readline()
            if not raw.endswith(b"\n"):
                raise ValueError("historical reply journal has an incomplete record")
            row = json.loads(raw)
            if not isinstance(row, dict):
                raise ValueError("historical reply journal has an invalid record")
            # A bounded tail may begin inside a chunked publication. Only its
            # next complete record can be used as an exact source coordinate.
            if (not decoder.pending and row.get("schema") == "codescribe.bus-chunk.v1"
                    and (row.get("part") != 0 or row.get("length", 0) > REPLY_READ_LIMIT)):
                continue
            if not decoder.pending:
                record_start = offset
            event = decoder.feed(row)
            if event is None:
                continue
            reply = normalize_playable_reply(args, identity, event)
            if reply is None:
                continue
            receipt = {"stream_id": manifest["stream_id"], "stream_dev": handle.dev,
                       "stream_inode": handle.ino, "offset": record_start,
                       "length": handle.tell() - record_start}
            remember_published_reply(args.bridge_home, bus, reply, receipt)
            return
    raise ValueError("agent reply was not found in the selected bus history")


def load_published_reply(args: argparse.Namespace, identity: str) -> tuple[Path, dict[str, Any]]:
    path = args.bridge_home / "runtime" / "reply-sources" / f"{identity}.json"
    try:
        source = read_reply_json(path)
    except FileNotFoundError:
        recover_published_reply_source(args, identity)
        source = read_reply_json(path)
    copies = source.get("copies", [{"bus": source.get("bus"), "source": source.get("source")}])
    if not isinstance(copies, list) or not copies or any(not isinstance(copy, dict) for copy in copies):
        raise ValueError("reply source has invalid copies")
    selected = copies[0]
    if args.bus_overridden:
        requested_bus = str(args.bus.expanduser().resolve(strict=False))
        selected = next((copy for copy in copies if copy.get("bus") == requested_bus), None)
        if selected is None:
            # An old broadcast can acquire its indexed copies one explicit
            # Play at a time; each copy still comes from the canonical bus.
            recover_published_reply_source(args, identity)
            return load_published_reply(args, identity)
    source = {**source, **selected}
    bus = Path(source.get("bus", ""))
    lease_id = lease_identifier(args.provider, args.session)
    if (source.get("schema") != REPLY_SOURCE_SCHEMA or source.get("reply_id") != identity
            or source.get("lease_id") != lease_id
            or source.get("provider") != args.provider
            or source.get("provider_session_id") != args.session or not bus.is_absolute()
            or (args.bus_overridden and bus != args.bus.expanduser().resolve(strict=False))):
        raise ValueError("reply source does not belong to this provider session and bus")
    receipt = source.get("source", {})
    offset, length = receipt.get("offset"), receipt.get("length")
    if type(offset) is not int or offset < 0 or type(length) is not int or not 0 < length <= REPLY_READ_LIMIT:
        raise ValueError("invalid reply source coordinates")
    with GenerationFile(bus) as handle:
        manifest = read_reply_json(Path(str(bus) + ".generations.json"), 4 << 20)
        if (manifest.get("schema") != "codescribe.bus-generations.v1"
                or manifest.get("root") != str(bus)
                or not isinstance(receipt.get("stream_id"), str) or not receipt["stream_id"]
                or manifest.get("stream_id") != receipt["stream_id"]
                or (handle.dev, handle.ino) != (receipt.get("stream_dev"), receipt.get("stream_inode"))):
            raise ValueError("reply source stream was replaced")
        handle.seek(offset)
        raw = handle.read(length)
    if len(raw) != length or not raw.endswith(b"\n"):
        raise ValueError("reply source is incomplete")
    decoder = ChunkDecoder()
    events = []
    for line in raw.splitlines():
        value = decoder.feed(json.loads(line))
        if value is not None:
            events.append(value)
    if decoder.pending or len(events) != 1:
        raise ValueError("reply source is not one complete event")
    reply = normalize_playable_reply(args, identity, events[0])
    if reply is None:
        raise ValueError("canonical reply does not match its source owner")
    return bus, reply


def playback_mute_path(root: Path, provider: str, session: str, bus: Path) -> Path:
    identity = "\0".join((provider_token(provider), session, str(bus.resolve(strict=False))))
    key = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:24]
    return root / "runtime" / "playback-mutes" / f"{key}.json"


def broadcast_policy_path(root: Path, provider: str, session: str, bus: Path) -> Path:
    identity = "\0".join((provider_token(provider), session, str(bus.resolve(strict=False))))
    key = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:24]
    return root / "runtime" / "broadcast-policy" / f"{key}.json"


def agent_bus_policy(root: Path, provider: str, session: str, bus: Path) -> tuple[str, bool]:
    """The two independent axes of one lease's reception (Maciej, 2026-10-23):

    membership ("on"/"off") says whether the agent is on channel 0 at all;
    quiet — the moon — says whether anything may wake it right now. The moon
    queues every delivery from every channel, the Founder's included, and it
    no longer needs channel 0 to be ticked: an agent in a meeting lights the
    moon and keeps its membership. A receipt written before the split spelled
    the lit moon as policy "quiet"; it still reads as on channel 0 with the
    moon lit.
    """
    try:
        row = read_reply_json(broadcast_policy_path(root, provider, session, bus), 65536)
        if (row.get("schema") != BROADCAST_POLICY_SCHEMA
                or row.get("provider") != provider_token(provider)
                or row.get("provider_session_id") != session
                or row.get("lease_id") != lease_identifier(provider, session)
                or row.get("bus") != str(bus.resolve(strict=False))
                or row.get("policy") not in ("on", "quiet", "off")
                or not isinstance(row.get("quiet", False), bool)):
            raise ValueError("invalid broadcast policy receipt")
        if row["policy"] == "quiet":
            return "on", True
        return row["policy"], bool(row.get("quiet", False))
    except FileNotFoundError:
        return "on", False
    except (OSError, ValueError, UnicodeError):
        # Mute fails closed to silence; policy fails open to "on": a broken
        # receipt must never silently cut an agent off from the Founder.
        sys.stderr.write("x9bus: unreadable or invalid broadcast policy; using on\n")
        return "on", False


def agent_broadcast_policy(root: Path, provider: str, session: str, bus: Path) -> str:
    """What a channel-0 broadcast meets: "off" (not a member, skipped), "quiet"
    (member, queued without a wake) or "on"."""
    membership, quiet = agent_bus_policy(root, provider, session, bus)
    if membership == "off":
        return "off"
    return "quiet" if quiet else "on"


def broadcast_policy_snapshot(root: Path, provider: str, session: str, bus: Path) -> dict[str, Any]:
    membership, quiet = agent_bus_policy(root, provider, session, bus)
    return {"policy": agent_broadcast_policy(root, provider, session, bus),
            "membership": membership, "quiet": quiet}


def is_broadcast_delivery(payload: dict[str, Any]) -> bool:
    # Peer broadcasts have a concrete peer_to on each copy. Their channel is
    # the source, not the recipient's digit; a named direct has a nonzero one.
    if str(payload.get("origin_channel", payload.get("channel"))) == "0":
        return True
    return payload.get("audience") == "*" or payload.get("peer_to") in ("0", "*")


def delivery_broadcast_policy(root: Path, payload: dict[str, Any]) -> str:
    if not is_broadcast_delivery(payload):
        # Steer is global (Maciej, 2026-10-17): the moon queues every delivery
        # without waking — direct and peer-to-peer included — while leaving
        # channel 0 ("off") never blocks a direct; off stays broadcast-only so
        # unticking Channel 0 cannot cut the agent off from addressed words.
        # The moon is read on its own axis, so it holds off channel 0 too.
        if any(key not in payload for key in ("provider", "provider_session_id", "bus")):
            return "on"
        _, quiet = agent_bus_policy(
            root, payload["provider"], payload["provider_session_id"], Path(payload["bus"]))
        return "quiet" if quiet else "on"
    return agent_broadcast_policy(
        root, payload["provider"], payload["provider_session_id"], Path(payload["bus"]))


MESSAGE_RECEIPT_SCHEMA = "codescribe.message-receipt.v1"
#: Per-delivery receipt facts, from nearest to farthest; `skipped` stands alone.
MESSAGE_RECEIPT_STATES = ("delivered", "read", "skipped")
PLAYBACK_TERMINAL_STATES = ("spoken", "failed", "refused", "stopped")


def receipts_directory(root: Path, message_id: str) -> Path:
    return root / "runtime" / "receipts" / message_id


def receipt_message_id(payload: dict[str, Any]) -> str | None:
    """The message a delivery is a copy of, when the envelope names one.

    Typed, peer and channel-take copies carry a 24-hex `message_id`; a plain
    dictation seal has none and leaves no receipt.
    """
    identity = payload.get("message_id")
    if isinstance(identity, str) and re.fullmatch(r"[0-9a-f]{24}", identity):
        return identity
    return None


def write_receipt_once(path: Path, payload: dict[str, Any]) -> bool:
    """One file is one fact: the first writer wins and nobody rewrites it.

    The content is staged in a private temporary file and linked under its
    final name, so a reader never sees a half-written receipt and two writers
    racing on the same fact (a follower restart, a handover) leave exactly
    the first content. An existing file is left as it is: nothing here ever
    unlinks or replaces a receipt.
    """
    encoded = (json.dumps(payload, ensure_ascii=False, sort_keys=True) + "\n").encode("utf-8")
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        path.parent.chmod(0o700)
    except OSError:
        pass
    temporary = path.with_name(f".{path.name}.{os.getpid()}.{time.time_ns()}.tmp")
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(encoded)
            handle.flush()
            os.fsync(handle.fileno())
        try:
            os.link(temporary, path)
        except FileExistsError:
            return False
        try:
            directory = os.open(path.parent, os.O_RDONLY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
        except OSError as error:
            # The receipt exists; only its directory entry's durability
            # barrier failed. Say that, not "not written".
            sys.stderr.write(f"bus-demux: receipt directory not synced: {error}\n")
        return True
    finally:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass


def bound_channel_of_lease(root: Path, lease_id: str) -> str | None:
    """The digit currently bound to this lease, read without taking the lock."""
    state = read_json(root / AUDIENCE_BINDING_FILENAME) or {}
    bindings = state.get("bindings") if state.get("schema") == AUDIENCE_BINDING_SCHEMA else None
    if not isinstance(bindings, dict):
        return None
    for channel, binding in bindings.items():
        owner, refusal = binding_identity(str(channel), binding)
        if refusal is None and owner["lease_id"] == lease_id:
            return owner["channel"]
    return None


def bound_display_name_of_lease(root: Path, lease_id: str) -> str | None:
    """The spelling the lease's current binding carries, read without the lock."""
    state = read_json(root / AUDIENCE_BINDING_FILENAME) or {}
    bindings = state.get("bindings") if state.get("schema") == AUDIENCE_BINDING_SCHEMA else None
    if not isinstance(bindings, dict):
        return None
    for channel, binding in bindings.items():
        owner, refusal = binding_identity(str(channel), binding)
        if refusal is None and owner["lease_id"] == lease_id:
            display = binding_display_name(binding)
            return display or None
    return None


def receipt_recipient(root: Path, payload: dict[str, Any], name: str | None) -> dict[str, Any]:
    """Who this copy's mailbox belongs to: the lease's name and its channel.

    The channel comes from the copy's frozen recipient entry for this lease
    when the publisher wrote one, otherwise from the lease's current binding.
    `name` is the lease's casefolded identity; `display_name` the spelling
    the frozen entry or the binding carries, when it has one. Names are the
    agents' own, bounded only when rendered as prose.
    """
    lease_id = payload.get("lease_id")
    channel = None
    display: str | None = None
    for row in payload.get("recipients") or []:
        if (isinstance(row, dict) and row.get("lease_id") == lease_id
                and isinstance(row.get("channel"), str) and row["channel"]):
            channel = row["channel"]
            name = name or row.get("audience") or row.get("name")
            spelled = row.get("display_name") or row.get("name")
            display = spelled if isinstance(spelled, str) and spelled.strip() else None
            break
    if channel is None and isinstance(lease_id, str):
        channel = bound_channel_of_lease(root, lease_id)
    if display is None and isinstance(lease_id, str):
        display = bound_display_name_of_lease(root, lease_id)
    if not name:
        audience = payload.get("audience")
        name = audience if isinstance(audience, str) and audience not in ("", "*") else None
    recipient = {"name": name, "channel": channel, "lease_id": lease_id,
                 "provider": payload.get("provider"), "provider_session_id": payload.get("provider_session_id"),
                 "bus": payload.get("bus")}
    if isinstance(display, str) and isinstance(name, str) and display.casefold() == name.casefold():
        recipient["display_name"] = display
    return recipient


def record_message_receipt(root: Path, payload: dict[str, Any], state: str, *,
                           name: str | None, wake: str | None = "on",
                           policy: str | None = None, at: str | None = None) -> Path | None:
    """Write the one file that says this copy was delivered, read or skipped.

    `delivered` is written by the follower when the copy enters `pending`,
    with `wake` as the policy stood at that moment; `read` by `--ack`;
    `skipped` by the follower instead of `delivered` when channel zero is
    off. Each is written once under `runtime/receipts/<message_id>/`; a
    later writer of the same fact changes nothing, and the path comes back
    only when this call wrote the file. Deliveries without a `message_id`
    (plain dictation seals) leave no receipt. `at` is the fact's own time
    (now when omitted) and `wake=None` is the one value the backfill of
    markers older than receipts writes: the delivery is known, its wake is
    not; the runtime always knows its wake.
    """
    if state not in MESSAGE_RECEIPT_STATES:
        raise ValueError(f"unknown receipt state {state!r}")
    if state == "delivered" and wake not in ("on", "quiet", None):
        raise ValueError(f"unknown wake {wake!r}")
    message_id = receipt_message_id(payload)
    delivery_id = payload.get("delivery_id")
    if message_id is None or not isinstance(delivery_id, str) or not re.fullmatch(r"[0-9a-f]{24}", delivery_id):
        return None
    stamp = utc_now() if at is None else at
    row: dict[str, Any] = {"schema": MESSAGE_RECEIPT_SCHEMA, "kind": state,
                           "message_id": message_id, "delivery_id": delivery_id,
                           **receipt_recipient(root, payload, name),
                           ("read_at" if state == "read" else "at"): stamp}
    if state == "delivered":
        row["wake"] = wake
    if state == "skipped":
        row["policy"] = policy or "off"
    reach = broadcast_reach(payload)
    if reach is not None:
        row["sent_to"] = reach
    path = receipts_directory(root, message_id) / f"{delivery_id}.{state}.json"
    try:
        written = write_receipt_once(path, row)
    except OSError as error:
        # The delivery itself is already persisted or acknowledged; a receipt
        # that could not be written is reported, never allowed to undo that.
        sys.stderr.write(f"bus-demux: {state} receipt not written: {error}\n")
        return None
    return path if written else None


def record_sent_receipt(root: Path, message_id: str, sent_to: list[dict[str, str]], *,
                        bus: str | None, at: str | None) -> Path | None:
    """The publisher's own record of who a channel-zero text was sent to.

    Written once at publication, so `receipt_state` knows the admitted list
    even when no recipient's reader was alive to leave a `delivered` file.
    Only the two helper publishers write it (typed Founder text and a peer
    `--send --to 0`); a channel take's list is stamped by the app and is
    read from the recipients' files instead.
    """
    if not re.fullmatch(r"[0-9a-f]{24}", message_id):
        return None
    path = receipts_directory(root, message_id) / "sent.json"
    try:
        written = write_receipt_once(path, {"schema": MESSAGE_RECEIPT_SCHEMA, "kind": "sent",
                                            "message_id": message_id,
                                            "sent_to": [{"name": row["name"], "channel": row["channel"]}
                                                        for row in sent_to],
                                            "bus": bus, "at": at})
    except OSError as error:
        sys.stderr.write(f"bus-demux: sent receipt not written: {error}\n")
        return None
    return path if written else None


def record_withdrawn_receipt(root: Path, payload: dict[str, Any], control_id: str,
                             at: str) -> Path | None:
    message_id = receipt_message_id(payload)
    delivery_id = payload.get("delivery_id")
    if message_id is None or not isinstance(delivery_id, str) or not re.fullmatch(r"[0-9a-f]{24}", delivery_id):
        return None
    path = receipts_directory(root, message_id) / f"withdrawn.{delivery_id}.json"
    try:
        write_receipt_once(path, {"schema": MESSAGE_RECEIPT_SCHEMA, "kind": "withdrawn",
                                  "message_id": message_id, "delivery_id": delivery_id,
                                  "lease_id": payload.get("lease_id"), "control_id": control_id, "at": at})
    except OSError as error:
        sys.stderr.write(f"bus-demux: withdrawn receipt not written: {error}\n")
        return None
    return path


def record_playback_receipt(root: Path, reply: dict[str, Any], ticket: str, state: str,
                            *, reason: str | None, at: str) -> Path | None:
    """One ticket, one file, written at the first terminal state of that playback.

    The reply's own `spoken` field on the bus stays `false` after playback
    and the playback event lands in whichever conversation played it, so the
    per-message answer to "did the user hear it" lives here, keyed by the
    reply id (the `message_id` of a peer text).
    """
    if state not in PLAYBACK_TERMINAL_STATES:
        return None
    identity = reply.get("reply_id")
    if (not isinstance(identity, str) or not re.fullmatch(r"[0-9a-f]{24}", identity)
            or not re.fullmatch(r"[0-9a-f]{24}", ticket)):
        return None
    path = receipts_directory(root, identity) / f"playback.{ticket}.json"
    try:
        written = write_receipt_once(path, {"schema": MESSAGE_RECEIPT_SCHEMA, "kind": "playback",
                                            "message_id": identity, "playback_ticket": ticket,
                                            "state": state, "reason": reason, "spoken": state == "spoken",
                                            "provider": reply.get("provider"),
                                            "provider_session_id": reply.get("provider_session_id"),
                                            "lease_id": reply.get("lease_id"), "at": at})
    except OSError as error:
        sys.stderr.write(f"bus-demux: playback receipt not written: {error}\n")
        return None
    return path if written else None


def read_receipt(path: Path) -> dict[str, Any] | None:
    try:
        metadata = path.lstat()
        if not S_ISREG(metadata.st_mode) or metadata.st_size > 1 << 20:
            return None
        row = read_reply_json(path, 1 << 20)
    except (OSError, ValueError, UnicodeError):
        return None
    return row if row.get("schema") == MESSAGE_RECEIPT_SCHEMA else None


def receipt_state(root: Path, message_id: str) -> dict[str, Any]:
    """Compose the receipt files of one message into its current state.

    Per delivery the state is the farthest existing file (`read` over
    `delivered`; `skipped` on its own), keyed by `delivery_id`, so one agent
    whose channel changed hands between delivery and reading is one
    recipient. `sent_to` comes from the publisher's `sent.json`, else from the
    stamp the recipients' files carried. A member of `sent_to` with no file
    at all is listed as `no_receipt`. `denominator` is the one count the
    overlay and agents read: the members of `sent_to` plus every agent that
    was delivered to or read outside that list, minus every agent whose copy
    was skipped; `skipped` is shown, never counted, even for a member of the
    list. `spoken` is the playback that completed, else the latest
    terminal playback, else None. Message text is never read, and the
    projection names agents by name and channel only: the provider/session
    pair (a mailbox capability) and the lease hash stay in the files.
    """
    directory = receipts_directory(root, message_id)
    deliveries: dict[str, dict[str, dict[str, Any]]] = {}
    withdrawn: list[dict[str, Any]] = []
    playbacks: list[dict[str, Any]] = []
    sent_to: list[dict[str, str]] | None = None
    published: list[dict[str, str]] | None = None
    try:
        entries = sorted(directory.iterdir())
    except OSError:
        entries = []

    def reach(value: Any) -> list[dict[str, str]]:
        return [{"name": item["name"], "channel": item["channel"]}
                for item in value if isinstance(item, dict)
                and isinstance(item.get("name"), str) and isinstance(item.get("channel"), str)]

    for path in entries:
        if path.name.startswith(".") or not path.name.endswith(".json"):
            continue
        row = read_receipt(path)
        if row is None or row.get("message_id") != message_id:
            continue
        kind, stem = row.get("kind"), path.name[:-5]
        if kind in MESSAGE_RECEIPT_STATES and stem == f"{row.get('delivery_id')}.{kind}":
            deliveries.setdefault(row["delivery_id"], {})[kind] = row
            if sent_to is None and isinstance(row.get("sent_to"), list):
                sent_to = reach(row["sent_to"])
        elif kind == "sent" and stem == "sent" and isinstance(row.get("sent_to"), list):
            published = reach(row["sent_to"])
        elif kind == "withdrawn" and stem == f"withdrawn.{row.get('delivery_id')}":
            withdrawn.append({"delivery_id": row["delivery_id"], "control_id": row.get("control_id"),
                              "at": row.get("at")})
        elif kind == "playback" and stem == f"playback.{row.get('playback_ticket')}":
            playbacks.append({"state": row.get("state"), "reason": row.get("reason"),
                              "spoken": row.get("spoken") is True, "at": row.get("at"),
                              "playback_ticket": row["playback_ticket"]})
    if published is not None:
        sent_to = published

    # One agent is one identity by casefolded name and channel, as `--to`
    # and `audience` are; the spelling is a label. `sent_to` carries the
    # spelling the sender's binding had (`display_name`), the readers' files
    # the lease's casefolded name, and both name the same agent
    # (Founder, 2026-11-05: a read count of 0/6 over four recipients).
    def key(name: Any, channel: Any) -> tuple[Any, Any]:
        return (name.casefold() if isinstance(name, str) else name, channel)

    spelled = {key(item["name"], item["channel"]): item["name"] for item in sent_to or []}
    recipients = []
    for delivery_id, rows in deliveries.items():
        if "read" in rows:
            state, row = "read", rows["read"]
        elif "delivered" in rows:
            state, row = "delivered", rows["delivered"]
        else:
            state, row = "skipped", rows["skipped"]
        delivered = rows.get("delivered")
        # Name and channel from the farthest file, completed from the others:
        # a reader that acknowledged under a lease bound later may not have
        # known its digit when it wrote `read`.
        others = [rows[kind] for kind in MESSAGE_RECEIPT_STATES if kind in rows]
        name = row.get("name") or next((r["name"] for r in others if r.get("name")), None)
        channel = row.get("channel") or next((r["channel"] for r in others if r.get("channel")), None)
        display = row.get("display_name") or next((r["display_name"] for r in others
                                                    if isinstance(r.get("display_name"), str)
                                                    and r["display_name"]), None)
        recipients.append({
            "delivery_id": delivery_id,
            "name": (display if isinstance(display, str) and display.casefold() == key(name, None)[0]
                     else spelled.get(key(name, channel), name)),
            "channel": channel,
            "state": state,
            "wake": delivered.get("wake") if delivered else None,
            "delivered_at": delivered.get("at") if delivered else None,
            "at": row.get("read_at") if state == "read" else row.get("at"),
        })
    recipients.sort(key=lambda item: (str(item["at"] or ""), item["delivery_id"]))
    # The denominator: everyone on the admitted list, plus anyone delivered to
    # or read outside it (a list frozen by the app, an older helper), minus
    # everyone whose copy was skipped. A recipient is one agent by casefolded
    # name and channel, however many deliveries reached it. The list is frozen
    # at publication and a skip happens at delivery, so a member can be both on
    # the list and skipped: the skip wins (QC, 2026-10-26), the entry stays
    # as skipped, and the count does not wait for a read that cannot come.
    # A member without any file is counted and listed as no_receipt.
    def agent(item: dict[str, Any]) -> tuple[Any, Any]:
        return key(item["name"], item["channel"]) if item["name"] else (item["delivery_id"], None)

    listed = [key(item["name"], item["channel"]) for item in sent_to or []]
    reached = {agent(item) for item in recipients if item["state"] in ("delivered", "read")}
    skipped = {agent(item) for item in recipients if item["state"] == "skipped"}
    for item in sent_to or []:
        member = key(item["name"], item["channel"])
        if member not in reached and not any(agent(row) == member for row in recipients):
            recipients.append({"delivery_id": None, "name": item["name"], "channel": item["channel"],
                               "state": "no_receipt", "wake": None, "delivered_at": None, "at": None})
    denominator = len((set(listed) | reached) - skipped)
    withdrawn.sort(key=lambda item: (str(item["at"] or ""), item["delivery_id"]))
    playbacks.sort(key=lambda item: (str(item["at"] or ""), item["playback_ticket"]))
    spoken = next((item for item in playbacks if item["spoken"]), playbacks[-1] if playbacks else None)
    return {"message_id": message_id, "sent_to": sent_to, "recipients": recipients,
            "denominator": denominator, "withdrawn": withdrawn, "spoken": spoken}


def receipts_authorized(root: Path, args: argparse.Namespace, message_id: str) -> bool:
    """Only an agent holding a copy, or the message's author, reads its receipts.

    A copy is proven by a receipt file for this lease, a pending or held
    envelope with this `message_id` in this lease's mailbox, or this lease's
    name and channel on the frozen `sent_to` list. Authorship is proven by
    the private `runtime/reply-sources/<message_id>.json` owner.
    """
    provider, session = args.provider, args.session
    lease_id = lease_identifier(provider, session)
    source = read_json(root / "runtime" / "reply-sources" / f"{message_id}.json") or {}
    if (source.get("schema") == REPLY_SOURCE_SCHEMA and source.get("reply_id") == message_id
            and source.get("lease_id") == lease_id and source.get("provider") == provider
            and source.get("provider_session_id") == session):
        return True
    state = read_json(root / "leases" / f"{lease_id}.json") or {}
    if (state.get("schema") == LEASE_SCHEMA and state.get("lease_id") == lease_id
            and state.get("provider") == provider and state.get("provider_session_id") == session):
        rows = [*(state.get("pending") or []), *((state.get("held") or {}).values()
                                                  if isinstance(state.get("held"), dict) else [])]
        if any(isinstance(row, dict) and row.get("message_id") == message_id
               and row.get("lease_id") == lease_id for row in rows):
            return True
        name = state.get("name")
    else:
        name = None
    channel = bound_channel_of_lease(root, lease_id)
    directory = receipts_directory(root, message_id)
    try:
        entries = sorted(directory.iterdir())
    except OSError:
        return False
    for path in entries:
        row = read_receipt(path) if path.name.endswith(".json") and not path.name.startswith(".") else None
        if row is None or row.get("message_id") != message_id or row.get("kind") not in MESSAGE_RECEIPT_STATES:
            continue
        if row.get("lease_id") == lease_id or (
                row.get("provider") == provider and row.get("provider_session_id") == session):
            return True
        # The list spells the name as the sender's binding did; the lease
        # holds the casefolded identity. One agent, compared as an audience is.
        if name and channel and any(isinstance(item, dict) and isinstance(item.get("name"), str)
                                    and item["name"].casefold() == name.casefold()
                                    and item.get("channel") == channel
                                    for item in row.get("sent_to") or []):
            return True
    return False


def receipts_command(args: argparse.Namespace) -> int:
    """`x9bus --receipts MESSAGE_ID`: one JSON line of state, never the text."""
    message_id = args.receipts
    if not receipts_authorized(args.bridge_home, args, message_id):
        emit({"kind": "receipts_refused", "message_id": message_id,
              "reason": "this provider session holds no copy of the message and is not its author"})
        return 3
    emit({"kind": "receipts", **receipt_state(args.bridge_home, message_id)})
    return 0


RECEIPT_BACKFILL_KINDS = ("delivered", "read", "skipped", "playback", "sent")


def backfill_receipts(root: Path, *, dry_run: bool = False) -> dict[str, Any]:
    """Give the markers older than receipts their receipt files, once.

    The overlay reads `runtime/receipts/` only, so history from before this
    helper generation keeps its read count by being rewritten into the same
    files through the same write-once functions the runtime uses. Sources
    are read, never changed: a reader's journal (`kind: message` rows are
    deliveries to that mailbox) becomes `delivered` with `wake: null`, the
    one value that says "before receipts" (the delivery is known, its wake
    is not); an ACK marker becomes `read` with the marker's `read_at` (its
    mtime when the marker has none); a skip marker becomes `skipped`; a
    terminal playback ticket becomes `playback`; a frozen `target.recipients`
    stamp becomes `sent.json` (its publisher's lane is not reconstructed:
    `bus: null`). A skip marker older than `message_id` is tied to its copy
    through the bus it names, by the delivery id the runtime stamps
    (`reader_copies_in_bus`); `mapped_by_bus` counts those. Nothing is
    guessed: a source that cannot be
    tied to a `message_id` (an envelope without one, a dictation seal, a
    temporary or unreadable file, a skip marker whose delivery matches no
    copy or more than one message) is counted as `unmapped` and left alone.
    Running again finds the files and writes nothing; `existing` counts
    them. A file that could not be written (an unwritable receipts
    directory) is counted as `failed`, so a refused run never reads as
    "nothing to do". A copy delivered under the quiet policy left no row in
    its reader's journal (rows are published only under `on`), so the
    mailbox itself is the second source: a copy still in `pending` of
    `leases/<lease_id>.json` was delivered and never acknowledged and
    becomes `delivered` with `wake: null` too; the journal is read first and
    write-once keeps its file when both name one delivery. In both the `at`
    is the copy's own `emitted_at`, not the moment of delivery. Message text
    is never printed and `at` is never invented.
    """
    counts = dict.fromkeys(RECEIPT_BACKFILL_KINDS, 0)
    existing = unmapped = failed = mapped_by_bus = 0
    plans: dict[Path, tuple[str, Any]] = {}
    names: dict[str, str | None] = {}

    def lease_name(lease_id: str) -> str | None:
        if lease_id not in names:
            state = read_json(root / "leases" / f"{lease_id}.json") or {}
            names[lease_id] = state["name"] if isinstance(state.get("name"), str) else None
        return names[lease_id]

    def plan(path: Path, kind: str, write: Any) -> None:
        plans.setdefault(path, (kind, write))

    def entries(directory: Path) -> list[Path]:
        try:
            with os.scandir(directory) as listing:
                found = [entry for entry in listing if entry.is_file(follow_symlinks=False)]
        except OSError:
            return []
        return [Path(entry.path) for entry in sorted(found, key=lambda entry: entry.name)]

    def lease_directories(directory: Path) -> list[Path]:
        try:
            with os.scandir(directory) as listing:
                found = [entry for entry in listing
                         if entry.is_dir(follow_symlinks=False) and re.fullmatch(r"[0-9a-f]{32}", entry.name)]
        except OSError:
            return []
        return [Path(entry.path) for entry in sorted(found, key=lambda entry: entry.name)]

    def marker(path: Path) -> tuple[dict[str, Any] | None, str | None]:
        """The JSON of one regular marker file and its mtime as a stamp."""
        try:
            metadata = path.lstat()
            if not S_ISREG(metadata.st_mode) or metadata.st_size > 1 << 20:
                return None, None
            row = read_reply_json(path, 1 << 20)
        except (OSError, ValueError, UnicodeError):
            return None, None
        return row, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(metadata.st_mtime))

    def stamp(value: Any) -> str | None:
        return value if isinstance(value, str) and value else None

    def plan_sent(payload: dict[str, Any], message_id: str) -> None:
        reach = broadcast_reach(payload)
        if reach is not None:
            plan(receipts_directory(root, message_id) / "sent.json", "sent",
                 lambda: record_sent_receipt(root, message_id, reach, bus=None,
                                             at=stamp(payload.get("emitted_at"))))

    def plan_delivered(copy: dict[str, Any], lease_id: str) -> bool:
        """Plan `delivered` for one copy as a reader held it; False when it cannot be tied.

        Only the copies the runtime receipts count: a terminal kind with a
        `message_id`. A plain dictation seal is not a receipt source and is
        passed over; a draft is not a delivery.
        """
        kind = copy.get("kind")
        if kind not in TERMINAL_KINDS or (kind == "seal" and receipt_message_id(copy) is None):
            return True
        delivery_id, message_id = copy.get("delivery_id"), receipt_message_id(copy)
        at = stamp(copy.get("emitted_at"))
        if (message_id is None or at is None or not isinstance(delivery_id, str)
                or not re.fullmatch(r"[0-9a-f]{24}", delivery_id)):
            return False
        payload = {**copy, "lease_id": lease_id}
        plan(receipts_directory(root, message_id) / f"{delivery_id}.delivered.json", "delivered",
             lambda: record_message_receipt(root, payload, "delivered", name=lease_name(lease_id),
                                            wake=None, at=at))
        plan_sent(payload, message_id)
        return True

    # Readers' journals: every terminal row was a delivery to that mailbox.
    for path in entries(root / "runtime" / "followers"):
        if not path.name.endswith(".events.jsonl"):
            continue
        lease_id = path.name[: -len(".events.jsonl")]
        if not re.fullmatch(r"[0-9a-f]{32}", lease_id):
            continue
        try:
            for raw in replay(path, line_limit=FOLLOWER_ROW_LIMIT):
                try:
                    row = json.loads(raw)
                except ValueError:
                    unmapped += 1
                    continue
                if isinstance(row, dict) and not plan_delivered(row, lease_id):
                    unmapped += 1
        except (OSError, ValueError, UnicodeError):
            # An incomplete last row: what was read stays planned, the rest is unknown.
            unmapped += 1

    # Mailboxes: a copy still pending was delivered and never acknowledged;
    # under the quiet policy this is the only trace of that delivery.
    for path in entries(root / "leases"):
        lease_id = path.name[:-5] if path.name.endswith(".json") else ""
        if not re.fullmatch(r"[0-9a-f]{32}", lease_id):
            continue
        try:
            metadata = path.lstat()
            state = read_reply_json(path, 16 << 20) if S_ISREG(metadata.st_mode) else None
        except (OSError, ValueError, UnicodeError):
            state = None
        if state is None or state.get("lease_id") != lease_id or not isinstance(state.get("pending"), list):
            unmapped += 1
            continue
        for entry in state["pending"]:
            if not isinstance(entry, dict) or not plan_delivered(entry, lease_id):
                unmapped += 1

    # ACK markers: the reader read this copy.
    for directory in lease_directories(root / "acknowledgments"):
        lease_id = directory.name
        for path in entries(directory):
            row, modified = marker(path)
            delivery_id = path.name[:-5] if path.name.endswith(".json") else ""
            envelope = row.get("envelope") if row else None
            payload = dict(envelope) if isinstance(envelope, dict) else {}
            message_id = (receipt_message_id(row) or receipt_message_id(payload)) if row else None
            if (row is None or message_id is None or not re.fullmatch(r"[0-9a-f]{24}", delivery_id)
                    or row.get("delivery_id") != delivery_id or row.get("lease_id") != lease_id):
                unmapped += 1
                continue
            for key in ("provider", "provider_session_id", "bus"):
                if key in row:
                    payload[key] = row[key]
            payload.update(message_id=message_id, delivery_id=delivery_id, lease_id=lease_id)
            plan(receipts_directory(root, message_id) / f"{delivery_id}.read.json", "read",
                 lambda payload=payload, lease_id=lease_id, at=stamp(row.get("read_at")) or modified:
                 record_message_receipt(root, payload, "read", name=lease_name(lease_id), at=at))
            plan_sent(payload, message_id)

    # Skip markers: channel zero was off, the copy was skipped instead of delivered.
    def plan_skipped(row: dict[str, Any], modified: str | None, lease_id: str,
                     delivery_id: str, message_id: str) -> None:
        payload = {**row, "message_id": message_id, "delivery_id": delivery_id, "lease_id": lease_id}
        plan(receipts_directory(root, message_id) / f"{delivery_id}.skipped.json", "skipped",
             lambda payload=payload, lease_id=lease_id, at=stamp(row.get("emitted_at")) or modified:
             record_message_receipt(root, payload, "skipped", name=lease_name(lease_id),
                                    policy=stamp(row.get("policy")) or "off", at=at))

    # A marker older than `message_id` names only its delivery and the bus
    # it refused to read from. The copy is found again in that bus by the
    # delivery id the runtime stamps (`delivery_identity`), one bus pass per
    # lease, never by text or time; a delivery that matches no copy or more
    # than one message stays unmapped.
    unattributed_skips: dict[tuple[str, str], list[tuple[dict[str, Any], str | None, str]]] = {}
    for directory in lease_directories(root / "broadcast-skipped"):
        lease_id = directory.name
        for path in entries(directory):
            row, modified = marker(path)
            delivery_id = path.name[:-5] if path.name.endswith(".json") else ""
            if (row is None or not re.fullmatch(r"[0-9a-f]{24}", delivery_id)
                    or row.get("delivery_id") != delivery_id or row.get("lease_id") != lease_id):
                unmapped += 1
                continue
            message_id = receipt_message_id(row)
            if message_id is not None:
                plan_skipped(row, modified, lease_id, delivery_id, message_id)
            elif isinstance(row.get("bus"), str) and row["bus"]:
                unattributed_skips.setdefault((row["bus"], lease_id), []).append((row, modified, delivery_id))
            else:
                unmapped += 1
    for (bus, lease_id), markers in sorted(unattributed_skips.items()):
        first = markers[0][0]
        copies = reader_copies_in_bus(
            Path(bus), provider=str(first.get("provider") or ""),
            provider_session_id=str(first.get("provider_session_id") or ""), lease_id=lease_id,
            name=lease_name(lease_id), wanted={delivery_id for _, _, delivery_id in markers})
        for row, modified, delivery_id in markers:
            found = copies.get(delivery_id) or set()
            if len(found) != 1:
                unmapped += 1
                continue
            mapped_by_bus += 1
            plan_skipped(row, modified, lease_id, delivery_id, next(iter(found)))

    # Playback tickets: only a terminal state is a fact about hearing.
    for path in entries(root / "runtime" / "reply-playback"):
        if path.name.endswith(".lock") or path.name.endswith(".stop.json"):
            continue
        match = re.fullmatch(r"([0-9a-f]{24})\.([0-9a-f]{24})\.json", path.name)
        row, modified = marker(path) if match else (None, None)
        if (match is None or row is None or row.get("schema") != REPLY_CONTROL_SCHEMA
                or row.get("reply_id") != match[1] or row.get("playback_ticket") != match[2]):
            unmapped += 1
            continue
        state = row.get("state")
        if state not in PLAYBACK_TERMINAL_STATES:
            continue
        plan(receipts_directory(root, match[1]) / f"playback.{match[2]}.json", "playback",
             lambda row=row, ticket=match[2], state=state, at=stamp(row.get("emitted_at")) or modified:
             record_playback_receipt(root, row, ticket, state, reason=stamp(row.get("reason")), at=at))

    for path, (kind, write) in plans.items():
        if dry_run:
            if path.exists():
                existing += 1
            else:
                counts[kind] += 1
        elif write() is not None:
            counts[kind] += 1
        elif path.exists():
            existing += 1
        else:
            failed += 1
    return {"kind": "receipts_backfill", "written": counts, "existing": existing,
            "unmapped": unmapped, "mapped_by_bus": mapped_by_bus, "failed": failed, "dry_run": dry_run}


BACKFILL_BUS_CAP = 256 << 20


def reader_copies_in_bus(bus: Path, *, provider: str, provider_session_id: str, lease_id: str,
                         name: str | None, wanted: set[str]) -> dict[str, set[str]]:
    """The `message_id` of every copy in `bus` that this reader would have
    queued under one of the `wanted` delivery ids.

    One linear pass through the reader's own bus with the reader's own chain:
    the normalizer that turns rows into events, the admission by frozen
    recipients, `consider` under the lease's bound name (drafts included, so
    a revision's delivery is found as well as the seal's) and
    `delivery_identity`. Nothing is derived from text or time, so a marker
    maps only when its delivery id is exactly a copy's. The chain is the
    reader's default one: a lease that ran with `--hear-all` or received a
    copy through fuzzy name routing is not replayed that way, so such a
    marker stays unmapped (lower recall, never a wrong file). A bus that
    cannot be read whole (missing, its generation chain over the cap, a row
    refused by the normalizer) yields what was found before that point and
    nothing after it.
    """
    found: dict[str, set[str]] = {}
    try:
        if not S_ISREG(bus.lstat().st_mode) or generation_metadata(bus).st_size > BACKFILL_BUS_CAP:
            return found
    except (OSError, ValueError):
        return found
    normalizer = EvidenceNormalizer()
    coordinates = {"provider": provider_token(provider), "provider_session_id": provider_session_id,
                   "lease_id": lease_id, "bus": str(bus)}
    try:
        for raw in replay(bus):
            for event in normalized_revision_events(raw, normalizer, None):
                if event.get("schema") == DELIVERY_CONTROL_SCHEMA:
                    continue
                if not channel_event_admitted(event, **coordinates):
                    continue
                payload = consider(event, name=name, hear_all=False, drafts=True, debug=False)
                if payload is None:
                    continue
                message_id = receipt_message_id(payload)
                if message_id is None:
                    continue
                delivery_id = delivery_identity(lease_id, payload)
                if delivery_id in wanted:
                    found.setdefault(delivery_id, set()).add(message_id)
    except (OSError, ValueError, UnicodeError):
        pass
    return found


def backfill_receipts_command(args: argparse.Namespace) -> int:
    """`x9bus --backfill-receipts [--dry-run]`: one JSON line of counts.

    Exit 0, or 3 when a receipt could not be written (`failed > 0`);
    `unmapped` is information and never changes the exit code.
    """
    result = backfill_receipts(args.bridge_home, dry_run=args.dry_run)
    emit(result)
    return 3 if result["failed"] else 0


def broadcast_skip_path(root: Path, lease_id: str, delivery_id: str) -> Path:
    return root / "broadcast-skipped" / lease_id / f"{delivery_id}.json"


def record_broadcast_skipped(root: Path, payload: dict[str, Any]) -> None:
    # This is receipt history, never an acknowledgment marker: the agent did
    # not read these words. The follower's event stream keeps the history; one
    # file per delivery beside wakeups/ and acknowledgments/ is the receipt the
    # overlay reads for that exact delivery and owner, since a follower stream
    # runs to megabytes and the overlay polls twice a second.
    marker = broadcast_skip_path(root, payload["lease_id"], payload["delivery_id"])
    if marker.exists():
        return
    _, path = follower_paths(root, payload["lease_id"])
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with path.open("a+", encoding="utf-8") as stream:
        os.chmod(path, 0o600)
        fcntl.flock(stream, fcntl.LOCK_EX)
        stream.seek(0)
        recorded = None
        for line in stream:
            try:
                row = json.loads(line)
            except ValueError:
                continue
            if (isinstance(row, dict) and row.get("kind") == "broadcast_skipped"
                    and row.get("delivery_id") == payload["delivery_id"]):
                recorded = row
                break
        if recorded is None:
            message_id = receipt_message_id(payload)
            recorded = {"schema": BROADCAST_POLICY_SCHEMA, "kind": "broadcast_skipped",
                        **{key: payload[key] for key in ("delivery_id", "lease_id", "provider", "provider_session_id", "bus")},
                        **({"message_id": message_id} if message_id else {}),
                        "origin_channel": "0", "policy": "off", "emitted_at": utc_now()}
            stream.write(json.dumps(recorded, ensure_ascii=False, sort_keys=True) + "\n")
            stream.flush()
            os.fsync(stream.fileno())
    # A row the stream held before this marker existed is copied as recorded.
    atomic_json(marker, recorded)


def set_agent_broadcast_policy(args: argparse.Namespace) -> int:
    lease_id = lease_identifier(args.provider, args.session)
    lease = read_reply_json(args.bridge_home / "leases" / f"{lease_id}.json")
    bus = (args.bus if args.bus_overridden else Path(str(lease.get("bus") or ""))).expanduser().resolve(strict=False)
    moon = getattr(args, "quiet", None)
    if (lease.get("schema") != LEASE_SCHEMA or lease.get("lease_id") != lease_id
            or lease.get("provider") != args.provider
            or lease.get("provider_session_id") != args.session
            or lease.get("bus") != str(bus)
            or args.broadcast not in (None, "on", "quiet", "off") or moon not in (None, "on", "off")
            or (args.broadcast is None and moon is None)):
        raise ValueError("broadcast policy does not belong to this provider session and bus")
    # With --quiet present each flag moves its own axis and leaves the other
    # as the receipt had it. --broadcast alone keeps its pre-split meaning for
    # callers that know only the one knob: on = member, moon dark; quiet =
    # member, moon lit; off = not a member, moon dark.
    membership, quiet = agent_bus_policy(args.bridge_home, args.provider, args.session, bus)
    if moon is None:
        membership, quiet = ("on", True) if args.broadcast == "quiet" else (args.broadcast, False)
    else:
        quiet = moon == "on"
        if args.broadcast is not None:
            membership = "on" if args.broadcast == "quiet" else args.broadcast
    row = {"schema": BROADCAST_POLICY_SCHEMA, "provider": args.provider,
           "provider_session_id": args.session, "lease_id": lease_id, "bus": str(bus),
           "policy": membership, "quiet": quiet, "emitted_at": utc_now()}
    atomic_json(broadcast_policy_path(args.bridge_home, args.provider, args.session, bus), row)
    # The follower may persist a quiet row after our first snapshot but before
    # the policy write. Read it after publication; later rows observe the new
    # policy themselves. A concurrent reattach must not lend us another bus.
    lease = read_reply_json(args.bridge_home / "leases" / f"{lease_id}.json")
    if (lease.get("schema") != LEASE_SCHEMA or lease.get("lease_id") != lease_id
            or lease.get("provider") != args.provider
            or lease.get("provider_session_id") != args.session or lease.get("bus") != str(bus)):
        raise ValueError("mailbox changed during broadcast policy transition")
    # Releasing quiet makes eligible pending rows visible to the existing
    # watch, including direct rows when channel zero remains off. The source
    # follower's explicit wakeup=off still forbids queue submission here.
    if not quiet and lease.get("provider") == "codex":
        native = (NativeQueueWakeup(args.bridge_home, args.session, None)
                  if (lease.get("wakeup_configuration") or {}).get("wakeup") != "off" else None)
        _, events = follower_paths(args.bridge_home, lease_id)
        for payload in lease.get("pending", []):
            if (not isinstance(payload, dict) or payload.get("kind") not in TERMINAL_KINDS
                    or not mailbox_queue_admitted(args.bridge_home, payload, args.session, lease)):
                continue
            # Repeating the explicit policy command also repairs an interrupted
            # policy-write/event-append pair. Existing delivery IDs deduplicate.
            events.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            emit_follower(payload, events, None, human_output=False)
            if native:
                native.enqueue(dict(payload), retry=True)
        if native:
            native.close(wait=True)
    emit({**row, "broadcast": broadcast_policy_snapshot(args.bridge_home, args.provider, args.session, bus)})
    return 0


def agent_playback_muted(root: Path, provider: str, session: str, bus: Path) -> bool:
    path = playback_mute_path(root, provider, session, bus)
    try:
        row = read_reply_json(path, 65536)
        if (row.get("schema") != PLAYBACK_MUTE_SCHEMA
                or row.get("provider") != provider_token(provider)
                or row.get("provider_session_id") != session
                or row.get("lease_id") != lease_identifier(provider, session)
                or row.get("bus") != str(bus.resolve(strict=False))
                or type(row.get("muted")) is not bool):
            return True
        return row["muted"]
    except FileNotFoundError:
        return False
    except (OSError, ValueError):
        # An unreadable mute receipt never gives permission to speak.
        return True


def global_playback_muted(root: Path) -> bool:
    """The playback owner's master switch covers current and future channels."""
    try:
        row = read_reply_json(root / "runtime" / "playback-mutes" / "global.json", 65536)
        if (row.get("schema") != PLAYBACK_MUTE_SCHEMA or row.get("scope") != "all"
                or type(row.get("muted")) is not bool):
            return True
        return row["muted"]
    except FileNotFoundError:
        return False
    except (OSError, ValueError):
        return True


def playback_mute_snapshot(root: Path, provider: str, session: str, bus: Path,
                           *, automatic: bool = True) -> dict[str, Any]:
    """Project the canonical switches. Both mutes govern automatic speech only:
    an explicit Play is the Founder's opt-in for that one reply and lifts the
    global mute as well as the agent mute (Maciej, 2026-10-23)."""
    global_muted = global_playback_muted(root)
    agent_muted = agent_playback_muted(root, provider, session, bus)
    effective_muted = automatic and (global_muted or agent_muted)
    return {"global_muted": global_muted, "agent_muted": agent_muted,
            "effective_muted": effective_muted,
            "mute_scope": ("global" if global_muted else "agent") if effective_muted else None}


def set_global_muted(args: argparse.Namespace) -> int:
    row = {"schema": PLAYBACK_MUTE_SCHEMA, "scope": "all",
           "muted": args.mute_all, "emitted_at": utc_now()}
    atomic_json(args.bridge_home / "runtime" / "playback-mutes" / "global.json", row)
    emit(row)
    return 0


def set_agent_muted(args: argparse.Namespace) -> int:
    bus = args.bus.expanduser().resolve(strict=False)
    lease_id = lease_identifier(args.provider, args.session)
    lease = read_reply_json(args.bridge_home / "leases" / f"{lease_id}.json")
    if (lease.get("schema") != LEASE_SCHEMA or lease.get("lease_id") != lease_id
            or lease.get("provider") != args.provider
            or lease.get("provider_session_id") != args.session
            or lease.get("bus") != str(bus)):
        raise ValueError("playback mute does not belong to this provider session and bus")
    row = {"schema": PLAYBACK_MUTE_SCHEMA, "provider": args.provider,
           "provider_session_id": args.session, "lease_id": lease_id,
           "bus": str(bus), "muted": args.mute_agent, "emitted_at": utc_now()}
    atomic_json(playback_mute_path(args.bridge_home, args.provider, args.session, bus), row)
    emit({**row, "playback": playback_mute_snapshot(args.bridge_home, args.provider, args.session, bus)})
    return 0


def reap_orphaned_reply_playback(root: Path) -> list[dict[str, Any]]:
    """Close `waiting`/`playing` playback tickets whose holder process lost its flock."""
    directory = root / "runtime" / "reply-playback"
    if not directory.is_dir():
        return []
    reaped: list[dict[str, Any]] = []
    for path in sorted(directory.glob("*.json")):
        if path.name.endswith(".stop.json"):
            continue
        try:
            row = read_reply_json(path, 65536)
        except ValueError:
            continue
        if (row.get("schema") != REPLY_CONTROL_SCHEMA
                or row.get("kind") != "agent_reply_playback"
                or row.get("state") not in ("waiting", "playing")):
            continue
        reply_id = row.get("reply_id")
        ticket = row.get("playback_ticket")
        provider = row.get("provider")
        provider_session_id = row.get("provider_session_id")
        lease_id = row.get("lease_id")
        bus_raw = row.get("bus")
        if any(not isinstance(value, str) or not value
               for value in (reply_id, ticket, provider, provider_session_id, lease_id, bus_raw)):
            continue
        lock_path = directory / f"{reply_id}.{ticket}.lock"
        try:
            descriptor = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
        except OSError:
            continue
        try:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            try:
                current = read_reply_json(path, 65536)
            except ValueError:
                continue
            if (current.get("schema") != REPLY_CONTROL_SCHEMA
                    or current.get("state") not in ("waiting", "playing")
                    or current.get("playback_ticket") != ticket
                    or current.get("reply_id") != reply_id):
                continue
            emitted_at = utc_now()
            event = {
                "schema": AGENT_REPLY_PLAYBACK_SCHEMA,
                "kind": "agent_reply_playback",
                "emitted_at": emitted_at,
                "reply_id": reply_id,
                "provider": provider,
                "provider_session_id": provider_session_id,
                "lease_id": lease_id,
                "playback_ticket": ticket,
                "state": "stopped",
                "spoken": False,
                "reason": "stopped",
                "tts_error": "playback stopped (orphaned process)",
            }
            publish_reply_event(Path(bus_raw), event, bridge_root=root)
            ticket_row = {**current, **event, "schema": REPLY_CONTROL_SCHEMA, "bus": bus_raw}
            atomic_json(path, ticket_row)
            record_playback_receipt(
                root,
                current,
                ticket,
                "stopped",
                reason="stopped",
                at=emitted_at,
            )
            reaped.append(event)
        finally:
            try:
                os.close(descriptor)
            except OSError:
                pass
    return reaped


class ReplyPlaybackControl:
    """One request ticket controls only its own child of the serialized player."""
    def __init__(self, args: argparse.Namespace, bus: Path, reply: dict[str, Any], ticket: str,
                 *, automatic: bool = False):
        self.bus, self.reply, self.ticket = bus, reply, ticket
        self.automatic = automatic
        self.synthesis_join: str | None = None
        self.root = args.bridge_home
        # An explicit Play is admitted under a mute, but a mute switched on
        # while it speaks still stops it: the switches as they stood at
        # admission are the baseline that a later flip is measured against.
        self.admitted_mutes = playback_mute_snapshot(
            self.root, reply["provider"], reply["provider_session_id"], bus, automatic=True)
        self.path = self.root / "runtime" / "reply-playback" / f"{reply['reply_id']}.{ticket}.json"
        self.stop_path = self.path.with_suffix(".stop.json")
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        reap_orphaned_reply_playback(self.root)
        self.descriptor = os.open(self.path.with_suffix(".lock"), os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(self.descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            if self.path.exists():
                raise ValueError("playback ticket was already admitted; use a new ticket")
        except BaseException:
            os.close(self.descriptor)
            raise

    def owner(self) -> dict[str, Any]:
        return {key: self.reply[key] for key in
                ("reply_id", "provider", "provider_session_id", "lease_id")}

    def stopped(self) -> bool:
        if self.muted():
            return True
        if not self.stop_path.exists():
            return False
        stop = read_reply_json(self.stop_path, 65536)
        return (stop.get("schema") == REPLY_CONTROL_SCHEMA
                and stop.get("playback_ticket") == self.ticket
                and all(stop.get(key) == value for key, value in self.owner().items()))

    def muted(self) -> bool:
        # System announcements are independent of agent chatter switches.
        # Their Stop ticket and the player's live-take guard still apply.
        if self.reply.get("system") is True:
            return False
        if self.mute_snapshot()["effective_muted"]:
            return True
        if self.automatic:
            return False
        now = playback_mute_snapshot(self.root, self.reply["provider"],
                                     self.reply["provider_session_id"], self.bus, automatic=True)
        return any(now[switch] and not self.admitted_mutes[switch]
                   for switch in ("global_muted", "agent_muted"))

    def mute_snapshot(self) -> dict[str, Any]:
        return playback_mute_snapshot(self.root, self.reply["provider"],
                                      self.reply["provider_session_id"], self.bus,
                                      automatic=self.automatic and self.reply.get("system") is not True)

    def publish(self, state: str, *, error: str | None = None, reason: str | None = None,
                playback: dict[str, Any] | None = None) -> None:
        event = {"schema": AGENT_REPLY_PLAYBACK_SCHEMA, "kind": "agent_reply_playback",
                 "emitted_at": utc_now(), **self.owner(), "playback_ticket": self.ticket,
                 "state": state, "spoken": state == "spoken"}
        if error:
            event["tts_error"] = error
        if reason:
            event["reason"] = reason
        if reason == "muted":
            event["playback"] = playback if playback is not None else self.mute_snapshot()
            event["mute_scope"] = event["playback"]["mute_scope"]
        publish_reply_event(self.bus, event, bridge_root=self.root)
        ticket = {**event, "schema": REPLY_CONTROL_SCHEMA, "bus": str(self.bus)}
        if self.synthesis_join is not None:
            # Local cleanup receipt only; do not add a transcript-bus event or
            # replace the original stopped/refused reason with join status.
            ticket["synthesis_join"] = self.synthesis_join
        atomic_json(self.path, ticket)
        # The first terminal state of this ticket is the per-message answer
        # to "was it heard"; a later terminal publish of the same ticket (the
        # failure path after a refusal) changes nothing there.
        record_playback_receipt(self.root, self.reply, self.ticket, state,
                                reason=reason, at=event["emitted_at"])
        emit(event)

    def close(self) -> None:
        os.close(self.descriptor)


def speak_published_reply(args: argparse.Namespace, bus: Path, reply: dict[str, Any], ticket: str,
                          *, automatic: bool = False) -> int:
    control = ReplyPlaybackControl(args, bus, reply, ticket, automatic=automatic)
    try:
        control.publish("waiting")
        if control.stopped():
            spoken, error, reason = False, "playback stopped", "stopped"
        else:
            speaker = _speak_openai if reply["tts_vendor"] == "openai" else _speak_xai
            # The reply, its receipts and the screen keep the written text;
            # the voice and the speech cache get the words for listening.
            words = spoken_text(reply["text"], tts_language())
            spoken, error, reason = speaker(words, reply["voice"], reply["speed"],
                                            playback_root=args.bridge_home, bus=bus_path(), control=control)
            if control.stopped() and not spoken:
                error, reason = "playback stopped", "stopped"
        playback = control.mute_snapshot()
        if not spoken and playback["effective_muted"]:
            error, reason = None, "muted"
        state = ("spoken" if spoken else "stopped" if reason == "stopped" else
                 "refused" if reason in ("take_live", "take_started", "playback_busy", "history_unread", "muted") else "failed")
        control.publish(state, error=error, reason=reason, playback=playback)
        return 0 if spoken or reason == "muted" else 5
    except Exception as error:
        control.publish("failed", error=f"speech failed ({error.__class__.__name__})",
                        reason="speech_exception")
        raise
    finally:
        control.close()


def resolve_reply_voice(root: Path, reply: dict[str, Any]) -> dict[str, Any]:
    """Explicit Play gives text-only replies the author's voice, then the system voice."""
    resolved = dict(reply)
    if not isinstance(resolved.get("voice"), str) or not resolved["voice"].strip():
        sender = reply.get("sender")
        name = reply.get("name") or (sender.get("name") if isinstance(sender, dict) else None)
        profile, source = voice_profile_with_source(root, name)
        if source == "default":
            profile = {"voice": "carina", "speed": 1.0, "provider": "xai"}
        resolved.update(voice=profile["voice"], speed=profile["speed"],
                        tts_vendor=profile.get("provider") or "xai")
    if resolved.get("tts_vendor") not in ("xai", "openai"):
        resolved["tts_vendor"] = "xai"
    speed = resolved.get("speed")
    if type(speed) not in (int, float) or not math.isfinite(speed) or speed <= 0:
        resolved["speed"] = DEFAULT_SPEECH_SPEED
    return resolved


def play_reply_command(args: argparse.Namespace) -> int:
    bus, reply = load_published_reply(args, args.play_reply)
    reply = resolve_reply_voice(args.bridge_home, reply)
    return speak_published_reply(args, bus, reply, args.playback_ticket)


def stop_reply_command(args: argparse.Namespace) -> int:
    identity, ticket = args.stop_reply, args.playback_ticket
    path = args.bridge_home / "runtime" / "reply-playback" / f"{identity}.{ticket}.json"
    control = read_reply_json(path, 65536)
    owner = {"reply_id": identity, "provider": args.provider,
             "provider_session_id": args.session,
             "lease_id": lease_identifier(args.provider, args.session)}
    bus = Path(control.get("bus", ""))
    if (control.get("schema") != REPLY_CONTROL_SCHEMA or not bus.is_absolute()
            or (args.bus_overridden and bus != args.bus.expanduser().resolve(strict=False))
            or control.get("playback_ticket") != ticket
            or any(control.get(key) != value for key, value in owner.items())):
        raise ValueError("stop ticket does not belong to this reply playback owner")
    if control.get("state") not in ("waiting", "playing"):
        raise ValueError("playback ticket is already terminal")
    with path.with_suffix(".lock").open("rb") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            pass
        else:
            raise ValueError("playback ticket has no running owner")
    atomic_json(path.with_suffix(".stop.json"),
                {"schema": REPLY_CONTROL_SCHEMA, **owner, "playback_ticket": ticket})
    emit({"kind": "stop_requested", **owner, "playback_ticket": ticket})
    return 0


POLISH_DIACRITICS = "ąćęłńóśźżĄĆĘŁŃÓŚŹŻ"


def typographic_quotes(text: str) -> str:
    """Paired straight double quotes become writer's quotes outside code.

    Founder, 2026-10-14: agent replies are copied into terminal commands; a
    straight ``"`` in prose breaks them. Inside backtick spans and fenced
    blocks the quotes stay programmer's quotes. Polish „” when the text
    carries Polish diacritics, “” otherwise. Single quotes are apostrophes
    more often than quotes and are left alone; an unpaired ``"`` stays.
    Mirrors ``core/util/typographic_quotes.rs``.
    """
    opening, closing = ("„", "”") if any(c in POLISH_DIACRITICS for c in text) else ("“", "”")
    lines = []
    in_fence = False
    for line in text.split("\n"):
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
            lines.append(line)
            continue
        if in_fence:
            lines.append(line)
            continue
        segments = line.split("`")
        # Even indexes are prose, odd ones sit between backticks. The tail
        # after an unbalanced backtick counts as code: unterminated code is
        # still code (same choice as the Rust twin).
        prose_indexes = [i for i in range(len(segments)) if i % 2 == 0]
        total = sum(segments[i].count('"') for i in prose_indexes)
        paired = total - total % 2
        seen = 0
        for i in prose_indexes:
            out = []
            for c in segments[i]:
                if c == '"' and seen < paired:
                    out.append(opening if seen % 2 == 0 else closing)
                    seen += 1
                else:
                    out.append(c)
            segments[i] = "".join(out)
        lines.append("`".join(segments))
    return "\n".join(lines)


def say_reply(args: argparse.Namespace) -> int:
    """Durably publish reply text before attempting synthesis or playback."""
    bus, envelope = reply_delivery_envelope(args)
    lease_id = lease_identifier(args.provider, args.session)
    owner = next((item for item in envelope.get("recipients", [])
                  if item.get("provider") == args.provider
                  and item.get("provider_session_id") == args.session
                  and item.get("lease_id") == lease_id
                  and item.get("bus") == str(bus)), None) if envelope else None
    historical_name = ((owner.get("name") or owner.get("audience")) if owner
                       else envelope.get("audience")) if envelope else None
    name = historical_name if historical_name and historical_name != "*" else args.name
    system = getattr(args, "system_reply", False)
    profile = ({"voice": "carina", "speed": 1.0, "provider": "xai"} if system
               else voice_profile(args.bridge_home, name))
    voice = args.voice or str(profile["voice"])
    speed = args.speed if args.speed is not None else float(profile["speed"])
    vendor = args.tts_vendor or str(profile.get("provider") or "xai")
    reply: dict[str, Any] = {
        "schema": AGENT_REPLY_SCHEMA, "kind": "agent_reply", "emitted_at": utc_now(),
        "reply_id": os.urandom(12).hex(), "name": name,
        "provider": args.provider, "provider_session_id": args.session,
        "lease_id": lease_identifier(args.provider, args.session),
        "text": typographic_quotes(args.say),
        "voice": voice, "speed": speed, "tts_vendor": vendor, "spoken": False,
        "association": "addressed" if envelope else "unsolicited",
        "delivery_id": args.reply_to,
    }
    if system:
        reply["system"] = True
    if envelope:
        if owner:
            reply["channel"] = owner.get("channel")
        for key in ("source_event_id", "utterance_id", "session_id", "occurrence_session_id",
                    "capture_epoch", "sample_start", "sample_end", "document_index",
                    "audience", "broadcast_id", "recipients", "message_id"):
            if key in envelope:
                reply[key] = envelope[key]
    receipt = publish_reply_event(bus, reply, bridge_root=args.bridge_home)
    remember_published_reply(args.bridge_home, bus, reply, receipt)
    emit(reply)
    if getattr(args, "text_only", False):
        return 0
    return speak_published_reply(args, bus, reply, os.urandom(12).hex(), automatic=True)


# =============================================================================
# § 13. Messages: Founder typed text and agent peer text
# =============================================================================


ATTACHMENT_MAX_BYTES = 50 * 1024 * 1024  # mirrors core/attachment.rs MAX_ATTACHMENT_BYTES
ATTACHMENT_MEDIA_TYPES = {
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif",
    ".webp": "image/webp", ".heic": "image/heic", ".pdf": "application/pdf",
    ".txt": "text/plain", ".md": "text/markdown", ".json": "application/json",
    ".csv": "text/csv", ".log": "text/plain",
}


def describe_attachment(raw: str) -> dict[str, Any]:
    """Pointer to a pasted file already stored by the app; the helper never copies it.

    The file must exist, be a regular readable file under the caller's home and
    fit the app's attachment limit. The pointer carries what a reader needs to
    open the file itself and to check it is the same bytes: absolute path, name,
    media type, size and sha256. ACK of the message is not proof the file was read.
    """
    path = Path(raw).expanduser()
    if not path.is_absolute():
        raise ValueError(f"attachment path must be absolute: {raw}")
    path = path.resolve(strict=False)
    home = Path.home().resolve(strict=False)
    if home not in path.parents:
        raise ValueError(f"attachment must live under the home directory: {path}")
    if not path.is_file():
        raise ValueError(f"attachment is not a regular file: {path}")
    size = path.stat().st_size
    if size <= 0:
        raise ValueError(f"attachment is empty: {path}")
    if size > ATTACHMENT_MAX_BYTES:
        raise ValueError(f"attachment exceeds {ATTACHMENT_MAX_BYTES} bytes: {path}")
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return {"path": str(path), "name": path.name,
            "media_type": ATTACHMENT_MEDIA_TYPES.get(path.suffix.lower(), "application/octet-stream"),
            "bytes": size, "sha256": digest.hexdigest()}


def attachment_pointer_lines(attachments: list[dict[str, Any]]) -> str:
    """Plain-text pointers so a reader without envelope parsing still sees the file."""
    lines = []
    for item in attachments:
        anchor = ""
        if "attached_at_seconds" in item:
            seconds = item["attached_at_seconds"]
            seconds = (int(seconds) if type(seconds) in (int, float)
                       and math.isfinite(seconds) and seconds >= 0 else 0)
            anchor = f" @ {seconds // 60}:{seconds % 60:02d}"
        lines.append(f"\n[attachment{anchor}] {item['name']} ({item['media_type']}, "
                     f"{item['bytes']} bytes): {item['path']}")
    return "".join(lines)


class UserTextPublicationUncertain(RuntimeError):
    """A journal write was attempted; retry can duplicate a delivered message."""


def binding_identity(channel: str, binding: Any) -> tuple[dict[str, Any] | None, str | None]:
    """Shape one audience binding into the owner block a publication carries.

    Returns ``(owner, refusal)``: ``invalid_binding`` for a digit outside 1-9 or
    an entry that is not an object, ``incomplete_binding`` when an identity
    field is missing. The owner is never consulted for liveness here.
    """
    if channel not in tuple(str(n) for n in range(1, 10)) or not isinstance(binding, dict):
        return None, "invalid_binding"
    provider, session = binding.get("provider"), binding.get("provider_session_id")
    audience, bus_name = binding.get("audience"), binding.get("bus")
    if not all(isinstance(value, str) and value for value in (provider, session, audience, bus_name)):
        return None, "incomplete_binding"
    bus = Path(bus_name).expanduser().resolve(strict=False)
    return {"provider": provider, "provider_session_id": session,
            "lease_id": lease_identifier(provider, session), "channel": channel,
            "audience": audience, "name": binding_display_name(binding), "bus": str(bus)}, None


def binding_display_name(binding: Any) -> str:
    """The name as the agent spelt it, falling back to the casefolded audience."""
    if isinstance(binding, dict):
        display = binding.get("display_name")
        if isinstance(display, str) and display.strip():
            return display.strip()
        audience = binding.get("audience")
        if isinstance(audience, str):
            return audience
    return ""


def owner_refusal(root: Path, owner: dict[str, Any]) -> str | None:
    """Why nobody can deliver to this bound owner right now.

    ``stale_lease``: no lease receipt matches the binding (the agent re-attached
    under another session or detached). ``not_listening``: the lease matches but
    no follower process is alive, the shape every binding has after that
    agent's host restarted. ``None`` means the owner can read what we publish.
    """
    lease = read_json(root / "leases" / f"{owner['lease_id']}.json") or {}
    if (lease.get("schema") != LEASE_SCHEMA or lease.get("lease_id") != owner["lease_id"]
            or lease.get("provider") != owner["provider"]
            or lease.get("provider_session_id") != owner["provider_session_id"]
            or lease.get("bus") != owner["bus"]):
        return "stale_lease"
    if not live_follower_pid(root, owner["lease_id"]):
        return "not_listening"
    return None


def note_skipped_broadcast_channel(
    channel: str, owner: dict[str, Any] | None, refusal: str,
) -> dict[str, Any]:
    """One receipt entry for a bound channel a channel-zero publication skipped.

    Channel zero means everyone who can hear: the words go to every reachable
    agent, and the receipt names each bound agent that was not reached with the
    reason, so a stale entry left behind by a restarted host costs nobody else
    the message. A single channel never skips: its one recipient is exactly who
    must receive the draft, so it keeps the hard refusal.
    """
    entry = {"channel": channel, "reason": refusal}
    if owner:
        entry.update({key: owner[key] for key in
                      ("audience", "name", "provider", "provider_session_id", "lease_id", "bus")})
    sys.stderr.write(f"x9bus: skipped {entry.get('name', '?')} (channel {channel}): "
                     f"{refusal.replace('_', ' ')}\n")
    return entry


def capture_attachment_is_committed(stage: dict[str, Any]) -> bool:
    """Require an exact decoded primary commit inside the bounded journal tail."""
    try:
        with GenerationFile(Path(stage["commit_bus"])) as handle:
            end = handle.size
            start = max(0, end - (64 << 20))
            stage_id = str(stage["stage_id"]).encode("ascii")
            commit_schema = CAPTURE_ATTACHMENT_COMMIT_SCHEMA.encode("ascii")

            def reverse_lines() -> Any:
                # Starting a forward decoder at an arbitrary byte boundary can
                # land on part N of an unrelated chunked record. Search newest
                # complete rows first and verify the candidate record itself.
                position, carry, trailing = end, b"", True
                while position > start:
                    width = min(256 << 10, position - start)
                    position -= width
                    handle.seek(position)
                    pieces = (handle.read(width) + carry).split(b"\n")
                    carry = pieces.pop(0)
                    if trailing and pieces:
                        pieces.pop()  # empty or incomplete row at the observed end
                        trailing = False
                    if len(carry) > 1024 * 1024:
                        raise ValueError("capture commit tail has an oversized row")
                    for raw in reversed(pieces):
                        if len(raw) > 1024 * 1024:
                            raise ValueError("capture commit tail has an oversized row")
                        yield raw
                if start == 0 and not trailing and carry:
                    yield carry

            chunks: list[dict[str, Any]] = []
            for raw in reverse_lines():
                if not chunks and stage_id not in raw and commit_schema not in raw:
                    continue
                parsed = parse_line(raw.decode("utf-8", errors="strict"))
                if parsed is None:
                    raise ValueError("invalid capture commit record")
                is_commit_chunk = (parsed.get("schema") == "codescribe.bus-chunk.v1"
                                   and isinstance(parsed.get("event"), dict)
                                   and parsed["event"].get("schema") == CAPTURE_ATTACHMENT_COMMIT_SCHEMA)
                if is_commit_chunk:
                    chunks.append(parsed)
                    if parsed.get("part") != 0:
                        continue
                    decoder = ChunkDecoder()
                    decoded = None
                    for chunk in reversed(chunks):
                        decoded = decoder.feed(chunk)
                    if decoder.pending or decoded is None:
                        raise ValueError("incomplete capture commit record")
                    chunks.clear()
                else:
                    if chunks:
                        raise ValueError("interrupted capture commit record")
                    decoded = parsed
                if (decoded.get("schema") == CAPTURE_ATTACHMENT_COMMIT_SCHEMA
                        and decoded.get("kind") == "capture_attachment_commit"
                        and all(decoded.get(key) == stage.get(key) for key in
                                ("stage_id", "session_id", "capture_epoch", "source_sequence", "commit_bus"))):
                    return True
            raise ValueError("capture attachment has no verified primary commit within 64 MiB")
    except (OSError, ValueError, KeyError, UnicodeError) as error:
        sys.stderr.write(f"bus-demux: capture attachment commit refused: {error}\n")
        return False


def stage_capture_attachment_command(args: argparse.Namespace) -> int:
    """The canonical append owner validates the live target under its append lease."""
    attachments = [describe_attachment(raw) for raw in args.attach_file]
    event = {
        "schema": CAPTURE_ATTACHMENT_SCHEMA, "kind": "capture_attachment",
        "stage_id": _identity(("capture-attachment", args.capture_session, args.capture_epoch,
                               args.capture_source_sequence, json.dumps(attachments, sort_keys=True))), "session_id": args.capture_session,
        "capture_epoch": args.capture_epoch, "source_sequence": args.capture_source_sequence,
        "attachments": attachments,
        "emitted_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="microseconds"),
    }
    try:
        receipt = publish_reply_event(args.bus, event, bridge_root=args.bridge_home)
    except (OSError, ValueError, RuntimeError) as error:
        # One bounded private diagnostic, not a delivery or transcript record.
        # Keep target coordinates, not attachment metadata or payload bytes.
        diagnostic = {
            "schema": "codescribe.capture-attachment-refusal.v1",
            "session_id": args.capture_session, "capture_epoch": args.capture_epoch,
            "source_sequence": args.capture_source_sequence, "stage_id": event["stage_id"],
            "emitted_at": event["emitted_at"], "reason": str(error)[-4096:],
        }
        try:
            atomic_json(args.bridge_home / "runtime" / "capture-attachment-last-refusal.json", diagnostic)
        except OSError as diagnostic_error:
            sys.stderr.write(f"x9bus: attachment diagnostic unavailable: {diagnostic_error}\n")
        raise
    emit({"kind": "capture_attachment_staged", "stage_id": event["stage_id"],
          "session_id": args.capture_session, "capture_epoch": args.capture_epoch,
          "source_sequence": args.capture_source_sequence, "source": receipt})
    return 0


def validate_user_reply_reference(value: Any) -> dict[str, str]:
    # Refusals name the offending field: one opaque message for seven distinct
    # conditions made the 2026-10-28 composer refusal undiagnosable from the UI.
    if not isinstance(value, dict):
        raise ValueError("invalid user reply reference: not an object")
    if set(value) != {"message_id", "author", "text"}:
        raise ValueError(
            f"invalid user reply reference: keys {sorted(map(str, value))!r}"
            " != ['author', 'message_id', 'text']")
    identity, author, text = value["message_id"], value["author"], value["text"]
    if not isinstance(identity, str) or not identity:
        raise ValueError("invalid user reply reference: message_id empty or not a string")
    if len(identity.encode("utf-8")) > 512:
        raise ValueError("invalid user reply reference: message_id over 512 bytes")
    if any(ord(c) < 32 or ord(c) == 127 for c in identity):
        raise ValueError("invalid user reply reference: message_id has control characters")
    if not isinstance(author, str) or not author.strip():
        raise ValueError("invalid user reply reference: author empty or not a string")
    if len(author) > 128:
        raise ValueError("invalid user reply reference: author over 128 characters")
    if any(ord(c) < 32 or ord(c) == 127 for c in author):
        raise ValueError("invalid user reply reference: author has control characters")
    if not isinstance(text, str):
        raise ValueError("invalid user reply reference: text not a string")
    if len(text) > 512:
        raise ValueError(
            f"invalid user reply reference: text {len(text)} code points over 512"
            " (grapheme-truncated previews can exceed the code-point cap)")
    return {"message_id": identity, "author": author, "text": text}


def sync_selection_owners(raw: str | None, bindings: dict[str, Any], root: Path,
                          recipient: dict[str, Any]) -> list[dict[str, Any]]:
    """Resolve optional CC context against exact bindings without selecting targets."""
    if raw is None:
        return []
    if len(raw.encode("utf-8")) > 16384:
        raise ValueError("Sync co-addresses exceed the metadata limit")
    members = json.loads(raw)
    fields = {"channel", "provider", "provider_session_id", "lease_id"}
    if not isinstance(members, list) or len(members) > 8:
        raise ValueError("invalid Sync co-addresses")
    resolved = []
    seen = set()
    for member in members:
        if (not isinstance(member, dict) or set(member) != fields
                or any(not isinstance(value, str) or not value or len(value) > 512
                       or any(not character.isprintable() for character in value)
                       for value in member.values())
                or len(member["channel"]) != 1 or member["channel"] not in "123456789"
                or re.fullmatch(r"[0-9a-f]{32}", member["lease_id"]) is None):
            raise ValueError("invalid Sync co-address")
        owner, refusal = binding_identity(member["channel"], bindings.get(member["channel"]))
        if (refusal is not None
                or owner["provider"] != provider_token(member["provider"])
                or owner["provider_session_id"] != member["provider_session_id"]
                or owner["lease_id"] != member["lease_id"]):
            continue
        identity = tuple(owner[key] for key in ("provider", "provider_session_id", "lease_id"))
        if (identity == tuple(recipient[key] for key in ("provider", "provider_session_id", "lease_id"))
                or identity in seen or owner_refusal(root, owner) is not None):
            continue
        seen.add(identity)
        resolved.append(owner)
    return sorted(resolved, key=lambda owner: owner["channel"])


def send_text_command(args: argparse.Namespace) -> int:
    """Publish user text to every reachable owner of channel zero, or one exact owner."""
    raw_reply = getattr(args, "user_reply_to", None)
    user_reply = validate_user_reply_reference(json.loads(raw_reply)) if raw_reply is not None else None
    attachments = [describe_attachment(raw) for raw in (getattr(args, "attach_file", None) or [])]
    root = args.bridge_home
    broadcast = str(args.channel) == "0"
    raw_also_sent_to = getattr(args, "also_sent_to", None)
    if broadcast and raw_also_sent_to is not None:
        raise ValueError("Sync co-addresses require one exact recipient")
    path = root / AUDIENCE_BINDING_FILENAME
    with path.with_suffix(".lock").open("a+b") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_SH)
        state = read_json(path) or {}
        bindings = state.get("bindings")
        if state.get("schema") != AUDIENCE_BINDING_SCHEMA or not isinstance(bindings, dict):
            raise ValueError("channel bindings unavailable; draft retained")
        selected = sorted(bindings.items()) if broadcast else [(str(args.channel), bindings.get(str(args.channel)))]
        owners = []
        skipped = []
        for channel, binding in selected:
            owner, refusal = binding_identity(channel, binding)
            refusal = refusal or owner_refusal(root, owner)
            if refusal is not None:
                if broadcast:
                    skipped.append(note_skipped_broadcast_channel(channel, owner, refusal))
                    continue
                raise ValueError({
                    "invalid_binding": "invalid channel binding; draft retained",
                    "incomplete_binding": "incomplete channel binding; draft retained",
                }.get(refusal, "channel was rebound or its agent is not listening; draft retained"))
            if not broadcast and (args.lease != owner["lease_id"] or args.provider != owner["provider"]
                    or args.session != owner["provider_session_id"]
                    or str(args.bus.expanduser().resolve(strict=False)) != owner["bus"]):
                raise ValueError("selected conversation owner no longer matches")
            owners.append(owner)
        if not owners:
            raise ValueError("no agents are listening; draft retained" if skipped
                             else "no agents are bound; draft retained")
        also_sent_to = sync_selection_owners(raw_also_sent_to, bindings, root, owners[0])
        text = sys.stdin.buffer.read(65537)
        if len(text) > 65536:
            raise ValueError("message exceeds 64 KiB; draft retained")
        text = text.decode("utf-8")
        if not text.strip() and not attachments:
            raise ValueError("empty message")
        if attachments:
            text = text.rstrip() + attachment_pointer_lines(attachments)
            if len(text.encode("utf-8")) > 65536:
                raise ValueError("message with attachment pointers exceeds 64 KiB; draft retained")
        raw_message_id = getattr(args, "message_id", None)
        if raw_message_id is not None and not re.fullmatch(r"[0-9a-f]{24}", str(raw_message_id)):
            raise ValueError("message id must be 24 lowercase hex characters")
        identity = str(raw_message_id) if raw_message_id else os.urandom(12).hex()
        emitted = datetime.datetime.fromtimestamp(time.time(), datetime.timezone.utc)
        emitted_at = emitted.isoformat(timespec="microseconds")
        hold_seconds = getattr(args, "hold_seconds", 0) or 0
        if type(hold_seconds) is not int or not 0 <= hold_seconds <= 4294967295:
            raise ValueError("hold seconds must be an unsigned 32-bit integer")
        hold = ({"hold_until": (emitted + datetime.timedelta(seconds=hold_seconds)).isoformat(timespec="microseconds")}
                if hold_seconds else {})
        receipts = []
        recipient_receipts = []
        policies = {owner["lease_id"]: agent_broadcast_policy(
            root, owner["provider"], owner["provider_session_id"], Path(owner["bus"])) for owner in owners}
        # Channel zero: every copy carries the list of owners it was sent to,
        # the same stamp a peer broadcast writes, so a reader tells "sent to
        # as and hania" from "sent to everyone" without consulting bindings.
        # Owners with channel zero off still get their copy (their reader
        # records the skip) but are not on the list.
        sent_to = ([{"name": owner.get("name") or owner["audience"], "channel": owner["channel"]}
                    for owner in owners if policies[owner["lease_id"]] != "off"]
                   if broadcast else None)
        # Keep the selected binding alive until its durable append completes.
        # A takeover must not retire that owner between admission and publication.
        for owner in owners:
            event = {"schema": AGENT_USER_MESSAGE_SCHEMA, "kind": "agent_user_message",
                     **owner, **hold, "message_id": identity, "source_event_id": identity,
                     "source": "typed", "text": text, "emitted_at": emitted_at,
                     "sender": dict(FOUNDER_SENDER), "recipients": [owner]}
            if user_reply is not None:
                event["user_reply_to"] = user_reply
            if also_sent_to:
                event["also_sent_to"] = also_sent_to
                event["also_sent_to_basis"] = "sync_selection"
            if attachments:
                event["attachments"] = attachments
            if broadcast:
                event["origin_channel"] = "0"
                event["target"] = {"mode": "broadcast", "channel": "0", "recipients": list(sent_to)}
            try:
                receipt = publish_reply_event(Path(owner["bus"]), event, bridge_root=root)
                if (any(type(receipt.get(key)) is not int or receipt[key] < 0
                        for key in ("stream_dev", "stream_inode", "offset", "length"))
                        or not 0 < receipt["length"] <= REPLY_READ_LIMIT
                        or not isinstance(receipt.get("stream_id"), str) or not receipt["stream_id"]):
                    raise ValueError("publication has no durable receipt; do not automatically resend")
            except (OSError, ValueError, RuntimeError) as error:
                raise UserTextPublicationUncertain("Some recipients may already have received this message; check receipts before resending.") from error
            receipts.append(receipt)
            recipient_receipts.append({**owner, **hold, "source": receipt,
                "broadcast": policies[owner["lease_id"]]})
    if broadcast:
        # The publisher's own record of the admitted list: receipt_state reads
        # it even when no recipient's reader was alive to leave a file.
        record_sent_receipt(root, identity, sent_to, bus=None, at=emitted_at)
    emit({"kind": "message_published", **hold, "message_id": identity, "source": receipts[0], "sources": receipts,
          "recipients": recipient_receipts, "skipped": skipped})
    return 0


def delivery_control_sources(root: Path, owner: dict[str, Any]) -> Iterator[dict[str, Any]]:
    """Read the follower's retained messages and only its unread journal tail.

    The lease is the owner of held/delivered state. Replaying every historical
    generation here made a click five seconds before expiry arrive too late.
    The unread tail also admits controls before the follower has parked a new
    message, without inventing a second index or changing its cursor.
    """
    state = read_json(root / "leases" / f"{owner['lease_id']}.json") or {}
    identity_keys = ("provider", "provider_session_id", "lease_id", "bus")
    if state.get("schema") != LEASE_SCHEMA or any(state.get(key) != owner[key] for key in identity_keys):
        raise ValueError("selected conversation owner no longer matches")
    held = state.get("held", {})
    pending = state.get("pending", [])
    cursor = state.get("cursor")
    if not isinstance(held, dict) or not isinstance(pending, list) or type(cursor) is not int or cursor < 0:
        raise ValueError("invalid held delivery checkpoint")
    for handed_over, rows in ((False, held.values()), (True, pending)):
        for payload in rows:
            if not isinstance(payload, dict) or any(payload.get(key) != owner[key] for key in identity_keys):
                raise ValueError("invalid held delivery owner")
            if payload.get("kind") not in TERMINAL_KINDS:
                continue
            yield {**payload, "schema": payload.get("producer_schema", payload.get("schema"))}
            if handed_over or payload.get("hold_released"):
                yield {"schema": DELIVERY_CONTROL_SCHEMA, "kind": "release",
                       "identity": held_identity(payload), "session_id": payload.get("session_id"),
                       "lease_id": owner["lease_id"]}
    # A closing snapshot may be checkpointed before its channel boundary.
    # Resume the same normalizer as the follower, so that boundary can seal
    # the retained document without replaying already consumed generations.
    def admitted(row: dict[str, Any]) -> bool:
        return channel_event_admitted(row, **{key: owner[key] for key in identity_keys})

    documents = state.get("unclosed_channel_messages", {})
    if (not isinstance(documents, dict)
            or len(documents) > EvidenceNormalizer.MAX_TRACKED_SESSIONS
            or any(not isinstance(document, dict)
                or document.get("session_id") != session
                or channel_of_session(session) is None
                or document.get("message_id") != channel_message_identity(session)
                or document.get("status") not in LIVE_STATUSES
                or document.get("producer_schema") != EVIDENCE_SCHEMA
                or not isinstance(document.get("text"), str)
                or not isinstance(document.get("occurrences"), list)
                or any(not isinstance(item, dict) for item in document["occurrences"])
                or not admitted(document) for session, document in documents.items())):
        raise ValueError("invalid unclosed delivery checkpoint")
    normalizer = EvidenceNormalizer()
    refusals = state.get("channel_publication_refusals", {})
    if not isinstance(refusals, dict):
        raise ValueError("invalid publication refusal checkpoint")
    normalizer.restore_publication_refusals([
        receipt for receipt in refusals.values() if isinstance(receipt, dict) and admitted(receipt)
    ])
    normalizer.restore_channel_documents(list(documents.values()))
    normalizer.restore_channel_documents([
        payload for payload in [*held.values(), *pending] if payload.get("status") == SEALED
    ])
    with GenerationFile(Path(owner["bus"])) as handle:
        if cursor > handle.size:
            raise ValueError("held delivery checkpoint exceeds journal")
        handle.seek(cursor)
        while raw := handle.readline():
            if not raw.endswith(b"\n"):
                # The append owner may still be writing this last record.
                # Do not interpret its partial bytes or rewind the checkpoint.
                break
            yield from normalized_revision_events(
                raw.decode("utf-8", errors="strict"), normalizer, admit_row=admitted)


def delivery_control_command(args: argparse.Namespace) -> int:
    kind, identity = next((kind, getattr(args, kind)) for kind in ("revise", "withdraw", "release")
                          if getattr(args, kind, None) is not None)
    if not isinstance(identity, str) or not identity.strip() or len(identity) > 256:
        raise ValueError("invalid held message identity")
    root = args.bridge_home
    path = root / AUDIENCE_BINDING_FILENAME
    broadcast = args.channel == "0"
    with path.with_suffix(".lock").open("a+b") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_SH)
        state = read_json(path) or {}
        bindings = state.get("bindings")
        if state.get("schema") != AUDIENCE_BINDING_SCHEMA or not isinstance(bindings, dict):
            raise ValueError("channel bindings unavailable")
        owners = []
        skipped = []
        offline = set()
        for channel, binding in sorted(bindings.items()):
            bound, refusal = binding_identity(channel, binding)
            if bound is None:
                if broadcast:
                    skipped.append(note_skipped_broadcast_channel(channel, bound, refusal))
                    continue
                raise ValueError("invalid channel binding" if refusal == "invalid_binding"
                                 else "incomplete channel binding")
            owner = {key: value for key, value in bound.items() if key != "name"}
            if not broadcast and (owner["provider"] != args.provider
                    or owner["provider_session_id"] != args.session
                    or owner["bus"] != str(args.bus.expanduser().resolve(strict=False))
                    or args.channel is not None and args.channel != channel):
                continue
            refusal = owner_refusal(root, owner)
            if broadcast and refusal == "not_listening":
                # A reader stopping does not remove its original held copy.
                # Inspect its same-owner checkpoint and tail before deciding
                # whether it belongs to this control's frozen audience.
                offline.add(owner["lease_id"])
            elif refusal is not None:
                if broadcast:
                    skipped.append(note_skipped_broadcast_channel(channel, bound, refusal))
                    continue
                raise ValueError("selected conversation owner no longer matches")
            if not broadcast and args.lease is not None and args.lease != owner["lease_id"]:
                raise ValueError("selected conversation owner no longer matches")
            if owner not in owners:
                owners.append(owner)
        if not owners:
            raise ValueError("no agents are listening" if skipped else "no matching agent conversation")
        text = None
        if kind == "revise":
            raw = sys.stdin.buffer.read(65537)
            if len(raw) > 65536:
                raise ValueError("revision exceeds 64 KiB")
            text = raw.decode("utf-8")
            if not text.strip():
                raise ValueError("empty revision")
        control_id = os.urandom(12).hex()
        plans = []
        for owner in owners:
            target = {}
            source_identity = identity
            voice_sessions: set[str] = set()
            deadline: float | None = None
            matched = False
            releases: list[tuple[str, Any]] = []
            for source in delivery_control_sources(root, owner):
                if source and source.get("schema") == DELIVERY_CONTROL_SCHEMA:
                    if source.get("kind") == "release" and source.get("lease_id") == owner["lease_id"]:
                        releases.append((str(source.get("identity", "")), source.get("session_id")))
                    continue
                if source and source.get("schema") in (AGENT_USER_MESSAGE_SCHEMA, CLEAN_SCHEMA, EVIDENCE_SCHEMA):
                    key = "message_id" if source["schema"] == AGENT_USER_MESSAGE_SCHEMA else "utterance_id"
                    if str(source.get(key, "")) == identity or (key == "utterance_id" and source.get("session_id") == identity):
                        matched = True
                        deadline = hold_timestamp(source.get("hold_until")) or deadline
                        if key == "message_id":
                            target = {key: source[key]}
                            continue
                        if source.get("session_id"):
                            target["session_id"] = source["session_id"]
                            voice_sessions.add(source["session_id"])
                        if source.get(key) is not None:
                            target[key] = source[key]
                            source_identity = str(source[key])
            if len(voice_sessions) > 1:
                raise ValueError("voice identity is ambiguous; select its capture session")
            if not matched:
                if broadcast:
                    skipped.append(note_skipped_broadcast_channel(
                        owner["channel"], {**owner, "name": owner.get("name") or owner["audience"]},
                        "not_listening" if owner["lease_id"] in offline else "not_held"))
                    continue
                raise ValueError("message is no longer held by this conversation")
            # A release already handed the message over; nothing is held any more.
            # Voice captures reuse numeric labels, so a release counts only for the
            # capture session it names, as the follower's control_delivery matches it.
            released = any(
                label in (identity, source_identity)
                and (not session or not target.get("session_id") or session == target["session_id"])
                for label, session in releases)
            # The follower hands a held row over at its deadline without waiting
            # for controls; a control written after that would report a withdraw
            # or revision the agent never sees. Refuse it while it can still be said.
            if kind != "release" and (released or deadline is not None
                    and time.time() >= deadline - HOLD_CONTROL_MARGIN_SECONDS):
                raise ValueError("message already delivered; it can no longer be changed")
            plans.append((owner, target, source_identity))
        if not plans:
            raise ValueError("message is no longer held by any listening agent")
        receipts = []
        for owner, target, source_identity in plans:
            event = {"schema": DELIVERY_CONTROL_SCHEMA, "kind": kind, **owner, **target,
                     "identity": source_identity, "control_id": control_id, "emitted_at": utc_now()}
            if broadcast:
                event["origin_channel"] = "0"
            if text is not None:
                event["text"] = text
            source = publish_reply_event(Path(owner["bus"]), event, bridge_root=root)
            receipts.append({**owner, "source": source})
        if kind != "release":
            # The append receipt is not the agent's view: a control that lands after
            # the follower handed the row over is ignored there. Report success only
            # once every owner's follower has applied this control.
            waiting = [owner["lease_id"] for owner, _, _ in plans]
            confirm_by = time.monotonic() + HOLD_CONTROL_CONFIRM_SECONDS
            while True:
                waiting = [lease for lease in waiting
                           if not held_control_applied(root, lease, kind, control_id, text)]
                if not waiting or time.monotonic() >= confirm_by:
                    break
                time.sleep(0.1)
            if waiting:
                raise ValueError(
                    f"held control recorded but not confirmed by {len(waiting)} of {len(plans)} "
                    "agent readers; delivery state is uncertain, check receipts before retrying")
    emit({"kind": "delivery_control_published", "control_kind": kind, "identity": identity,
          "control_id": control_id, "recipients": receipts, "skipped": skipped})
    return 0


def held_control_applied(root: Path, lease_id: str, kind: str, control_id: str,
                         text: str | None = None) -> bool:
    """True once the lease's follower has applied this withdraw or revision.

    Promotion strips `hold_controls`, so a revision applied just before its
    deadline is also recognized by the handed-over row carrying its text.
    """
    lease = read_json(root / "leases" / f"{lease_id}.json") or {}
    if kind == "withdraw":
        receipts = lease.get("withdrawn_held")
        return isinstance(receipts, dict) and any(
            isinstance(row, dict) and row.get("control_id") == control_id for row in receipts.values())
    held = lease.get("held")
    pending = lease.get("pending")
    rows = [*(held.values() if isinstance(held, dict) else []), *(pending if isinstance(pending, list) else [])]
    return any(isinstance(row, dict) and (control_id in (row.get("hold_controls") or [])
               or text is not None and row.get("hold_until") is not None and row.get("text") == text)
               for row in rows)


def send_peer_command(args: argparse.Namespace) -> int:
    """Publish one agent-authored text message to a peer mailbox or channel 0.

    The wire shape is an agent reply — the canonical publisher's only
    agent-authored text lane — extended with explicit peer routing: `peer_to`
    names the one recipient of each per-bus copy, `sender` carries the
    authoring lease, and the top-level `channel` records the origin ("0" for
    a broadcast, the target's digit for a direct). Followers admit it as a
    "message" delivery with state_change_allowed=False.

    A broadcast (`--to 0`) writes one copy per bound peer bus, excluding the
    sender's own lease; each copy shares one message identity, so a reader
    bound to several channels still dedupes it within its lease.
    """
    root = args.bridge_home
    lease_id = lease_identifier(args.provider, args.session)
    lease = read_json(root / "leases" / f"{lease_id}.json") or {}
    if (lease.get("schema") != LEASE_SCHEMA or lease.get("lease_id") != lease_id
            or lease.get("provider") != args.provider
            or lease.get("provider_session_id") != args.session):
        raise ValueError("sender has no lease here; attach before sending")
    sender_name = lease.get("name")
    if not isinstance(sender_name, str) or not sender_name:
        raise ValueError("sender lease has no attached name")
    text = typographic_quotes(args.send)
    if not text.strip():
        raise ValueError("empty message")
    if len(text.encode("utf-8")) > 65536:
        raise ValueError("message exceeds 64 KiB")
    target = args.to
    path = root / AUDIENCE_BINDING_FILENAME
    with path.with_suffix(".lock").open("a+b") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_SH)
        state = read_json(path) or {}
        bindings = (state.get("bindings")
                    if state.get("schema") == AUDIENCE_BINDING_SCHEMA else None)
        is_founder_target = target.casefold() in ("10", "founder")
        if not is_founder_target and (not isinstance(bindings, dict) or not bindings):
            raise ValueError("no channel bindings exist")
        rows: list[tuple[str, dict[str, Any], str]] = []
        sender_channel = None
        lease_display = lease.get("display_name") if isinstance(lease.get("display_name"), str) else None
        sender_display = None
        for channel, binding in sorted((bindings or {}).items()):
            if not isinstance(binding, dict):
                continue
            owner_lease = lease_identifier(str(binding.get("provider") or ""),
                                           str(binding.get("provider_session_id") or ""))
            if owner_lease == lease_id:
                sender_channel = str(channel)
                sender_display = sender_display or binding_display_name(binding) or None
            rows.append((str(channel), binding, owner_lease))
        identity = os.urandom(12).hex()
        sender = {"name": sender_name, "provider": args.provider,
                  "provider_session_id": args.session, "lease_id": lease_id,
                  "channel": sender_channel,
                  "display_name": sender_display or lease_display or sender_name}
        if is_founder_target:
            bus = (root / "buses" / "channel-10.jsonl").resolve(strict=False)
            addressed = {"mode": "direct", "to": "10", "channel": "10",
                         "recipients": [{"name": "founder", "channel": "10"}]}
            event = {"schema": AGENT_REPLY_SCHEMA, "kind": "agent_reply",
                     "emitted_at": utc_now(), "reply_id": identity,
                     "message_id": identity, "source_event_id": identity,
                     "name": sender_name,
                     "provider": args.provider,
                     "provider_session_id": args.session, "lease_id": lease_id,
                     "text": text, "spoken": False, "association": "unsolicited",
                     "delivery_id": None, "peer_to": "founder",
                     "channel": "10", "sender": sender, "recipients": [],
                     "target": addressed}
            receipt = publish_reply_event(bus, event, bridge_root=root)
            remember_published_reply(root, bus, event, receipt)
            deliveries = [{"peer": "founder", "channel": "10",
                           "follower_live": False, "broadcast": "off",
                           "source": receipt}]
            emit({"kind": "peer_message_published", "message_id": identity,
                  "origin_channel": "10", "sender": sender_name,
                  "target": addressed, "recipients": deliveries})
            return 0
        if target == "0":
            selected = [(channel, binding) for channel, binding, owner_lease in rows
                        if owner_lease != lease_id]
            if not selected:
                raise ValueError("no other agent is bound to any channel")
        elif len(target) == 1 and target in "123456789":
            # A channel digit names one session, even when two share a name.
            selected = [(channel, binding) for channel, binding, owner_lease in rows
                        if channel == target and owner_lease != lease_id]
            if not selected:
                raise ValueError(f"no other agent is bound to channel {target}")
        else:
            # A name reaches every other session bound to it (two Andrzej
            # sessions on channels 3 and 4 both get it), never just the first.
            selected = [(channel, binding) for channel, binding, owner_lease in rows
                        if str(binding.get("audience") or "").casefold() == target.casefold()
                        and owner_lease != lease_id]
            if not selected:
                raise ValueError(f"no other channel is bound to the name {target!r}")
        # Every copy carries the original address and the audience frozen at
        # sending, so a recipient tells a channel-0 broadcast from a message to
        # it alone. `peer_to` stays the routing key of one copy and
        # `recipients` that copy's admitted owner.
        audience_at_send = []
        for channel, binding in selected:
            if target == "0" and agent_broadcast_policy(
                    root, provider_token(str(binding.get("provider") or "")),
                    str(binding.get("provider_session_id") or ""),
                    Path(str(binding.get("bus") or "")).expanduser()) == "off":
                continue  # Channel 0 unticked: this agent never receives broadcasts.
            audience_at_send.append({"name": binding_display_name(binding) or binding.get("audience"),
                                     "audience": binding.get("audience"), "channel": channel})
        addressed = ({"mode": "broadcast", "channel": "0", "recipients": audience_at_send}
                     if target == "0" else
                     {"mode": "direct", "to": target.casefold(), "recipients": audience_at_send})
        deliveries: list[dict[str, Any]] = []
        for channel, binding in selected:
            origin = "0" if target == "0" else channel
            owner_lease = lease_identifier(str(binding.get("provider") or ""),
                                           str(binding.get("provider_session_id") or ""))
            audience = binding.get("audience")
            if not isinstance(audience, str) or not audience:
                raise ValueError(f"channel {channel} has no audience")
            bus = Path(str(binding.get("bus") or "")).expanduser().resolve(strict=False)
            owner = {"provider": provider_token(str(binding.get("provider") or "")),
                     "provider_session_id": binding.get("provider_session_id"),
                     "lease_id": owner_lease, "channel": channel,
                     "audience": audience, "name": audience, "bus": str(bus)}
            event = {"schema": AGENT_REPLY_SCHEMA, "kind": "agent_reply",
                     "emitted_at": utc_now(), "reply_id": identity,
                     # source_event_id keys the delivery phase (enrich), so two
                     # peer messages never collapse into one delivery identity.
                     "message_id": identity, "source_event_id": identity,
                     "name": sender_name,
                     "provider": args.provider,
                     "provider_session_id": args.session, "lease_id": lease_id,
                     "text": text, "spoken": False, "association": "unsolicited",
                     "delivery_id": None, "peer_to": audience,
                     "channel": origin, "sender": sender, "recipients": [owner],
                     "target": addressed}
            receipt = publish_reply_event(bus, event, bridge_root=root)
            remember_published_reply(root, bus, event, receipt)
            deliveries.append({"peer": audience, "channel": channel,
                               "follower_live": bool(live_follower_pid(root, owner_lease)),
                               "broadcast": agent_broadcast_policy(root, owner["provider"], owner["provider_session_id"], bus),
                               "source": receipt})
    if target == "0":
        record_sent_receipt(root, identity, audience_at_send, bus=lease.get("bus"), at=utc_now())
    emit({"kind": "peer_message_published", "message_id": identity,
          "origin_channel": "0" if target == "0" else deliveries[0]["channel"],
          "sender": sender_name, "target": addressed, "recipients": deliveries})
    return 0


# =============================================================================
# § 14. Channel bindings and session handover
# =============================================================================


def follower_pidfile(root: Path, lease_id: str) -> Path:
    return root / "runtime" / "followers" / f"{lease_id}.pid"


def live_follower_pid(root: Path, lease_id: str) -> int | None:
    """Live follower pid for a lease; heartbeat freshness never proves death.

    A manually started follower has no pidfile but still owns the lease lock;
    spawning next to it would only produce a child that loses the lock and
    dies. Its recorded live process counts even when its heartbeat is stale.
    """
    value = read_json(follower_pidfile(root, lease_id))
    pid = value.get("pid") if isinstance(value, dict) else None
    if isinstance(pid, int) and process_is_alive(pid):
        return pid
    state = read_json(root / "leases" / f"{lease_id}.json")
    if isinstance(state, dict):
        lease_pid = state.get("pid")
        if (
            isinstance(lease_pid, int)
            and process_is_alive(lease_pid)
        ):
            return lease_pid
    return None


def lifecycle_paths(root: Path, lease_id: str) -> tuple[Path, Path]:
    base = root / "runtime" / "followers" / lease_id
    return base.with_suffix(".lifecycle.json"), base.with_suffix(".lifecycle.lock")


def watch_record_path(root: Path, lease_id: str) -> Path:
    return (root / "runtime" / "followers" / lease_id).with_suffix(".watch.json")


@contextlib.contextmanager
def listener_lifecycle(root: Path, lease_id: str) -> Iterator[dict[str, Any]]:
    """The loss streak's only writer: one lock, written back only on change.

    Lifecycle state is diagnostics and recovery bookkeeping. It never holds a
    transcript, a delivery or a cursor; the lease stays the mailbox authority.
    """
    path, lock_path = lifecycle_paths(root, lease_id)
    lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with open(lock_path, "a+b") as lock:
        os.fchmod(lock.fileno(), 0o600)
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        state = read_json(path)
        if path.exists() and (not isinstance(state, dict)
                              or state.get("schema") != LIFECYCLE_SCHEMA
                              or state.get("lease_id") != lease_id):
            raise OSError("listener lifecycle state is unreadable; preserved")
        state = state or {"schema": LIFECYCLE_SCHEMA, "lease_id": lease_id,
                          "consecutive_losses": 0, "suspended": False, "losses": []}
        before = json.dumps(state, sort_keys=True)
        yield state
        if json.dumps(state, sort_keys=True) != before:
            state["updated_at"] = utc_now()
            atomic_json(path, state)


def reset_listener_streak(root: Path, lease_id: str, reason: str) -> None:
    """A received message or an explicit attach ends the loss streak."""
    current = read_json(lifecycle_paths(root, lease_id)[0])
    if not current or (not current.get("consecutive_losses") and not current.get("suspended")):
        return
    try:
        with listener_lifecycle(root, lease_id) as state:
            state.update(consecutive_losses=0, suspended=False, reset_at=utc_now(), reset_by=reason)
    except OSError:
        pass  # Bookkeeping never blocks a delivery or an attachment.


def lifecycle_message_received(root: Path, lease_id: str) -> None:
    reset_listener_streak(root, lease_id, "message_received")


def follower_command(root: Path, *, provider: str, session: str, name: str, channel: str,
                     bus: str, wakeup: str, on_seal: str | None,
                     workspace: str | None = None, display_name: str | None = None) -> list[str]:
    _, events_path = follower_paths(root, lease_identifier(provider, session))
    command = [sys.executable, os.path.abspath(__file__),
               "--bus", bus, "--bridge-home", str(root.resolve()),
               "--provider", provider, "--session", session,
               "--name", name, "--drafts", "--follow", "--coalesce",
               "--follower-events", str(events_path),
               "--follower-channel", str(channel),
               "--wakeup", wakeup]
    if on_seal:
        command += ["--on-seal", on_seal]
    if workspace is not None:
        command += ["--follower-workspace", workspace]
    if display_name:
        command += ["--display-name", display_name]
    return command


def launch_follower(root: Path, command: list[str]) -> Any:
    """Start one detached follower writing the lease's log and error files."""
    import subprocess

    lease_id = lease_identifier(command[command.index("--provider") + 1],
                                command[command.index("--session") + 1])
    log_path, _ = follower_paths(root, lease_id)
    log_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with contextlib.ExitStack() as outputs:
        handles = []
        for path in (log_path, log_path.with_suffix(".errors.log")):
            # os.open keeps the 0o600 creation atomic; the descriptor is owned
            # by the handle from fdopen on, and closed here if fdopen refuses.
            descriptor = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
            try:
                handle = outputs.enter_context(os.fdopen(descriptor, "ab"))
            except Exception:
                os.close(descriptor)
                raise
            os.fchmod(handle.fileno(), 0o600)
            handles.append(handle)
        return subprocess.Popen(command, stdin=subprocess.DEVNULL,
                                stdout=handles[0], stderr=handles[1], start_new_session=True)


def confirm_follower(root: Path, lease_id: str, session: str, bus: str,
                     child: Any, configuration: dict[str, Any]) -> None:
    """Record the child and wait until it verifiably owns the lease."""
    log_path, events_path = follower_paths(root, lease_id)
    errors_path = log_path.with_suffix(".errors.log")
    lease_path = root / "leases" / f"{lease_id}.json"
    atomic_json(follower_pidfile(root, lease_id), {
        "lease_id": lease_id, "pid": child.pid, "started_at": utc_now(),
        "configuration": configuration,
    })
    deadline = time.monotonic() + 5.0
    stage = "lease_not_ready"
    while time.monotonic() < deadline:
        if child.poll() is not None:
            raise OSError(f"follower exited during startup (follower_child_exit: {child.returncode}); see {errors_path}")
        state = read_json(lease_path) or {}
        expected = {"schema": LEASE_SCHEMA, "pid": child.pid, "lease_id": lease_id,
                    "active": True, "bus": bus}
        mismatched = next((key for key, value in expected.items() if state.get(key) != value), None)
        if mismatched:
            stage = "lease_" + mismatched + "_not_ready"
        elif not events_path.exists():
            stage = "events_file_missing"
        elif not verified_follower(root, lease_id, session, child.pid):
            stage = "follower_identity_unverified"
        elif child.poll() is None:
            return
        else:
            stage = "child_exit_check"
        time.sleep(0.1)
    probe = probe_process_identity(child.pid)
    reason = probe["error"] or stage
    raise OSError(f"follower readiness timed out: {reason}; see {errors_path}")


def recover_follower(root: Path, provider: str, session: str) -> dict[str, Any]:
    """Restore one unexpectedly lost follower on its own lease, at most once.

    Runs under the binding lock in the order attach, detach and archive use,
    so a handover in progress finishes first and is observed, never raced.
    The channel binding is the only proof that this session still intends to
    listen: detach, archive and takeover remove or replace it, and nothing
    without it is revived. The replacement resumes the same lease, cursor and
    unread mailbox; nothing is acknowledged, resubmitted or replayed here.
    """
    provider = provider_token(provider)
    lease_id = lease_identifier(provider, session)
    report: dict[str, Any] = {"schema": LIFECYCLE_NOTICE_SCHEMA, "kind": "listener_lifecycle",
                              "lease_id": lease_id, "provider": provider,
                              "provider_session_id": session}
    lease_path = root / "leases" / f"{lease_id}.json"
    with channel_bindings(root) as bindings:
        owned = sorted((slot, entry) for slot, entry in bindings.items()
                       if isinstance(entry, dict) and entry.get("provider") == provider
                       and entry.get("provider_session_id") == session)
        if not owned:
            return {**report, "event": "listener_ended",
                    "reason": "this session owns no channel; detached or handed over"}
        slot, entry = owned[0]
        report.update(channel=str(slot), name=entry.get("audience"))
        pid = live_follower_pid(root, lease_id)
        if pid is not None:
            return {**report, "event": "alive", "follower_pid": pid}
        descriptor = os.open(root / "leases" / f"{lease_id}.lock", os.O_RDWR | os.O_CREAT, 0o600)
        try:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return {**report, "event": "busy"}
            fcntl.flock(descriptor, fcntl.LOCK_UN)
        finally:
            os.close(descriptor)
        lease_state = read_json(lease_path)
        if (not isinstance(lease_state, dict) or lease_state.get("schema") != LEASE_SCHEMA
                or lease_state.get("lease_id") != lease_id
                or lease_state.get("provider_session_id") != session
                or lease_state.get("bus") != entry.get("bus")):
            return {**report, "event": "unrecoverable",
                    "reason": "lease recovery state is missing or belongs elsewhere; preserved"}
        identity = lease_state.get("process_identity")
        started = identity.get("started") if isinstance(identity, dict) else None
        incarnation = f"{lease_state.get('pid')}@{started}"
        report["lost_follower_pid"] = lease_state.get("pid")
        with listener_lifecycle(root, lease_id) as state:
            if any(loss.get("incarnation") == incarnation for loss in state["losses"]):
                return {**report, "event": "already_handled", "suspended": state["suspended"]}
            losses = int(state.get("consecutive_losses") or 0) + 1
            loss = {"layer": "follower", "incarnation": incarnation,
                    "lost_follower_pid": lease_state.get("pid"), "observed_at": utc_now()}
            state["consecutive_losses"] = losses
            state["losses"] = (state["losses"] + [loss])[-16:]
            report.update(consecutive_losses=losses,
                          notice_id=_identity(("listener_lifecycle", lease_id, incarnation)))
            if losses >= LIFECYCLE_SUSPEND_AFTER:
                state["suspended"] = True
                loss["outcome"] = "recovery_suspended"
                return {**report, "event": "recovery_suspended", "suspended": True}
            loss["outcome"] = "recovering"
        recorded = (read_json(follower_pidfile(root, lease_id)) or {}).get("configuration") \
            or lease_state.get("wakeup_configuration") or {}
        wakeup = recorded.get("wakeup") if recorded.get("wakeup") in ("codex-queue", "off") else "off"
        on_seal = recorded.get("on_seal") if isinstance(recorded.get("on_seal"), str) else None
        workspace = recorded.get("workspace") if isinstance(recorded.get("workspace"), str) else None
        configuration = {"wakeup": wakeup, "on_seal": on_seal,
                         "helper_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}
        if workspace is not None:
            configuration["workspace"] = workspace
        child = None
        try:
            child = launch_follower(root, follower_command(
                root, provider=provider, session=session, name=str(entry.get("audience")),
                channel=str(slot), bus=str(entry.get("bus")), wakeup=wakeup, on_seal=on_seal,
                workspace=workspace))
            confirm_follower(root, lease_id, session, str(entry.get("bus")), child, configuration)
            outcome: dict[str, Any] = {"event": "follower_recovered", "follower_pid": child.pid}
        except OSError as error:
            if child is not None and child.poll() is None:
                child.terminate()
            outcome = {"event": "recovery_failed", "reason": str(error)}
        # A launch that never confirmed is not retried for this loss, so
        # reconnection is off until an explicit attach; the state says so
        # instead of leaving the watch silently idle behind a false "active".
        suspended = outcome["event"] == "recovery_failed"
        with listener_lifecycle(root, lease_id) as state:
            for item in state["losses"]:
                if item.get("incarnation") == incarnation:
                    item["outcome"] = outcome["event"]
            if suspended:
                state["suspended"] = True
        return {**report, **outcome, "suspended": suspended}


def submit_lifecycle_notice(root: Path, notice: dict[str, Any]) -> str:
    """Wake a Codex conversation about a suspended listener, never as a delivery.

    The watch printing the notice may itself end with the turn; the native
    queue reaches a later turn. The text carries no transcript and no
    delivery id, so nothing about it can be acknowledged or executed.
    """
    import shutil
    import subprocess

    executable = shutil.which("codex")
    message = (
        f"Codescribe lifecycle · {notice.get('name') or 'agent'}/{notice.get('channel') or '?'}\n"
        f"Bus listener lost {notice.get('consecutive_losses')} times without a new message; "
        "automatic reconnection is suspended. No transcript is attached. "
        "Re-run x9bus --attach for this session and restart x9bus --watch to resume; "
        "unread messages stay in x9bus --read-pending."
    )
    if executable is None:
        disposition = "unavailable"
    else:
        try:
            result = subprocess.run(
                [executable, "queue", "--thread", str(notice["provider_session_id"]), "--message", message],
                stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30,
            )
            disposition = "provider_accepted" if result.returncode == 0 else "rejected"
        except subprocess.TimeoutExpired:
            disposition = "uncertain"
        except OSError:
            disposition = "unavailable"
    try:
        with listener_lifecycle(root, str(notice["lease_id"])) as state:
            state["suspension_queue_notice"] = {"notice_id": notice.get("notice_id"),
                                                "disposition": disposition, "at": utc_now()}
    except OSError:
        pass
    return disposition


class ListenerSupervisor:
    """A watch's view of its own follower: observe twice, then recover once.

    Quiet time is never a loss: only a follower process that is gone, with its
    lease lock free and its channel binding still naming this session, is.
    The watch's stdout is the notice path, independent of the lost follower.
    """

    NOTICE_EVENTS = ("follower_recovered", "recovery_failed", "recovery_suspended",
                     "unrecoverable", "listener_ended")

    def __init__(self, root: Path, provider: str, session: str,
                 interval: float = LISTENER_CHECK_SECONDS):
        self.root = root
        self.provider = provider_token(provider)
        self.session = session
        self.lease_id = lease_identifier(provider, session)
        self.interval = interval
        self.last_check: float | None = None
        self.missing_since: float | None = None
        self.follower_seen = False
        self.reported: set[str] = set()

    def check(self, now: float) -> dict[str, Any] | None:
        if self.last_check is not None and now - self.last_check < self.interval:
            return None
        self.last_check = now
        if live_follower_pid(self.root, self.lease_id) is not None:
            self.follower_seen = True
            self.missing_since = None
            return None
        if self.missing_since is None:
            self.missing_since = now
            return None
        self.missing_since = None
        try:
            outcome = recover_follower(self.root, self.provider, self.session)
        except OSError as error:
            # Unreadable bindings or lifecycle state are preserved, not repaired.
            outcome = {"schema": LIFECYCLE_NOTICE_SCHEMA, "kind": "listener_lifecycle",
                       "lease_id": self.lease_id, "provider": self.provider,
                       "provider_session_id": self.session,
                       "event": "unrecoverable", "reason": str(error)}
        event = outcome.get("event")
        if event == "listener_ended" and not self.follower_seen:
            return None  # A watch started before its attachment waits for it.
        if event in ("unrecoverable", "listener_ended"):
            if event in self.reported:
                return None
            self.reported.add(event)
        if event not in self.NOTICE_EVENTS:
            return None
        if event == "follower_recovered":
            self.follower_seen = True
        if event == "recovery_suspended" and self.provider == "codex":
            outcome["queue_notice"] = submit_lifecycle_notice(self.root, outcome)
        outcome["instructions"] = {
            "follower_recovered": "Same lease, cursor and mailbox; unread messages follow as usual. Do not ACK this notice.",
            "recovery_failed": "Automatic recovery did not start a reader; re-run x9bus --attach for this session.",
            "recovery_suspended": "Two losses without a new message; reconnection is off until x9bus --attach.",
            "unrecoverable": "Lease state could not be resumed and was preserved; inspect x9bus --status.",
            "listener_ended": "This session no longer owns the channel; nothing is revived. The watch exits.",
        }[event]
        return outcome


@contextlib.contextmanager
def channel_bindings(root: Path) -> Iterator[dict[str, Any]]:
    """The binding file's only writer: one lock, one validation, one write.

    Yields the mutable bindings map under an exclusive lock and writes it back
    atomically when, and only when, the caller actually changed it. Every
    operation on the file — claim, handover, release — runs inside this block,
    so verification and rewrite never straddle a window another session can
    use.
    """
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = root / AUDIENCE_BINDING_FILENAME
    # Lock a stable sibling: atomic_json replaces the data file's inode.
    with open(path.with_suffix(".lock"), "a+b") as lock:
        os.fchmod(lock.fileno(), 0o600)
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        state = read_json(path)
        original = path.read_bytes() if path.exists() else None
        if path.exists() and (
            not isinstance(state, dict)
            or state.get("schema") != AUDIENCE_BINDING_SCHEMA
            or not isinstance(state.get("bindings"), dict)
        ):
            raise OSError("channel bindings are unreadable or invalid; nothing changed")
        bindings = state["bindings"] if state else {}
        before = json.dumps(bindings, sort_keys=True)
        yield bindings
        if json.dumps(bindings, sort_keys=True) != before:
            attempted = {"schema": AUDIENCE_BINDING_SCHEMA, "bindings": bindings}
            try:
                atomic_json(path, attempted)
            except OSError as error:
                # Replacement can succeed before a durability operation fails.
                # Restore only our exact attempted document, under the same lock.
                if read_json(path) == attempted:
                    try:
                        if original is None:
                            path.unlink()
                        else:
                            atomic_bytes(path, original)
                    except OSError:
                        pass
                restored = (
                    not path.exists() if original is None
                    else path.exists() and path.read_bytes() == original
                )
                raise OSError(
                    "binding write failed; "
                    + ("original binding restored" if restored else "binding state uncertain")
                ) from error


def release_live_reader(root: Path, lease_id: str, session: str) -> int | None:
    """Stop this owner's own verified follower so its channel can be archived.

    The Founder's drawer click names the exact owner; a reader that is alive
    but whose session no longer reads its mailbox (a closed Claude Code
    conversation, a machine that went to sleep) keeps the digit occupied
    forever otherwise. Only a follower whose recorded process identity still
    matches is signalled; an unverifiable pid is left alone and refused.
    Returns the stopped pid, or None when nothing was running.
    """
    import signal

    pid = live_follower_pid(root, lease_id)
    if pid is None:
        return None
    if not verified_follower(root, lease_id, session, pid):
        raise ValueError(
            f"agent reader pid {pid} could not be verified as this owner's follower; "
            "channel retained"
        )
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return None
    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        if not process_is_alive(pid):
            return pid
        try:
            # A follower this process spawned is a zombie until reaped, and a
            # zombie still answers signal 0. Reap without blocking; a reader
            # owned by another process raises and falls back to the pid probe.
            reaped, _ = os.waitpid(pid, os.WNOHANG)
            if reaped == pid:
                return pid
        except ChildProcessError:
            pass
        time.sleep(0.1)
    raise ValueError(f"agent reader pid {pid} did not stop within 5 s; channel retained")


def archive_agent(args: argparse.Namespace) -> dict[str, Any]:
    """Release one exact owner; retain its mailbox and conversation sources.

    Lock order matches attachment: binding first, lease second. A stale UI
    click cannot release a replacement session. A living reader is refused
    unless ``--release-reader`` names it: then the owner's own verified
    follower is stopped first (same signal the takeover path sends) and the
    archive proceeds under the freed lease lock. The lease, its backlog and
    the bus stay on disk either way.
    """
    root: Path = args.bridge_home
    provider = args.provider
    lease_id = lease_identifier(provider, args.session)
    if args.lease != lease_id:
        raise ValueError("archive lease does not belong to this provider session")
    channel = args.archive_agent
    archive_path = root / "archives" / f"{lease_id}-{channel}.json"
    bus = str(args.bus.expanduser().resolve(strict=False))
    if getattr(args, "release_reader", False):
        # Outside the binding lock: the follower's exit path writes its lease
        # and pidfile, never the binding, and the locked block below re-checks
        # the owner before anything is released.
        current = (read_json(root / AUDIENCE_BINDING_FILENAME) or {}).get("bindings", {})
        entry = current.get(channel) if isinstance(current, dict) else None
        if (not isinstance(entry, dict) or entry.get("provider") != provider
                or entry.get("provider_session_id") != args.session):
            raise ValueError("channel owner changed; nothing archived or released")
        release_live_reader(root, lease_id, args.session)
    with contextlib.ExitStack() as holds, channel_bindings(root) as bindings:
        current = bindings.get(channel)
        previous = read_json(archive_path)
        if current is None:
            if (previous and previous.get("schema") == AGENT_ARCHIVE_SCHEMA
                    and previous.get("provider") == provider
                    and previous.get("provider_session_id") == args.session
                    and previous.get("lease_id") == lease_id
                    and previous.get("channel") == channel
                    and isinstance(previous.get("bus"), str)
                    and str(Path(previous["bus"]).resolve(strict=False)) == bus):
                return previous
            raise ValueError("channel has no matching owner to archive")
        if (not isinstance(current, dict) or current.get("provider") != provider
                or current.get("provider_session_id") != args.session):
            raise ValueError("channel owner changed; nothing archived or released")
        lock_path = root / "leases" / f"{lease_id}.lock"
        lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        lock = holds.enter_context(open(lock_path, "a+b"))
        os.fchmod(lock.fileno(), 0o600)
        try:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("agent reader is running; channel retained") from error
        if live_follower_pid(root, lease_id) is not None:
            raise ValueError("agent reader is alive; channel retained")
        lease = read_json(root / "leases" / f"{lease_id}.json")
        if (not lease or lease.get("schema") != LEASE_SCHEMA
                or lease.get("lease_id") != lease_id
                or lease.get("provider") != provider
                or lease.get("provider_session_id") != args.session
                or not isinstance(lease.get("bus"), str)
                or str(Path(lease["bus"]).resolve(strict=False)) != bus):
            raise ValueError("agent mailbox is unreadable or changed; channel retained")
        display_name = (
            binding_display_name(current)
            or (
                lease.get("display_name").strip()
                if isinstance(lease.get("display_name"), str) and lease.get("display_name").strip()
                else None
            )
        )
        receipt = {
            "schema": AGENT_ARCHIVE_SCHEMA, "kind": "agent_archive",
            "provider": provider, "provider_session_id": args.session,
            "lease_id": lease_id, "channel": channel,
            "name": current.get("audience") or lease.get("name") or provider,
            **({"display_name": display_name} if display_name else {}),
            "bus": lease["bus"], "archived_at": utc_now(), "released": True,
        }
        # Metadata precedes release. A failed binding write keeps the agent
        # active: readers ignore archive metadata while this owner is bound.
        atomic_json(archive_path, receipt)
        del bindings[channel]
    return receipt


def occupied_refusal(
    channel: str, current: Any, bindings: dict[str, Any], same_name: bool = False
) -> str:
    """The one wording for a channel another session already owns."""
    owner = (
        current.get("audience", "unknown") if isinstance(current, dict) else "unknown"
    )
    free = ", ".join(str(slot) for slot in range(1, 10) if str(slot) not in bindings)
    message = (
        f"channel {channel} is occupied by {owner}; "
        f"free channels: {free or 'none'}; nothing changed"
    )
    if same_name:
        message += (
            "; --takeover claims it for the same name once that session has ended"
        )
    return message


def write_channel_binding(
    root: Path,
    channel: str,
    name: str,
    provider: str,
    provider_session_id: str,
    bus: str | None = None,
) -> Path:
    """Claim a channel without replacing another session's routing."""
    if name.casefold() == "founder":
        raise ValueError("founder is reserved for channel 10")
    path = root / AUDIENCE_BINDING_FILENAME
    with channel_bindings(root) as bindings:
        requested = {
            "audience": name.casefold(),
            "provider": provider_token(provider),
            "provider_session_id": provider_session_id,
        }
        entry = dict(requested)
        if bus:
            entry["bus"] = bus
        current = bindings.get(str(channel))
        if str(channel) in bindings:
            # Occupancy is decided by identity alone; the bus is routing and
            # may be updated for the same owner.
            if not isinstance(current, dict) or any(
                current.get(key) != value for key, value in requested.items()
            ):
                raise OSError(
                    occupied_refusal(
                        channel,
                        current,
                        bindings,
                        same_name=isinstance(current, dict)
                        and current.get("audience") == requested["audience"],
                    )
                )
            if not bus or current.get("bus") == bus:
                return path
        bindings[str(channel)] = entry
    return path


def source_closes_retained_documents(
    bus: Path, documents: dict[str, Any], *, provider: str,
    provider_session_id: str, lease_id: str,
) -> bool:
    """Resolve stale observer snapshots through the canonical source normalizer."""
    remaining = set(documents)
    normalizer = EvidenceNormalizer()
    for raw in replay(bus):
        for event in normalized_revision_events(
            raw, normalizer, admit_row=lambda row: channel_event_admitted(
                row, provider=provider, provider_session_id=provider_session_id,
                lease_id=lease_id, bus=str(bus),
            ),
        ):
            if event.get("status") == SEALED:
                remaining.discard(event.get("session_id"))
        remaining.difference_update(normalizer.publication_refusals())
        if not remaining:
            return True
    return not remaining


def require_drained_lease(
    root: Path, lease_id: str, *, lenient_catch_up: bool = False
) -> None:
    """A saved cursor must cover the source before its reader can be retired.

    ``lenient_catch_up`` is only for a SAME-SESSION detach, where the lease
    (cursor, pending, unclosed documents) is inherited by the successor: a
    live reader gets a moment to catch up to the extent measured at entry,
    and unclosed documents never veto. A cross-session takeover keeps the
    strict contract - its new lease inherits nothing, so every row and every
    open document of the old owner must be settled first.
    """
    path = root / "leases" / f"{lease_id}.json"
    state = read_json(path)
    if (not isinstance(state, dict) or state.get("schema") != LEASE_SCHEMA
            or state.get("lease_id") != lease_id
            or not isinstance(state.get("provider"), str)
            or not isinstance(state.get("provider_session_id"), str)
            or lease_identifier(state["provider"], state["provider_session_id"]) != lease_id
            or type(state.get("cursor")) is not int
            or not isinstance(state.get("bus"), str)
            or not Path(state["bus"]).is_absolute()
            or not isinstance(state.get("pending"), list)
            or any(not isinstance(item, dict) for item in state["pending"])
            or not isinstance(state.get("unclosed_channel_messages", {}), dict)):
        raise OSError("unreadable retirement cursor; owner retained")
    try:
        end = generation_metadata(Path(state["bus"])).st_size
    except (OSError, ValueError, TypeError, KeyError) as error:
        raise OSError("source extent unavailable; owner retained") from error
    if state["cursor"] > end:
        # The saved cursor sits past the journal's logical extent: the bus
        # was replaced underneath its reader. Nothing of the old extent can
        # be drained any more, so replacement never blocks retirement;
        # pending envelopes stay in the lease.
        return
    if lenient_catch_up and state["cursor"] < end:
        # A live producer appends while retirement is being decided, so
        # exact cursor == end never holds on an active channel (observed
        # live 2026-10-07: the app's evidence stream made detach refuse
        # forever). Rows are only lost if the READER is behind: give a
        # live follower a moment to catch up to the extent measured at
        # entry; rows appended after that snapshot are inherited through
        # the lease cursor by the same-session successor.
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline:
            time.sleep(0.15)
            state = read_json(path)
            if not isinstance(state, dict) or type(state.get("cursor")) is not int:
                break
            if state["cursor"] >= end:
                break
    if (not isinstance(state, dict) or type(state.get("cursor")) is not int
            or state["cursor"] < end
            or (not lenient_catch_up and (
                state["cursor"] != end))):
        raise OSError("old source is undrained; resume its reader before retiring it")
    documents = state.get("unclosed_channel_messages", {})
    if not lenient_catch_up and state.get("held"):
        raise OSError("old source has held deliveries; release or withdraw before retiring it")
    if (not lenient_catch_up and documents and not source_closes_retained_documents(
            Path(state["bus"]), documents, provider=state["provider"],
            provider_session_id=state["provider_session_id"], lease_id=lease_id)):
        raise OSError("old source has an unfinished capture; owner retained")


HELPER_ENTRYPOINT_NAMES = frozenset({"x9bus", "cs-bus", "x9-bus", "bus-demux.py"})


def same_helper_entrypoint(candidate: Path, root: Path, current: Path | None = None) -> bool:
    """True when `candidate` and `current` are the same helper or sibling bus command alias."""
    active = (Path(__file__) if current is None else current).resolve()
    target = candidate.resolve()
    if target == active:
        return True
    if target.name not in HELPER_ENTRYPOINT_NAMES or active.name not in HELPER_ENTRYPOINT_NAMES:
        return False
    if target.parent == active.parent:
        return True
    managed_dirs = {(root / "runtime" / "bin").resolve(), (Path.home() / ".local" / "bin").resolve()}
    return target.parent in managed_dirs and active.parent in managed_dirs


def verified_follower(root: Path, lease_id: str, session: str, pid: int) -> bool:
    """Bind a live invocation to the incarnation recorded by the lease owner."""
    import shlex

    state = read_json(root / "leases" / f"{lease_id}.json") or {}
    observed = process_identity(pid)
    if (observed is None or state.get("process_identity") != observed
            or state.get("schema") != LEASE_SCHEMA or state.get("lease_id") != lease_id
            or state.get("pid") != pid or state.get("provider_session_id") != session
            or not isinstance(state.get("provider"), str)
            or lease_identifier(state["provider"], session) != lease_id):
        return False
    try:
        words = shlex.split(observed["command"])
        def argument(flag: str) -> str | None:
            positions = [i for i, word in enumerate(words) if word == flag]
            if len(positions) != 1 or positions[0] + 1 >= len(words):
                return None
            return words[positions[0] + 1]
        return (
            # The follower is this helper script (or its installed x9bus/cs-bus
            # sibling alias) with these flags, recorded by the lease owner with
            # its start stamp. The interpreter that launched it is not part of
            # that identity: a CLI attach runs the shell's python3, the Claude
            # Code plugin's MCP server runs the one on its own PATH, and a
            # follower spawned by one lane or alias must be adoptable and
            # releasable by the other.
            len(words) >= 2
            and same_helper_entrypoint(Path(words[1]), root)
            and "--follow" in words and argument("--session") == session
            and argument("--provider") == state["provider"]
            and argument("--bridge-home") is not None
            and Path(argument("--bridge-home")).resolve() == root.resolve()
            and argument("--bus") is not None
            and Path(argument("--bus")).resolve() == Path(state["bus"]).resolve()
        )
    except (ValueError, OSError, TypeError, KeyError):
        return False


@contextlib.contextmanager
def retirement_guard(
    root: Path, lease_id: str, session: str, *, bound: bool = True,
    lenient_catch_up: bool = False,
) -> Iterator[tuple[int | None, str]]:
    """Keep the existing lease lock through a verified, drained handover."""
    import signal

    path = root / "leases" / f"{lease_id}.lock"
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    held = False
    pid = live_follower_pid(root, lease_id)
    stopped = False
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            held = True
        except BlockingIOError:
            pass
        if pid is not None:
            if held or not verified_follower(root, lease_id, session, pid):
                yield pid, "unverified_retained"
                return
            try:
                require_drained_lease(root, lease_id, lenient_catch_up=lenient_catch_up)
            except OSError:
                yield pid, "undrained_retained"
                return
            # Observe the recorded incarnation again immediately before signaling.
            if not verified_follower(root, lease_id, session, pid):
                yield pid, "unverified_retained"
                return
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                if not process_is_alive(pid):
                    try:
                        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        held = True
                        stopped = True
                        break
                    except BlockingIOError:
                        pass
                time.sleep(0.1)
            if not held:
                yield pid, "did_not_exit"
                return
        elif not held:
            yield None, "unverified_retained"
            return
        elif not bound and not (root / "leases" / f"{lease_id}.json").exists():
            yield None, "not_running"
            return
        try:
            require_drained_lease(root, lease_id, lenient_catch_up=lenient_catch_up)
        except OSError:
            yield pid, "undrained_stopped" if stopped else "undrained_retained"
            return
        yield pid, "stopped" if stopped else "not_running"
    finally:
        if held:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
        os.close(descriptor)


def lease_backlog(
    root: Path, lease_id: str
) -> tuple[list[Any], set[str], list[dict[str, Any]]]:
    """Pending envelopes, acknowledgment markers and the unacknowledged rest.

    The lease file keeps acknowledged envelopes until the follower's next
    sweep, so its raw pending length overstates the backlog; the marker store
    is the receipt truth and the backlog is pending minus markers.
    """
    state = read_json(root / "leases" / f"{lease_id}.json")
    pending = state.get("pending") if isinstance(state, dict) else None
    if not isinstance(pending, list):
        pending = []
    try:
        markers = {
            entry[: -len(".json")]
            for entry in os.listdir(root / "acknowledgments" / lease_id)
            if entry.endswith(".json")
            and re.fullmatch(r"[0-9a-f]{24}", entry[:-len(".json")])
            and delivery_acknowledged(root, lease_id, entry[:-len(".json")])
        }
    except OSError:
        markers = set()
    unacked = [
        item
        for item in pending
        if isinstance(item, dict) and item.get("delivery_id") not in markers
    ]
    return pending, markers, unacked


def retired_owner_report(root: Path, entry: dict[str, Any]) -> dict[str, Any]:
    """Identity and backlog of the session a channel entry still points at.

    The backlog named here is the one ``--status`` calls ``unacked_seals``:
    sealed takes and typed messages nobody acknowledged. A draft revision is
    not a delivery waiting for a reader, so it is never named to the Founder.
    """
    provider = str(entry.get("provider") or "")
    session = str(entry.get("provider_session_id") or "")
    lease_id = lease_identifier(provider, session)
    unacked = [
        str(item.get("delivery_id"))
        for item in lease_backlog(root, lease_id)[2]
        if item.get("kind") in TERMINAL_KINDS
        and isinstance(item.get("delivery_id"), str)
    ]
    return {
        "provider": provider,
        "provider_session_id": session,
        "lease_id": lease_id,
        "audience": entry.get("audience"),
        "follower_pid": None,
        # Keep uncertainty explicit if inspection itself fails; never report
        # a reader as stopped merely because retirement was requested.
        "follower_state": "unknown",
        "unacked_deliveries": len(unacked),
        "unacked_delivery_ids": unacked,
    }


def detach_command(args: argparse.Namespace) -> int:
    """Release a drained session under its binding and lease ownership locks."""
    root: Path = args.bridge_home
    lease_id = lease_identifier(args.provider, args.session)
    released: list[str] = []
    original_entries: dict[str, Any] = {}
    pid: int | None = None
    follower_state = "unknown"
    failure: str | None = None
    binding_changed: bool | None = False
    try:
        with contextlib.ExitStack() as retirements:
            with channel_bindings(root) as bindings:
                original_entries = {
                    slot: entry for slot, entry in bindings.items()
                    if isinstance(entry, dict)
                    and entry.get("provider") == args.provider
                    and entry.get("provider_session_id") == args.session
                }
                pid, follower_state = retirements.enter_context(
                    retirement_guard(root, lease_id, args.session, bound=bool(original_entries), lenient_catch_up=True)
                )
                if follower_state in HANDOVER_CLEAR_STATES:
                    if original_entries or (root / "leases" / f"{lease_id}.json").exists():
                        require_drained_lease(root, lease_id, lenient_catch_up=True)
                    released = sorted(original_entries)
                    for slot in released:
                        del bindings[slot]
            binding_changed = bool(released)
    except OSError as error:
        if follower_state == "unknown":
            raise
        failure = str(error)
        current = read_json(root / AUDIENCE_BINDING_FILENAME)
        current_bindings = current.get("bindings") if isinstance(current, dict) else None
        unchanged = (isinstance(current_bindings, dict)
                     and all(current_bindings.get(slot) == entry
                             for slot, entry in original_entries.items()))
        binding_changed = False if unchanged else None
        released = []
    unacked = [item for item in lease_backlog(root, lease_id)[2]
               if item.get("kind") in TERMINAL_KINDS]
    emit({
        "schema": DETACH_RECEIPT_SCHEMA, "kind": "detach_receipt",
        "provider": args.provider, "provider_session_id": args.session,
        "lease_id": lease_id, "released_channels": released,
        "follower_pid": pid, "follower_state": follower_state,
        "binding_changed": binding_changed,
        "binding_state": "uncertain" if binding_changed is None else "changed" if binding_changed else "unchanged",
        "was_attached": bool(original_entries) or follower_state != "not_running",
        "unacked_deliveries": len(unacked),
        "unacked_delivery_ids": [str(item.get("delivery_id")) for item in unacked
                                 if isinstance(item.get("delivery_id"), str)],
        "binding_path": str(root / AUDIENCE_BINDING_FILENAME),
    })
    if failure is not None or follower_state not in HANDOVER_CLEAR_STATES:
        reason = failure or f"follower {follower_state}; channel ownership retained"
        sys.stderr.write(f"bus-demux: detach failed: {reason}\n")
        return 3
    return 0


def read_inherited_delivery(args: argparse.Namespace) -> int:
    """Read one envelope from a handed-over lease without touching it.

    Authorization is current ownership: the caller's session holds a channel
    bound to the same spoken name as the named lease. Nothing is
    acknowledged, no cursor moves, and the retired lease stays exactly as its
    own session left it.
    """
    root: Path = args.bridge_home
    state = read_json(root / "leases" / f"{args.lease}.json") or {}
    name = state.get("name")
    if (
        state.get("schema") != LEASE_SCHEMA
        or state.get("lease_id") != args.lease
        or not isinstance(name, str)
        or not name
    ):
        raise ValueError("named lease is unreadable or carries no name")
    bindings = (read_json(root / AUDIENCE_BINDING_FILENAME) or {}).get("bindings")
    if not isinstance(bindings, dict) or not any(
        isinstance(entry, dict)
        and entry.get("provider") == args.provider
        and entry.get("provider_session_id") == args.session
        and entry.get("audience") == name.casefold()
        for entry in bindings.values()
    ):
        raise ValueError(
            f"this session owns no channel bound to {name.casefold()}; "
            "the inherited mailbox stays closed"
        )
    payload = next(
        (
            item
            for item in state.get("pending", [])
            if isinstance(item, dict) and item.get("delivery_id") == args.read_delivery
        ),
        None,
    )
    if payload is None:
        raise ValueError("delivery is not pending in the inherited mailbox")
    emit(
        {
            **payload,
            "inherited_from": {
                "provider": state.get("provider"),
                "provider_session_id": state.get("provider_session_id"),
                "lease_id": args.lease,
                "name": name,
                "acknowledgment": "not_available",
            },
        }
    )
    return 0


def attach_command(args: argparse.Namespace) -> int:
    """Publish a channel owner only after its verified reader is ready."""
    import subprocess

    root: Path = args.bridge_home
    # Identity stays casefolded (bindings, leases, routing, takeover); the
    # spelling the agent gave is kept beside it for every surface that shows
    # a name (Founder, 2026-11-04).
    display_name = args.name.strip()
    name = display_name.casefold()
    if name == "founder":
        raise ValueError("founder is reserved for channel 10")
    persist_voice = bool(args.voice or args.speed is not None or args.tts_vendor)
    voice_source = voice_profile_with_source(root, name)[1]
    if persist_voice:
        _voice_store(root / VOICES_FILENAME)
    if args.voice:
        voice_source = "flag"
    if not getattr(args, "bus_overridden", False):
        channel_bus = root / "buses" / f"channel-{args.channel}.jsonl"
        channel_bus.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor = os.open(channel_bus, os.O_WRONLY | os.O_CREAT, 0o600)
        os.close(descriptor)
        args.bus = channel_bus
    resolved_bus = str(Path(args.bus).expanduser().resolve(strict=False))
    binding_path = root / AUDIENCE_BINDING_FILENAME
    requested = {"audience": name, "provider": args.provider,
                 "provider_session_id": args.session}
    claimed = {**requested, "bus": resolved_bus, "display_name": display_name}
    previous: dict[str, Any] | None = None
    original_entry: Any = None
    child: Any = None
    child_state = "not_started"
    lease_id = lease_identifier(args.provider, args.session)
    lease_path = root / "leases" / f"{lease_id}.json"
    resumed = lease_path.exists()
    configuration = wakeup_configuration(args)
    configuration["workspace"] = str(Path.cwd().resolve())
    log_path, events_path = follower_paths(root, lease_id)
    stage = "binding_lock"
    try:
        # Old lease locks outlive the binding commit; the child owns its own
        # distinct lease. No competing attach can observe a half-started owner.
        with contextlib.ExitStack() as retirements:
            with channel_bindings(root) as bindings:
                stage = "takeover"
                original_entry = bindings.get(str(args.channel))
                if str(args.channel) in bindings and (
                    not isinstance(original_entry, dict)
                    or any(original_entry.get(key) != value for key, value in requested.items())
                ):
                    same_name = (isinstance(original_entry, dict)
                                 and original_entry.get("audience") == name)
                    if not getattr(args, "takeover", False) or not same_name:
                        raise OSError(occupied_refusal(args.channel, original_entry, bindings, same_name))
                    previous = retired_owner_report(root, original_entry)
                    old_pid, disposition = retirements.enter_context(retirement_guard(
                        root, previous["lease_id"], previous["provider_session_id"]
                    ))
                    previous = {**retired_owner_report(root, original_entry),
                                "follower_pid": old_pid, "follower_state": disposition}
                    if disposition not in HANDOVER_CLEAR_STATES:
                        raise OSError(f"previous follower {disposition}; owner retained")

                stage = "existing_follower_verification"
                pid = live_follower_pid(root, lease_id)
                lease_state = read_json(lease_path)
                pid_record = read_json(follower_pidfile(root, lease_id)) or {}
                installed = pid_record.get("configuration") or (lease_state or {}).get("wakeup_configuration")
                migrating = (isinstance(lease_state, dict)
                             and lease_state.get("bus") not in (None, resolved_bus))
                spelling_changed = (isinstance(lease_state, dict)
                                    and lease_state.get("display_name") != display_name)
                if pid is not None and not verified_follower(root, lease_id, args.session, pid):
                    raise OSError("existing follower identity could not be verified; retained")
                if migrating or pid is not None and (installed != configuration or spelling_changed):
                    with retirement_guard(root, lease_id, args.session) as (_, disposition):
                        if disposition not in HANDOVER_CLEAR_STATES:
                            raise OSError(f"existing follower {disposition}; retained")
                        if migrating:
                            lease_state = read_json(lease_path)
                            if lease_state is None:
                                raise OSError("lease became unreadable; retained")
                            lease_state.update(bus=resolved_bus, cursor=0, active=False)
                            atomic_json(lease_path, lease_state)
                    pid = None
                if pid is None:
                    stage = "follower_launch"
                    child = launch_follower(root, follower_command(
                        root, provider=args.provider, session=args.session, name=name,
                        channel=str(args.channel), bus=resolved_bus,
                        wakeup=configuration["wakeup"], on_seal=args.on_seal,
                        workspace=configuration["workspace"], display_name=display_name))
                    pid = child.pid
                    child_state = "starting"
                    stage = "follower_readiness"
                    confirm_follower(root, lease_id, args.session, resolved_bus, child, configuration)
                    child_state = "ready"
                if persist_voice:
                    stage = "voice_profile"
                    write_voice_profile(root, name, voice=args.voice, speed=args.speed, vendor=args.tts_vendor)
                if previous is not None:
                    stage = "previous_mailbox_drain"
                    # A producer may have completed another old-owner row while
                    # its reader was exiting. Never hide that row at cutover.
                    require_drained_lease(root, previous["lease_id"])
                bindings[str(args.channel)] = claimed
                stage = "binding_commit"
            # channel_bindings commits here, while retirement locks still hold.
    except (OSError, ValueError, RuntimeError) as error:
        if child is not None:
            try:
                if child.poll() is None:
                    child.terminate()
                child.wait(timeout=5)
                child_state = "stopped"
            except (OSError, subprocess.TimeoutExpired):
                child_state = "did_not_exit" if child.poll() is None else "exited"
        actual = read_json(binding_path)
        actual_entry = (actual.get("bindings", {}).get(str(args.channel))
                        if isinstance(actual, dict) and isinstance(actual.get("bindings"), dict)
                        else None)
        unchanged = ((actual is not None or not binding_path.exists())
                     and actual_entry == original_entry)
        if previous is not None:
            emit({"schema": TAKEOVER_RECEIPT_SCHEMA, "kind": "takeover_receipt",
                  "channel": str(args.channel), "audience": name, "display_name": display_name,
                  "provider": args.provider,
                  "provider_session_id": args.session,
                  "binding_changed": False if unchanged else None,
                  "binding_state": "unchanged" if unchanged else "uncertain",
                  "previous": previous, "new_follower_state": child_state,
                  "binding_path": str(binding_path)})
        suffix = "unchanged" if unchanged else "state uncertain"
        sys.stderr.write(f"bus-demux: attach failed: {error}; channel {args.channel} {suffix}; stage={stage}\n")
        return 3
    # An explicit attachment is the agent's own decision to listen again.
    reset_listener_streak(root, lease_id, "attach")
    state = read_json(lease_path) or {}
    emit({
        "schema": ATTACH_RECEIPT_SCHEMA, "kind": "attach_receipt",
        "channel": str(args.channel), "audience": name, "display_name": display_name,
        "provider": args.provider,
        "provider_session_id": args.session, "lease_id": lease_id,
        "cursor": state.get("cursor"), "resumed": resumed, "follower_pid": pid,
        "follower_spawned": child is not None, "follower_log": str(log_path),
        "follower_events": str(events_path), "coalesce_requested": True,
        "on_seal_hook": bool(args.on_seal), "wakeup": configuration["wakeup"],
        "wakeup_receipts": str(root / "wakeups" / lease_id),
        "voice": voice_profile(root, name), "voice_source": voice_source,
        "voices_file": "present" if (root / VOICES_FILENAME).exists() else "missing",
        "playback": playback_mute_snapshot(root, args.provider, args.session, Path(resolved_bus)),
        "broadcast": broadcast_policy_snapshot(root, args.provider, args.session, Path(resolved_bus)),
        "held": held_delivery_snapshot(state.get("held")),
        "binding_path": str(binding_path), "binding_changed": previous is not None,
        "previous": previous,
    })
    return 0


# =============================================================================
# § 15. Status, watch and the CLI entrypoint
# =============================================================================


def status_command(args: argparse.Namespace) -> int:
    """One truthful read of a session's channel.

    The lease file keeps acknowledged envelopes until the follower's next
    sweep, so its raw pending length overstates the backlog; the marker
    store is the receipt truth and the backlog here is pending minus markers.
    """
    root: Path = args.bridge_home
    lease_id = lease_identifier(args.provider, args.session)
    log_path, events_path = follower_paths(root, lease_id)
    state = read_json(root / "leases" / f"{lease_id}.json")
    pending, markers, unacked = lease_backlog(root, lease_id)
    seals = [item for item in unacked if item.get("kind") in TERMINAL_KINDS]
    last_seal = max(
        seals, key=lambda item: str(item.get("emitted_at") or ""), default=None
    )
    heartbeat = state.get("heartbeat_unix") if isinstance(state, dict) else None
    lease_pid = state.get("pid") if isinstance(state, dict) else None
    heartbeat_fresh = bool(
        isinstance(heartbeat, (int, float))
        and 0 <= time.time() - float(heartbeat) <= args.lease_ttl
    )
    probe = probe_process_identity(lease_pid)
    follower_verified = bool(heartbeat_fresh and probe["identity"] is not None
                             and verified_follower(root, lease_id, args.session, lease_pid))
    follower_alive = follower_verified
    channel = None
    display_name = None
    binding = read_json(root / AUDIENCE_BINDING_FILENAME) or {}
    bindings = binding.get("bindings") if binding.get("schema") == AUDIENCE_BINDING_SCHEMA else None
    if isinstance(bindings, dict):
        for slot, entry in bindings.items():
            if (
                isinstance(entry, dict)
                and str(slot) in "123456789" and len(str(slot)) == 1
                and entry.get("provider") == args.provider
                and entry.get("provider_session_id") == args.session
                and lease_identifier(entry["provider"], entry["provider_session_id"]) == lease_id
                and isinstance(state, dict) and entry.get("bus") == state.get("bus")
            ):
                channel = str(slot)
                display_name = binding_display_name(entry) or None
                break
    name = state.get("name") if isinstance(state, dict) else None
    if not display_name and isinstance(state, dict):
        display_name = state.get("display_name")
    lifecycle = read_json(lifecycle_paths(root, lease_id)[0]) or {}
    watch = read_json(watch_record_path(root, lease_id)) or {}
    watch_pid = watch.get("pid")
    watch_alive = (isinstance(watch_pid, int) and watch.get("process_identity") is not None
                   and process_is_alive(watch_pid)
                   and process_identity(watch_pid) == watch.get("process_identity"))
    emit(
        {
            "schema": STATUS_SCHEMA,
            "kind": "status",
            # The helper sees the follower and the watch process; a provider's
            # notification window and its conversation are visible only to it.
            "listener": {
                "consecutive_losses": lifecycle.get("consecutive_losses", 0),
                "recovery_suspended": lifecycle.get("suspended") is True,
                "last_loss": (lifecycle.get("losses") or [None])[-1],
                "watch_alive": watch_alive if watch else None,
                "watch_pid": watch_pid if watch_alive else None,
                "until_event_alive": lock_held(until_event_lock_path(root, lease_id)),
            },
            "wakeup": (state or {}).get("wakeup_configuration", {}).get("wakeup", "unrecorded"),
            "wakeup_receipts": str(root / "wakeups" / lease_id),
            "pending_wakeups": [
                {"delivery_id": p["delivery_id"], "disposition": (
                    read_json(root / "wakeups" / lease_id / f"{p['delivery_id']}.json") or {}
                ).get("disposition", "not_submitted")}
                for p in seals
            ],
            "lease_id": lease_id,
            "follower_log": str(log_path),
            "follower_events": str(events_path),
            "lease_recorded": state is not None,
            "channel_bound": channel is not None,
            "heartbeat_fresh": heartbeat_fresh,
            "follower_verified": follower_verified,
            "follower_problem": (None if follower_verified else probe["error"]
                                 or ("heartbeat_stale" if not heartbeat_fresh
                                     else "follower_identity_or_lease_mismatch")),
            "attached": channel is not None and follower_verified,
            "channel": channel,
            "name": name,
            "display_name": display_name,
            "follower_alive": follower_alive,
            "follower_pid": lease_pid if follower_alive else None,
            "pending_native_withdrawals": [
                {"delivery_id": item["delivery_id"],
                 "queue_disposition": (read_json(root / "wakeups" / lease_id / f"{item['delivery_id']}.json") or {}).get("queue_disposition", "pending")}
                for item in pending if isinstance(item, dict) and item.get("delivery_id") in markers
                and (read_json(root / "wakeups" / lease_id / f"{item['delivery_id']}.json") or {}).get("disposition") in ("provider_accepted", "requesting", "uncertain")
                and (read_json(root / "wakeups" / lease_id / f"{item['delivery_id']}.json") or {}).get("queue_disposition") not in ("removed", "not_pending")
            ],
            "pending_file": len(pending),
            "acknowledged_markers": len(markers),
            "backlog": len(unacked),
            "unacked_seals": len(seals),
            "last_seal": (
                {
                    "delivery_id": last_seal.get("delivery_id"),
                    "emitted_at": last_seal.get("emitted_at"),
                    "text": str(last_seal.get("text") or "")[:160],
                }
                if last_seal
                else None
            ),
            "voice": voice_profile(root, name if isinstance(name, str) else None),
            "playback": playback_mute_snapshot(root, args.provider, args.session,
                Path(state["bus"]) if isinstance(state, dict) and isinstance(state.get("bus"), str) else args.bus),
            "broadcast": broadcast_policy_snapshot(root, args.provider, args.session,
                Path(state["bus"]) if isinstance(state, dict) and isinstance(state.get("bus"), str) else args.bus),
            "held": held_delivery_snapshot((state or {}).get("held")),
            "cursor": state.get("cursor") if isinstance(state, dict) else None,
        }
    )
    return 0


def watch_line(payload: Any, lease_id: str | None, *, peer_replies: bool = False) -> dict[str, Any] | None:
    """One complete message for an envelope worth waking the agent for.

    Drafts and revisions stay in the mailbox. The watch surfaces seals
    (certified or coverage-refused), anything allowed to change state, and
    routing-ambiguity notices that need the Founder to re-address.
    `peer_replies` adds agent replies; only the remote queue relay asks for
    them, so an ordinary watch keeps its wake set.
    """
    if not isinstance(payload, dict) or payload.get("schema") != EVENT_SCHEMA:
        return None
    if not event_has_executable_recipient(payload):
        return None
    if lease_id and payload.get("lease_id") not in (None, lease_id):
        return None
    if not (
        payload.get("status") == SEALED
        or payload.get("state_change_allowed") is True
        or (peer_replies and payload.get("kind") == "message"
            and payload.get("producer_schema") == AGENT_REPLY_SCHEMA)
        or payload.get("kind") == "routing_ambiguity"
        or payload.get("coverage") == COVERAGE_REFUSED
    ):
        return None
    line = {
        "kind": payload.get("kind"),
        "status": payload.get("status"),
        "coverage": payload.get("coverage"),
        "sca": payload.get("state_change_allowed") is True,
        "delivery_id": payload.get("delivery_id"),
        "addressed_to": delivery_address_label(payload),
        "text": str(payload.get("text") or ""),
    }
    # Keep the owner and conversational attribution, without repeating the
    # acoustic envelope or every recipient's copy of the same coordinates.
    for key in ("lease_id", "provider", "provider_session_id", "audience", "channel",
                "emitted_at", "source", "sender", "peer_to", "target", "association", "reply_id", "reply_to",
                "routing_candidates", "instructions", "attachments", "user_reply_to",
                "co_audience", "co_audience_basis", "also_sent_to", "also_sent_to_basis",
                "delivery_seat", "capture_session_id", "participation"):
        if key in payload:
            line[key] = payload[key]
    reach = broadcast_reach(payload)
    if reach is not None:
        line["sent_to"] = reach
    also_sent_to = also_sent_to_queue_label(payload)
    if also_sent_to is not None:
        line["also_sent_to_label"] = also_sent_to
    return line


def native_wake_module() -> Any:
    """bus-mcp.py: the native conversation server, its hook modes, and the
    native waiter's lock and announced ledger."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("codescribe_mcp", Path(__file__).with_name("bus-mcp.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def until_event_lock_path(root: Path, lease_id: str) -> Path:
    """Held shared for the whole life of each `--watch --until-event` task of
    this lease, whatever its provider: --status reports it, and a native waiter
    leaves the wake to the task while it is held."""
    return root / "runtime" / "until-event" / f"{lease_id}.lock"


def lock_held(path: Path) -> bool:
    """True while another process holds `path`; observing never takes it."""
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return False
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    finally:
        os.close(descriptor)
    return False


@contextlib.contextmanager
def until_event_mark(root: Path, provider: str, lease_id: str) -> Iterator[Any]:
    """Mark this live `--watch --until-event` task for --status and for this
    lease's native waiter (the Claude Code hooks, the OMP extension), so a
    message wakes the conversation once. Yields `announce(ids)`, which records
    reported deliveries in that waiter's ledger; without one it does nothing."""
    path = until_event_lock_path(root, lease_id)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_SH)
        try:
            module = native_wake_module()
        except OSError:
            module = None  # a helper installed without bus-mcp.py still waits
        if module is None or provider not in module.NATIVE_WAKE_PROVIDERS:
            yield lambda _ids: None
        else:
            yield module.announcer(sys.modules[__name__], root, lease_id)
    finally:
        os.close(descriptor)


def wait_for_pending_command(args: argparse.Namespace) -> int:
    """A notification task for providers that wake on process completion.

    Without --max-wait the process ends only when the owned mailbox has an unread
    non-draft message, so an idle agent costs no model turn. --max-wait keeps a
    bounded diagnostic variant that may also end with watch_timeout. While it
    runs, a native waiter of the same lease leaves the wake to this task.
    """
    lease_id = lease_identifier(args.provider, args.session)
    # No --max-wait: wait without a deadline. A provider that wakes its agent on
    # task completion would otherwise get one empty turn per deadline.
    deadline = None if args.max_wait is None else time.monotonic() + args.max_wait
    source = args.bridge_home / "leases" / f"{lease_id}.json"
    trigger = BusEventTrigger(source, args.interval)
    try:
        with until_event_mark(args.bridge_home, args.provider, lease_id) as announce:
            while True:
                _state, rows = unread_pending(args)
                if rows:
                    emit({"kind": "mailbox_ready", "lease_id": lease_id,
                          "provider": args.provider, "provider_session_id": args.session,
                          "pending_count": len(rows),
                          "instructions": "Run --read-pending; read complete messages, then ACK only read_delivery_ids. Rearm --watch --until-event after draining."})
                    # Recorded after the report and before the mark is released:
                    # the waiter that takes over does not wake again for these.
                    announce([row["delivery_id"] for row in rows])
                    return 0
                if deadline is None:
                    trigger.wait(timeout=1.0)
                    continue
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    emit({"kind": "watch_timeout", "lease_id": lease_id,
                          "provider": args.provider, "provider_session_id": args.session,
                          "instructions": "No unread message. Rearm --watch --until-event; do not ACK or reply to this timeout."})
                    return 0
                trigger.wait(timeout=min(1.0, remaining))
    except KeyboardInterrupt:
        return 130
    except (OSError, ValueError) as error:
        sys.stderr.write(f"x9bus: bounded watch refused: {error}\n")
        return 3
    finally:
        trigger.close()


def watch_command(args: argparse.Namespace) -> int:
    """Compact, line-buffered monitor of one session's follower output.

    Reads the follower events that ``--attach`` writes (or ``--from-file``) and
    prints one JSON line per notable envelope, each delivery once. It never
    touches the lease, cursor or acknowledgments: the watch observes, the
    conversation acknowledges with ``--ack`` after it accepted the words.
    """
    lease_id = (
        lease_identifier(args.provider, args.session) if args.provider else None
    )
    relay = getattr(args, "queue_relay", False)
    if relay:
        state = read_json(args.bridge_home / "leases" / f"{lease_id}.json") or {}
        if state.get("wakeup_configuration", {}).get("wakeup") != "off":
            sys.stderr.write("x9bus: remote queue relay needs reattach with --wakeup off\n")
            return 3
    if args.from_file is not None:
        source = args.from_file
    else:
        old_log, events_path = follower_paths(args.bridge_home, lease_id)
        source = events_path
        if not events_path.exists() and old_log.is_file():
            # A pre-sidecar follower still writes JSON to .log. An empty or
            # human .log belongs to the new writer, whose sidecar may not yet
            # exist when the monitor starts.
            with old_log.open(encoding="utf-8", errors="replace") as old:
                if any(line.lstrip().startswith("{") for _, line in zip(range(8), old)):
                    source = old_log
    channel = None
    bindings = (read_json(args.bridge_home / AUDIENCE_BINDING_FILENAME) or {}).get("bindings")
    if isinstance(bindings, dict):
        for slot, binding in bindings.items():
            if (
                isinstance(binding, dict)
                and binding.get("provider") == args.provider
                and binding.get("provider_session_id") == args.session
            ):
                channel = str(slot)
                break
    seen: set[str] = set()
    relay_ids: dict[str, dict[str, Any]] = {}
    relay_acks: dict[str, float] = {}

    def emit_relay_ack(identity: str) -> None:
        now = time.monotonic()
        if identity in relay_acks and now - relay_acks[identity] < 30:
            return
        emit({"kind": "queue_relay_ack", "provider": args.provider,
              "provider_session_id": args.session, "lease_id": lease_id, "delivery_id": identity})
        relay_acks[identity] = now

    def pump(entries: list[tuple[str, int]]) -> None:
        drafts: dict[tuple[Any, Any], dict[str, Any]] = {}

        def flush(key: tuple[Any, Any] | None = None) -> None:
            keys = [key] if key is not None else list(drafts)
            for current in keys:
                draft = drafts.pop(current, None)
                if draft is not None:
                    print(human_line(draft, channel), flush=True)

        for raw, _cursor in entries:
            try:
                payload = json.loads(raw)
            except json.JSONDecodeError:
                continue  # older logs can contain diagnostics
            if relay and isinstance(payload, dict):
                if not owned_queue_envelope(payload, args.session) or payload.get("kind") in DRAFT_KINDS:
                    continue
                identity = payload["delivery_id"]
                terminal = payload.get("kind") in TERMINAL_KINDS
                if terminal:
                    causal = receipt_envelope(payload, payload.get("bus"))
                    if delivery_acknowledged(args.bridge_home, lease_id, identity, causal, historical=True):
                        relay_ids[identity] = causal
                        emit_relay_ack(identity)
                        continue
                if not mailbox_queue_admitted(args.bridge_home, payload, args.session):
                    continue
                if terminal:
                    relay_ids[identity] = causal
            if (lease_id and isinstance(payload, dict)
                    and delivery_broadcast_policy(args.bridge_home, payload) != "on"):
                continue
            line = watch_line(payload, lease_id, peer_replies=relay)
            if args.human:
                if not isinstance(payload, dict) or payload.get("schema") not in (EVENT_SCHEMA, ATTACH_SCHEMA):
                    continue
                if lease_id and payload.get("lease_id") not in (None, lease_id):
                    continue
            elif line is None:
                continue
            identity = str(payload.get("delivery_id") or payload.get("source_event_id") or raw)
            if identity in seen:
                continue  # a restarted follower replays its pending mailbox
            seen.add(identity)
            if (not args.human and lease_id and payload.get("delivery_id")
                    and delivery_acknowledged(args.bridge_home, lease_id, identity)):
                continue
            if args.human:
                key = draft_key(payload)
                if payload.get("kind") in DRAFT_KINDS:
                    drafts[key] = payload
                    continue
                flush(key)
                print(human_line(payload, channel), flush=True)
            else:
                if relay:
                    emit({"notice": "Codescribe message", **conversation_envelope(payload)})
                elif getattr(args, "full", False):
                    emit(line)
                else:
                    emit({"notice": "Codescribe message", **line})
        if args.human:
            flush()

    if args.once:
        if not source.is_file():
            sys.stderr.write(f"bus-demux: watch source missing: {source}\n")
            return 1
        pump(iter_new_lines(source, 0, line_limit=FOLLOWER_ROW_LIMIT)[0])
        return 0
    offset = 0
    if not args.from_start:
        try:
            offset = source.stat().st_size
        except FileNotFoundError:
            offset = 0
    sys.stderr.write(f"bus-demux: watching {source}\n")
    # A session watch also looks after its own follower. It is the one
    # process the provider monitors, so its stdout reaches the conversation
    # even when the follower it observes has died.
    supervisor = (ListenerSupervisor(args.bridge_home, args.provider, args.session)
                  if lease_id and args.from_file is None else None)
    record = watch_record_path(args.bridge_home, lease_id) if supervisor else None
    if record is not None:
        atomic_json(record, {"lease_id": lease_id, "pid": os.getpid(),
                             "process_identity": process_identity(os.getpid()),
                             "started_at": utc_now()})
    trigger = BusEventTrigger(source, args.interval)
    try:
        while True:
            entries, offset = iter_new_lines(source, offset, line_limit=FOLLOWER_ROW_LIMIT)
            pump(entries)
            if relay:
                for identity, causal in relay_ids.items():
                    if delivery_acknowledged(args.bridge_home, lease_id, identity, causal, historical=True):
                        emit_relay_ack(identity)
            notice = supervisor.check(time.monotonic()) if supervisor else None
            if notice is not None:
                emit({"notice": "Codescribe listener lifecycle", **notice})
                if notice["event"] == "listener_ended":
                    return 0
            trigger.wait(timeout=1.0)
    except KeyboardInterrupt:
        return 130
    except BrokenPipeError:
        # The consumer closed the pipe (``--watch | head -1`` is a legitimate
        # exit-on-bell wakeup). Leave quietly instead of a traceback, and keep
        # the interpreter from retrying the flush at shutdown.
        with contextlib.suppress(OSError):
            sink = os.open(os.devnull, os.O_WRONLY)
            try:
                os.dup2(sink, sys.stdout.fileno())
            finally:
                os.close(sink)
        return 0
    finally:
        trigger.close()
        if record is not None and (read_json(record) or {}).get("pid") == os.getpid():
            with contextlib.suppress(OSError):
                record.unlink()


def main() -> int:
    arguments = list(sys.argv[1:])
    entrypoint = Path(sys.argv[0]).name
    allowed_entrypoints = {"x9bus", "cs-bus", "x9say", "cs-say"}
    if entrypoint not in allowed_entrypoints:
        entrypoint = "x9bus"
    if "--entrypoint" in arguments:
        index = arguments.index("--entrypoint")
        if index + 1 < len(arguments) and arguments[index + 1] in allowed_entrypoints:
            entrypoint = arguments[index + 1]
        del arguments[index:index + 2]
    if any(item == "--remote" or item.startswith("--remote=") for item in arguments):
        return run_remote(arguments)
    parser = argparse.ArgumentParser(
        prog=entrypoint, usage="%(prog)s <operation> [options]",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description="X9Bus messages, live notifications and voice replies for your agent.\n"
               "Primary commands are x9bus and x9say; cs-bus and cs-say remain compatibility aliases.\n\n"
               "Quick start:\n"
               "  x9bus --attach --channel 2 --name lena --provider codex --session THREAD\n"
               "  x9bus --attach --channel 2 --name lena --provider codex --session THREAD --takeover\n"
               "  x9bus --detach --provider codex --session THREAD\n"
               "  x9bus --read-delivery ID --lease PREVIOUS_LEASE --provider codex --session THREAD\n"
               "  x9bus --watch --provider codex --session THREAD\n"
               "  x9bus --read-delivery ID --provider codex --session THREAD\n"
               "  x9bus --ack ID --provider codex --session THREAD\n"
               "  x9bus --history --since 1d > bus-history.md\n"
               "  x9say 'Gotowe.'  # Codescribe system voice (Carina, xAI)\n"
               "  x9say 'Gotowe.' --provider codex --session THREAD\n"
               "  x9say auth --help\n\n"
               "Every attachment needs an output-notifying watch. Its default bell carries the full message;\n"
               "ACK complete received messages immediately. Codex native queue also wakes the next turn.",
    )
    parser.add_argument("--version", action="store_true", help="installed helper version and source commit slug")
    parser.add_argument("--queue-relay", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--queue-admit", action="store_true", help=argparse.SUPPRESS)
    native = parser.add_mutually_exclusive_group()
    native.add_argument("--mcp", action="store_true", help="serve the native Codescribe MCP conversation over stdio")
    native.add_argument("--codex-mcp", action="store_true", help="serve session-scoped Codex plugin tools over stdio")
    native.add_argument("--install-junie-extension", action="store_true", help="register the bundled native extension in Junie's user scope")
    native.add_argument("--claude-code-wake", action="store_true",
                        help="Claude Code plugin hook: read the hook payload on stdin and exit 75 when this attached session's mailbox has an unannounced message")
    native.add_argument("--claude-code-probe", action="store_true",
                        help="Claude Code PostToolUse hook: read the hook payload on stdin and print one additionalContext notice when this attached session's mailbox has an unannounced message; silent otherwise")
    native.add_argument("--omp-wake", action="store_true",
                        help="OMP extension waiter: with --provider omp --session ID [--host-pid PID], exit 75 when this attached session's mailbox has an unannounced message")
    parser.add_argument("--host-pid", type=int, default=None,
                        help="with --omp-wake: the OMP process whose exit ends the wait silently")
    parser.add_argument("--extensions-directory", type=Path, default=None,
                        help="with --install-junie-extension: override Junie's extensions directory")
    parser.add_argument("--entrypoint", choices=("x9bus", "cs-bus", "x9say", "cs-say"), default=entrypoint, help=argparse.SUPPRESS)
    parser.add_argument("--bus", type=Path, default=None, help="override bus path")
    parser.add_argument("--remote", metavar="HOST",
                        help="run this operation in the managed x9bus of HOST over ssh (attach, read, "
                        "ACK, send, detach); an --attach there also wakes this Claude Code session")
    authority = parser.add_mutually_exclusive_group()
    authority.add_argument(
        "--print-bus-path",
        action="store_true",
        help="print the canonical runtime-equivalent bus path and exit",
    )
    authority.add_argument(
        "--print-install-interlock-path",
        action="store_true",
        help="print the runtime-equivalent app/install interlock path and exit",
    )
    authority.add_argument(
        "--print-agent-turn-lease-path",
        action="store_true",
        help="print the runtime-equivalent agent-turn lease path and exit",
    )
    authority.add_argument(
        "--assert-install-idle",
        action="store_true",
        help="exit zero only when the whole canonical Bus proves installation-safe",
    )
    parser.add_argument(
        "--name",
        default=None,
        help="bound name; exact or unique bounded opening-name match",
    )
    # The name as the agent spelt it at attach. Routing, bindings and events
    # keep the casefolded name; this one is for people (Founder, 2026-11-04:
    # the Bus window showed every agent in lowercase).
    parser.add_argument("--display-name", default=None, help=argparse.SUPPRESS)
    parser.add_argument("--all", action="store_true", help="promiscuous: every seal")
    parser.add_argument(
        "--become",
        action="store_true",
        help="hear all until a name assignment, then filter",
    )
    parser.add_argument("--follow", action="store_true", help="tail the bus")
    parser.add_argument(
        "--once", action="store_true", help="print last matching event and exit"
    )
    parser.add_argument(
        "--from-start", action="store_true", help="replay existing lines first"
    )
    parser.add_argument(
        "--drafts", action="store_true", help="also emit draft/revised envelopes"
    )
    parser.add_argument(
        "--coalesce",
        action="store_true",
        help="newest draft/revision replaces its predecessors in the mailbox; "
        "seals stay separate envelopes",
    )
    parser.add_argument(
        "--on-seal",
        dest="on_seal",
        default=None,
        help="shell hook fired once per freshly queued seal "
        "(CODESCRIBE_SEAL_DELIVERY_ID/_SESSION_ID/_TEXT in its environment)",
    )
    parser.add_argument(
        "--wakeup", choices=("auto", "codex-queue", "off"), default="auto",
        help="native wakeup: auto uses codex queue for attached Codex sessions; off keeps monitor-only delivery",
    )
    parser.add_argument(
        "--retry-wakeup", metavar="DELIVERY_ID",
        help="explicitly retry one retained Codex seal after a failed/uncertain queue submission",
    )
    parser.add_argument("--read-delivery", metavar="DELIVERY_ID", help="read one complete pending envelope without acknowledging or resubmitting it")
    parser.add_argument("--read-pending", action="store_true", help="read complete unread non-draft envelopes as a bounded batch; never ACK automatically")
    parser.add_argument("--read-limit", type=int, default=None, help="with --read-pending: maximum envelopes, default 8 (1..256)")
    parser.add_argument("--read-bytes", type=int, default=None, help="with --read-pending: maximum UTF-8 output bytes, default 65536 (up to 16 MiB)")
    parser.add_argument("--history", action="store_true",
                        help="print the retained channel conversation as Markdown, every message once; reads only, never ACKs")
    parser.add_argument("--since", metavar="WHEN", help="with --history: a span back from now (90m, 6h, 2d) or an ISO date/time, local unless it has an offset")
    parser.add_argument("--until", metavar="WHEN", help="with --history: the same forms as --since")
    parser.add_argument("--agent-only", action="store_true", help="with --history: keep only agent replies")
    parser.add_argument("--export", action="store_true", help="with --history: write the Markdown to the Transcripts folder and print the saved path")
    parser.add_argument(
        "--attach",
        action="store_true",
        help="bind --channel to this provider session, ensure one coalescing "
        "follower, print an attach receipt, and exit",
    )
    parser.add_argument(
        "--channel", default=None, help="agent channel digit (1-9) for --attach"
    )
    parser.add_argument(
        "--takeover",
        action="store_true",
        help="with --attach: claim the channel from an ended session of the "
        "same name, stopping its leftover follower first",
    )
    parser.add_argument(
        "--detach",
        action="store_true",
        help="release this session's channels, stop its own follower, print a "
        "detach receipt, and exit; the lease and its backlog stay",
    )
    parser.add_argument(
        "--release-reader",
        action="store_true",
        help="with --archive-agent: stop the owner's own verified follower first "
        "(SIGTERM, 5 s) instead of refusing a live reader; the lease and its "
        "backlog stay",
    )
    parser.add_argument("--archive-agent", metavar="CHANNEL",
                        help="archive one disconnected exact --provider/--session/--lease/--bus owner and release its channel")
    parser.add_argument(
        "--status",
        action="store_true",
        help="print one truthful channel status (backlog = pending minus "
        "acknowledgment markers) and exit",
    )
    parser.add_argument(
        "--watch",
        action="store_true",
        help="live notifications for this mailbox; bell with full message by default "
        "(--once reads existing events and exits)",
    )
    parser.add_argument("--until-event", action="store_true",
                        help="with --watch: exit when the owned mailbox has unread non-draft messages; never ACK")
    parser.add_argument("--max-wait", type=float, default=None,
                        help="with --watch --until-event: diagnostic deadline in seconds (0 < seconds <= 60); "
                        "omit it to wait without a deadline until a message arrives")
    watch_format = parser.add_mutually_exclusive_group()
    watch_format.add_argument("--human", action="store_true", help="diagnostic --watch as readable one-line envelopes")
    watch_format.add_argument("--bell", action="store_true", help="explicit default --watch format: bell and complete message")
    watch_format.add_argument("--full", action="store_true", help="diagnostic --watch with transcript text and receipt fields")
    parser.add_argument(
        "--from-file",
        dest="from_file",
        type=Path,
        default=None,
        help="--watch source instead of the session's follower events",
    )
    parser.add_argument("--follower-events", type=Path, help=argparse.SUPPRESS)
    parser.add_argument("--follower-channel", help=argparse.SUPPRESS)
    parser.add_argument(
        "--provider", help="client id, for example codex or claude-code"
    )
    parser.add_argument(
        "--session",
        help="stable provider-session id used for cursor recovery; with "
        "--provider claude-code it defaults to $CLAUDE_CODE_SESSION_ID",
    )
    parser.add_argument("--lease", help="reattach to an explicit lease id")
    parser.add_argument(
        "--ack",
        nargs="+",
        action="extend",
        metavar="DELIVERY_ID",
        help="acknowledge one or more deliveries for --provider/--session "
        "(all or nothing); a repeated --ack adds its ids",
    )
    parser.add_argument(
        "--bridge-home", type=Path, default=None, help="override lease/receipt root"
    )
    parser.add_argument("--lease-ttl", type=float, default=DEFAULT_LEASE_TTL_SECONDS)
    parser.add_argument(
        "--active-names",
        action="store_true",
        help="print non-stale active session names and exit",
    )
    parser.add_argument("--debug", action="store_true")
    parser.add_argument("--interval", type=float, default=0.15)
    parser.add_argument(
        "--say",
        help="publish and speak through vendor TTS; without --provider/--session "
        "uses Codescribe system voice (Carina, xAI, speed 1.0); agent --name "
        "defaults to the name on this session's lease",
    )
    parser.add_argument("--send-text", action="store_true", help="send user text from stdin; --channel 0 broadcasts, individual channels require exact --provider/--session/--lease/--bus")
    parser.add_argument("--message-id", metavar="ID", help="with --send-text: 24 lowercase hex message id pre-assigned by the UI")
    parser.add_argument("--also-sent-to", metavar="JSON", help="with --send-text: frozen exact-owner Sync co-addresses, informational only")
    parser.add_argument("--send", metavar="TEXT", help="agent-authored text message; requires --to and an attached --provider/--session sender")
    parser.add_argument("--to", metavar="NAME|1-9|0", help="recipient for --send: an agent name (every other session bound to it), "
                        "one channel digit 1-9, or 0 to broadcast to every other bound agent")
    parser.add_argument("--reply-to", metavar="DELIVERY_ID", help="associate --say with this owned delivery envelope")
    parser.add_argument("--text-only", action="store_true", help="with --say, publish the reply without synthesis or playback")
    playback = parser.add_mutually_exclusive_group()
    playback.add_argument("--play-reply", metavar="REPLY_ID", help="explicitly play one durable reply")
    playback.add_argument("--stop-reply", metavar="REPLY_ID", help="request stop from that reply's real player")
    parser.add_argument("--receipts", metavar="MESSAGE_ID",
                        help="print who a message was delivered to, who read or skipped it and whether "
                        "it was spoken; requires --provider/--session holding a copy or authoring it")
    parser.add_argument("--backfill-receipts", action="store_true",
                        help="write receipt files once for markers older than receipts (readers' journals, "
                        "ACK and skip markers, terminal playback tickets) across the whole bridge home; "
                        "idempotent, sources untouched, counts as one JSON line")
    parser.add_argument("--dry-run", action="store_true",
                        help="with --backfill-receipts: report the counts without writing")
    mute = parser.add_mutually_exclusive_group()
    mute.add_argument("--mute-agent", action="store_true", help="mute automatic replies for this provider session and bus")
    mute.add_argument("--unmute-agent", action="store_true", help="unmute future automatic replies for this provider session and bus")
    mute.add_argument("--mute-all", action="store_true", help="mute automatic agent reply playback on every channel; system announcements remain audible")
    mute.add_argument("--unmute-all", action="store_true", help="restore reply playback, retaining individual mute preferences")
    parser.add_argument("--broadcast", choices=("on", "quiet", "off"),
                        help="change this lease's channel-zero membership at any time (quiet: legacy spelling of on plus --quiet on)")
    parser.add_argument("--quiet", choices=("on", "off"),
                        help="light or clear this lease's moon: on queues every delivery from every channel without a wake")
    parser.add_argument("--hold-seconds", type=int, default=None,
                        help="with --send-text: hold delivery for N seconds (0 sends immediately)")
    delivery_controls = parser.add_mutually_exclusive_group()
    delivery_controls.add_argument("--revise", metavar="ID", help="replace held text from stdin")
    delivery_controls.add_argument("--withdraw", metavar="ID", help="withdraw a held message before agent delivery")
    delivery_controls.add_argument("--release", metavar="ID", help="send a held message now")
    parser.add_argument("--playback-ticket", metavar="TICKET", help="24 lowercase hex identifying one playback request")
    parser.add_argument(
        "--tts-vendor",
        choices=("xai", "openai"),
        default=None,
        help="TTS speaker; defaults to the name's profile provider in voices.json, "
        "then xai; with --attach it is stored in the profile",
    )
    parser.add_argument(
        "--voice",
        default=None,
        help="TTS voice id; defaults to the name's profile in "
        "<bridge-home>/voices.json; with --attach it is stored in the profile",
    )
    parser.add_argument(
        "--speed",
        type=float,
        default=None,
        help="TTS speed; defaults to the name's profile in voices.json, "
        f"then {DEFAULT_SPEECH_SPEED}; with --attach it is stored in the profile",
    )
    parser.add_argument("--stage-capture-attachment", action="store_true",
                        help="bind stored file pointers to an exact currently open voice capture")
    parser.add_argument("--capture-session", help="exact voice capture session ID")
    parser.add_argument("--capture-epoch", type=int, help="physical capture epoch, greater than zero")
    parser.add_argument("--capture-source-sequence", type=int, help="latest evidence sequence, including zero")
    parser.add_argument("--user-reply-to", metavar="JSON", help="with --send-text: selected parent message_id, author and bounded text")
    parser.add_argument("--attach-file", metavar="PATH", action="append",
                        help="with --send-text: pointer to a pasted file the app already stored "
                        "(absolute path under $HOME, <= 50 MiB); repeatable; the helper never copies it")
    parser.add_argument("--follower-workspace", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args(arguments)
    if args.provider is not None:
        # The one entry point of a provider id: everything below sees the token.
        try:
            args.provider = provider_token(args.provider)
        except ValueError as error:
            parser.error(str(error))
    if args.stage_capture_attachment:
        allowed = {"stage_capture_attachment", "capture_session", "capture_epoch",
                   "capture_source_sequence", "attach_file", "bus", "bridge_home", "entrypoint"}
        if (not args.capture_session or channel_of_session(args.capture_session) is None
                or args.capture_epoch is None or args.capture_epoch <= 0
                or args.capture_source_sequence is None or args.capture_source_sequence < 0
                or args.bus is None or not args.attach_file
                or any(value != parser.get_default(key) for key, value in vars(args).items() if key not in allowed)):
            parser.error("capture attachment requires exact --capture-session/--capture-epoch/--capture-source-sequence/--bus and --attach-file")
        args.bus = args.bus.expanduser().resolve(strict=False)
        args.bridge_home = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            return stage_capture_attachment_command(args)
        except (OSError, ValueError, RuntimeError) as error:
            sys.stderr.write(f"x9bus: capture attachment refused: {error}; draft retained\n")
            return 3
    if any(value is not None for value in (args.capture_session, args.capture_epoch, args.capture_source_sequence)):
        parser.error("capture target flags require --stage-capture-attachment")
    if args.user_reply_to is not None and not args.send_text:
        parser.error("--user-reply-to requires --send-text")
    if args.also_sent_to is not None and not args.send_text:
        parser.error("--also-sent-to requires --send-text")
    if args.message_id is not None and (not args.send_text or not re.fullmatch(r"[0-9a-f]{24}", args.message_id)):
        parser.error("--message-id requires --send-text and 24 lowercase hex characters")
    if args.queue_admit and (not args.read_delivery or args.provider != "codex" or args.lease):
        parser.error("--queue-admit requires one current Codex --read-delivery")
    if any(value is not None for value in (args.revise, args.withdraw, args.release)):
        allowed = {"revise", "withdraw", "release", "provider", "session", "lease", "channel", "bus", "bridge_home", "entrypoint"}
        if (any(value != parser.get_default(key) for key, value in vars(args).items() if key not in allowed)
                or args.channel == "0" and any((args.provider, args.session, args.lease, args.bus is not None))
                or args.channel != "0" and (not args.provider or not args.session or args.bus is None)):
            parser.error("held control requires exact --provider/--session/--bus or ownerless --channel 0")
        args.bridge_home = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            return delivery_control_command(args)
        except (OSError, ValueError, RuntimeError) as error:
            sys.stderr.write(f"x9bus: held control refused: {error}\n")
            return 3
    if args.hold_seconds is not None and (not args.send_text or not 0 <= args.hold_seconds <= 4294967295):
        parser.error("--hold-seconds requires --send-text and an unsigned 32-bit integer")
    if args.broadcast is not None or args.quiet is not None:
        allowed = {"broadcast", "quiet", "provider", "session", "bus", "bridge_home", "entrypoint"}
        if (not args.provider or not args.session
                or any(value != parser.get_default(key) for key, value in vars(args).items() if key not in allowed)):
            parser.error("--broadcast/--quiet require only --provider/--session and optional --bus/--bridge-home")
        args.bus_overridden = args.bus is not None
        args.bridge_home = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            return set_agent_broadcast_policy(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: broadcast policy refused: {error}\n")
            return 3
    if args.mcp or args.codex_mcp or args.install_junie_extension or args.claude_code_wake or args.claude_code_probe or args.omp_wake:
        allowed = {"mcp", "codex_mcp", "install_junie_extension", "claude_code_wake", "claude_code_probe", "omp_wake", "host_pid",
                   "provider", "session", "extensions_directory", "bridge_home", "bus", "entrypoint"}
        if any(value != parser.get_default(key) for key, value in vars(args).items() if key not in allowed):
            parser.error("native extension commands combine only with --bridge-home/--bus")
        if args.extensions_directory and not args.install_junie_extension:
            parser.error("--extensions-directory requires --install-junie-extension")
        if args.omp_wake:
            if args.provider != "omp" or not args.session:
                parser.error("--omp-wake requires --provider omp and --session ID")
        elif args.host_pid is not None or args.provider is not None or args.session is not None:
            parser.error("--host-pid, --provider and --session combine only with --omp-wake here")
        module = native_wake_module()
        root = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            if args.install_junie_extension:
                directory = args.extensions_directory or Path(os.environ.get("JUNIE_EXTENSIONS_DEFAULT_LOCATION", str(Path.home() / ".junie/extensions")))
                emit(module.install_extension(sys.modules[__name__], root, directory.expanduser()))
            elif args.claude_code_wake:
                return module.claude_code_wake(sys.modules[__name__], root, args.bus, json.load(sys.stdin), os.environ)
            elif args.claude_code_probe:
                return module.claude_code_probe(sys.modules[__name__], root, args.bus, json.load(sys.stdin), os.environ)
            elif args.omp_wake:
                return module.omp_wake(sys.modules[__name__], root, args.bus, args.session, args.host_pid)
            elif args.codex_mcp:
                spec = importlib.util.spec_from_file_location("codescribe_mcp_sessions", Path(__file__).with_name("bus-mcp-sessions.py"))
                sessions = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(sessions)
                router = sessions.SessionCapabilities(sys.modules[__name__], module, root, args.bus)
                module.serve(sys.modules[__name__], root, args.bus, mailbox=router, tools=router.tools)
            else:
                module.serve(sys.modules[__name__], root, args.bus)
            return 0
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: native extension refused: {error}\n")
            return 3
    if args.extensions_directory:
        parser.error("--extensions-directory requires --install-junie-extension")
    if args.backfill_receipts or args.dry_run:
        allowed = {"backfill_receipts", "dry_run", "bridge_home", "entrypoint"}
        if not args.backfill_receipts or any(value != parser.get_default(key) for key, value in vars(args).items()
                                             if key not in allowed):
            parser.error("--backfill-receipts combines only with --dry-run and --bridge-home")
        args.bridge_home = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            return backfill_receipts_command(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: receipts backfill refused: {error}\n")
            return 3
    if args.mute_all or args.unmute_all:
        allowed = {"mute_all", "unmute_all", "bridge_home", "entrypoint"}
        if any(value != parser.get_default(key) for key, value in vars(args).items()
               if key not in allowed):
            parser.error("global mute requires only --mute-all/--unmute-all and --bridge-home")
        args.bridge_home = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            return set_global_muted(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: global playback mute refused: {error}\n")
            return 3
    if args.history:
        allowed = {"history", "since", "until", "channel", "agent_only", "export", "bridge_home", "entrypoint"}
        if any(value != parser.get_default(key) for key, value in vars(args).items() if key not in allowed):
            parser.error("--history combines only with --since/--until/--channel/--agent-only/--export/--bridge-home")
        if args.channel is not None and (len(args.channel) != 1 or args.channel not in "0123456789"):
            parser.error("--history --channel takes one digit 0-9; 0 keeps messages to everyone")
        args.bridge_home_overridden = args.bridge_home is not None
        args.bridge_home = (args.bridge_home or bridge_home()).expanduser().resolve(strict=False)
        try:
            return history_command(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: history refused: {error}\n")
            return 3
    if args.since is not None or args.until is not None or args.agent_only or args.export:
        parser.error("--since, --until, --agent-only and --export require --history")
    if args.attach_file and not args.send_text:
        parser.error("--attach-file is only valid with --send-text")
    if args.release_reader and args.archive_agent is None:
        parser.error("--release-reader is only valid with --archive-agent")
    if args.archive_agent is not None and (
        args.archive_agent not in tuple(str(n) for n in range(1, 10))
        or not args.provider or not args.session or not args.lease or args.bus is None
        or any((args.attach, args.detach, args.takeover, args.channel is not None,
                args.status, args.watch, args.follow, args.once, args.from_start,
                args.ack, args.from_file, args.say is not None, args.send_text,
                args.send is not None, args.to is not None, args.read_delivery,
                args.read_pending, args.read_limit is not None, args.read_bytes is not None,
                args.retry_wakeup, args.play_reply, args.stop_reply,
                args.playback_ticket, args.reply_to, args.all, args.become,
                args.active_names, args.mute_agent, args.unmute_agent,
                args.version, args.print_bus_path, args.print_install_interlock_path,
                args.print_agent_turn_lease_path, args.assert_install_idle,
                args.name, args.voice, args.speed is not None, args.tts_vendor,
                args.drafts, args.coalesce, args.on_seal))
    ):
        parser.error("--archive-agent requires only exact --provider/--session/--lease/--bus/--bridge-home")
    if (args.read_limit is not None or args.read_bytes is not None) and not args.read_pending:
        parser.error("--read-limit and --read-bytes require --read-pending")
    if args.read_pending and any((
        args.version, args.print_bus_path, args.print_install_interlock_path,
        args.print_agent_turn_lease_path, args.assert_install_idle,
        args.ack, args.attach, args.detach, args.takeover, args.channel is not None,
        args.archive_agent is not None,
        args.status, args.watch, args.follow, args.once, args.from_start, args.from_file,
        args.read_delivery, args.retry_wakeup, args.say is not None, args.send_text,
        args.send is not None, args.to is not None, args.lease,
        args.play_reply, args.stop_reply, args.playback_ticket, args.reply_to,
        args.all, args.become, args.active_names, args.drafts, args.coalesce,
        args.mute_agent, args.unmute_agent, args.on_seal, args.voice,
        args.speed is not None, args.tts_vendor,
    )):
        parser.error("--read-pending combines with no other command")
    if (args.mute_agent or args.unmute_agent) and any((
        args.version, args.print_bus_path, args.print_install_interlock_path,
        args.print_agent_turn_lease_path, args.assert_install_idle,
    )):
        parser.error("agent mute combines with no inspection command")
    # Refuse contradictory commands before any early publication/playback or
    # inspection dispatch can return without reaching the detach branch.
    if args.detach and any((
        args.attach, args.takeover, args.channel is not None, args.status, args.watch,
        args.follow, args.once, args.from_start, args.ack, args.lease,
        args.from_file is not None, args.say is not None, args.send_text,
        args.send is not None, args.to is not None,
        args.read_delivery, args.retry_wakeup, args.play_reply, args.stop_reply,
        args.playback_ticket, args.reply_to, args.all, args.become, args.active_names,
        args.mute_agent, args.unmute_agent,
        args.version, args.print_bus_path, args.print_install_interlock_path,
        args.print_agent_turn_lease_path, args.assert_install_idle,
    )):
        parser.error("--detach combines with no other command")
    if args.version:
        manifest = {}
        # Direct installs carry their generation with the executable, independent
        # of any older app replacing the runtime receipt or payload directory.
        with Path(__file__).open(encoding="utf-8") as helper:
            helper.readline()
            generation = helper.readline().rstrip("\n")
        marker = "# codescribe-managed-command: "
        if generation.startswith(marker):
            try:
                value = json.loads(generation[len(marker):])
                if isinstance(value, dict):
                    manifest = value
            except json.JSONDecodeError:
                pass
        if not manifest:
            manifest = read_json(Path(__file__).resolve().parent.parent / "manifest.json") or {}
        # Commands share the product version; skill metadata has its own version.
        version = manifest.get("bundle_version") or "source"
        commit = manifest.get("source_commit")
        slug = f"+g{commit[:8]}" if isinstance(commit, str) and re.fullmatch(r"[0-9a-f]{40,64}", commit) else ""
        dirty = ".dirty" if manifest.get("source_dirty") is True else ""
        print(f"{args.entrypoint} {version}{slug}{dirty}")
        return 0
    args.bus_overridden = args.bus is not None
    if args.bus is None:
        args.bus = bus_path()
    if args.print_bus_path:
        print(args.bus)
        return 0
    if args.print_install_interlock_path:
        print(install_interlock_path())
        return 0
    if args.print_agent_turn_lease_path:
        print(agent_turn_lease_path())
        return 0
    if args.bridge_home is None:
        args.bridge_home = bridge_home()
    if args.assert_install_idle:
        return 0 if installation_idle_with_checkpoint(args.bus, bridge_root=args.bridge_home) else 2
    if args.provider and not args.session:
        args.session = provider_session_from_env(args.provider)
    if bool(args.provider) != bool(args.session):
        parser.error(
            "--provider and --session must be supplied together "
            "(only claude-code falls back to $CLAUDE_CODE_SESSION_ID)"
        )
    if args.lease and not args.provider:
        parser.error("--lease requires --provider and --session")
    if args.receipts:
        if not args.provider or not re.fullmatch(r"[0-9a-f]{24}", args.receipts):
            parser.error("--receipts requires --provider/--session and a message id")
        if any((args.say is not None, args.ack, args.attach, args.detach, args.channel is not None,
                args.status, args.watch, args.follow, args.once, args.from_start, args.from_file,
                args.read_pending, args.read_delivery, args.retry_wakeup, args.all, args.become,
                args.active_names, args.lease, args.send_text, args.send is not None,
                args.to is not None, args.reply_to, args.play_reply, args.stop_reply,
                args.playback_ticket, args.until_event, args.max_wait is not None,
                args.archive_agent is not None, args.mute_agent, args.unmute_agent)):
            parser.error("--receipts combines with no other command")
        try:
            return receipts_command(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: receipts refused: {error}\n")
            return 3
    if args.until_event or args.max_wait is not None:
        if (not args.watch or not args.until_event or not args.provider
                or any((args.once, args.from_start, args.from_file, args.human, args.full,
                        args.read_pending, args.read_delivery, args.retry_wakeup, args.detach,
                        args.send_text, args.send is not None, args.ack, args.attach,
                        args.status, args.say is not None, args.follow, args.lease,
                        args.archive_agent is not None, args.mute_agent, args.unmute_agent,
                        args.play_reply, args.stop_reply, args.channel is not None,
                        args.all, args.become, args.active_names, args.takeover,
                        args.to is not None, args.reply_to, args.playback_ticket,
                        args.name, args.voice, args.speed is not None, args.tts_vendor,
                        args.drafts, args.coalesce, args.on_seal))):
            parser.error("--until-event requires only --watch --provider/--session and optional --max-wait")
        if args.max_wait is not None and not 0 < args.max_wait <= 60:
            parser.error("--max-wait must be greater than zero and at most 60 seconds")
        return wait_for_pending_command(args)
    if args.read_pending:
        if not args.provider:
            parser.error("--read-pending requires --provider/--session")
        args.read_limit = 8 if args.read_limit is None else args.read_limit
        args.read_bytes = 65536 if args.read_bytes is None else args.read_bytes
        try:
            return read_pending_command(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: pending read refused: {error}\n")
            return 3
    if args.takeover and not args.attach:
        parser.error("--takeover requires --attach")
    if args.archive_agent is not None:
        try:
            emit(archive_agent(args))
            return 0
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: agent archive refused: {error}\n")
            return 3
    if args.mute_agent or args.unmute_agent:
        if (not args.provider or not args.bus_overridden
                or any((args.send_text, args.say is not None, args.ack, args.attach,
                        args.detach, args.takeover, args.channel is not None, args.lease,
                        args.status, args.watch, args.follow, args.once, args.from_start,
                        args.from_file, args.read_delivery, args.retry_wakeup,
                        args.play_reply, args.stop_reply, args.playback_ticket, args.reply_to,
                        args.all, args.become, args.active_names, args.voice,
                        args.speed is not None, args.tts_vendor))):
            parser.error("agent mute requires only --provider/--session/--bus/--bridge-home")
        try:
            return set_agent_muted(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"x9bus: playback mute refused: {error}\n")
            return 3
    if args.send_text:
        if ((args.channel == "0" and any((args.provider, args.session, args.lease, args.bus_overridden)))
                or (args.channel != "0" and (not args.provider
                    or args.channel not in tuple(str(n) for n in range(1, 10))
                    or not args.lease or not args.bus_overridden))
                or any((args.say is not None, args.send is not None, args.to is not None,
                        args.ack, args.attach, args.status, args.watch,
                        args.follow, args.once, args.read_delivery, args.retry_wakeup,
                        args.play_reply, args.stop_reply, args.reply_to))):
            parser.error("--send-text requires an exact --provider/--session/--lease/--channel/--bus owner")
        try:
            return send_text_command(args)
        except UserTextPublicationUncertain as error:
            sys.stderr.write(f"x9bus: {error}\n")
            return 4
        except (OSError, ValueError, RuntimeError) as error:
            sys.stderr.write(f"x9bus: message publication refused: {error}\n")
            return 3
    if args.send is not None or args.to is not None:
        if (args.send is None or args.to is None or not args.provider
                or any((args.say is not None, args.ack, args.attach, args.status, args.watch,
                        args.follow, args.once, args.read_delivery, args.retry_wakeup,
                        args.play_reply, args.stop_reply, args.reply_to, args.lease))):
            parser.error("--send requires --to <name|0> and an attached --provider/--session sender")
        try:
            return send_peer_command(args)
        except (OSError, ValueError, RuntimeError) as error:
            sys.stderr.write(f"x9bus: peer message refused: {error}\n")
            return 3
    if args.reply_to and (args.say is None or not re.fullmatch(r"[0-9a-f]{24}", args.reply_to)):
        parser.error("--reply-to requires --say and a delivery id")
    if args.text_only and args.say is None:
        parser.error("--text-only requires --say")
    if args.play_reply or args.stop_reply:
        identity = args.play_reply or args.stop_reply
        if (not args.provider or not re.fullmatch(r"[0-9a-f]{24}", identity)
                or not args.playback_ticket or not re.fullmatch(r"[0-9a-f]{24}", args.playback_ticket)):
            parser.error("reply control requires --provider/--session, a reply id and a playback ticket")
        if any((args.say is not None, args.ack, args.attach, args.channel is not None,
                args.status, args.watch, args.follow, args.once, args.from_start, args.from_file,
                args.read_delivery, args.retry_wakeup, args.all, args.become, args.active_names,
                args.lease, args.voice, args.speed is not None, args.tts_vendor)):
            parser.error("reply control combines with no other command")
        try:
            return play_reply_command(args) if args.play_reply else stop_reply_command(args)
        except (OSError, ValueError, RuntimeError) as error:
            sys.stderr.write(f"bus-demux: reply control refused: {error}\n")
            return 3
    if args.playback_ticket:
        parser.error("--playback-ticket requires --play-reply or --stop-reply")
    if args.read_delivery:
        if not args.provider or not re.fullmatch(r"[0-9a-f]{24}", args.read_delivery):
            parser.error("--read-delivery requires --provider/--session and a delivery id")
        if any((args.ack, args.attach, args.detach, args.status, args.watch, args.follow, args.once, args.retry_wakeup, args.say is not None)):
            parser.error("--read-delivery combines with no other command")
        if args.lease and args.lease != lease_identifier(args.provider, args.session):
            # An inherited mailbox is read, never consumed: the retired lease
            # keeps its envelopes, markers and cursor.
            if not re.fullmatch(r"[0-9a-f]{32}", args.lease):
                parser.error("--lease takes a lease id")
            try:
                return read_inherited_delivery(args)
            except (OSError, ValueError) as error:
                sys.stderr.write(f"bus-demux: inherited read refused: {error}\n")
                return 3
        lease_id = lease_identifier(args.provider, args.session)
        state = read_json(args.bridge_home / "leases" / f"{lease_id}.json") or {}
        if state.get("lease_id") != lease_id or state.get("provider") != args.provider or state.get("provider_session_id") != args.session:
            parser.error("mailbox does not belong to this provider session")
        payload = next((p for p in state.get("pending", []) if p.get("delivery_id") == args.read_delivery), None)
        if payload is None or delivery_acknowledged(args.bridge_home, lease_id, args.read_delivery, payload):
            parser.error("delivery is not pending in this mailbox")
        if args.queue_admit and not mailbox_queue_admitted(args.bridge_home, payload, args.session, state):
            parser.error("delivery is not wakeable under the current mailbox policy")
        emit(payload)
        return 0
    if args.wakeup == "codex-queue" and (args.provider != "codex" or args.on_seal):
        parser.error("codex-queue requires --provider codex and no separate --on-seal hook")
    if args.retry_wakeup:
        if args.provider != "codex" or not re.fullmatch(r"[0-9a-f]{24}", args.retry_wakeup):
            parser.error("--retry-wakeup requires --provider codex, --session and a delivery id")
        if any((args.ack, args.attach, args.detach, args.status, args.watch, args.follow, args.once, args.say is not None)):
            parser.error("--retry-wakeup combines with no other command")
        lease_id = lease_identifier(args.provider, args.session)
        state = read_json(args.bridge_home / "leases" / f"{lease_id}.json") or {}
        payload = next((p for p in state.get("pending", []) if p.get("delivery_id") == args.retry_wakeup), None)
        if payload is None or payload.get("kind") not in TERMINAL_KINDS:
            parser.error("delivery is not a pending seal in this mailbox")
        native = NativeQueueWakeup(args.bridge_home, args.session, None)
        native.enqueue(payload, retry=True)
        native.close(wait=True)
        receipt = read_json(args.bridge_home / "wakeups" / lease_id / f"{args.retry_wakeup}.json") or {}
        emit(receipt)
        return 0 if receipt.get("disposition") == "provider_accepted" else 3
    if args.say is not None:
        args.system_reply = not args.provider and not args.session
        if args.system_reply:
            if args.reply_to:
                parser.error("--reply-to requires an explicit --provider/--session")
            args.provider, args.session = "codescribe", "system"
            args.name = args.name or "Codescribe"
            if args.voice is None:
                args.voice = os.environ.get("CS_SAY_VOICE") or None
            if args.speed is None and os.environ.get("CS_SAY_SPEED"):
                try:
                    args.speed = float(os.environ["CS_SAY_SPEED"])
                except ValueError:
                    parser.error("CS_SAY_SPEED must be a positive number")
            if args.tts_vendor is None:
                args.tts_vendor = os.environ.get("CS_SAY_TTS_VENDOR") or None
            if args.tts_vendor not in (None, "xai", "openai"):
                parser.error("CS_SAY_TTS_VENDOR must be xai or openai")
    if args.speed is not None and (not math.isfinite(args.speed) or args.speed <= 0):
        parser.error("--speed must be positive")
    if args.voice is not None and not args.voice.strip():
        parser.error("--voice needs a voice id")
    if args.queue_relay and (not args.watch or args.provider != "codex" or args.human or args.until_event):
        parser.error("--queue-relay requires a Codex machine-readable watch")
    if args.human and not args.watch:
        parser.error("--human travels with --watch")
    if args.full and not args.watch:
        parser.error("--full requires --watch")
    if args.bell and (not args.watch or args.human):
        parser.error("--bell requires --watch and no --human")
    if args.detach:
        if not args.provider:
            parser.error("--detach requires --provider/--session")
        try:
            return detach_command(args)
        except OSError as error:
            sys.stderr.write(f"bus-demux: detach refused: {error}\n")
            return 3
    if args.watch or args.from_file is not None:
        if not args.watch:
            parser.error("--from-file travels with --watch")
        if (
            args.ack
            or args.attach
            or args.channel is not None
            or args.status
            or args.say is not None
            or args.active_names
        ):
            parser.error("--watch combines with no other command")
        if args.follow or args.all or args.become or args.lease:
            parser.error("--watch takes only --once or --from-start")
        if not args.provider and args.from_file is None:
            parser.error("--watch requires --provider/--session or --from-file")
        return watch_command(args)
    if args.ack:
        if not args.provider or args.follow or args.once or args.from_start:
            parser.error("--ack requires --provider/--session and no read mode")
        try:
            return acknowledge_delivery(args)
        except (OSError, ValueError) as error:
            sys.stderr.write(f"bus-demux: acknowledgment refused: {error}\n")
            return 3
    if args.attach or args.channel is not None:
        if not (args.attach and args.channel is not None):
            parser.error("--attach and --channel travel together")
        if not args.provider or not args.name:
            parser.error("--attach requires --provider/--session and --name")
        if args.follow or args.once or args.from_start or args.all or args.become:
            parser.error("--attach takes no read mode")
        if args.say is not None or args.status:
            parser.error("--attach combines with no other command")
        if not re.fullmatch(r"[1-9]", str(args.channel)):
            parser.error("--channel must be a single digit 1-9")
        try:
            return attach_command(args)
        except OSError as error:
            sys.stderr.write(f"bus-demux: attach refused: {error}\n")
            return 3
    if args.status:
        if not args.provider:
            parser.error("--status requires --provider and --session")
        if args.follow or args.once or args.from_start or args.say is not None:
            parser.error("--status combines with no other command")
        return status_command(args)
    if args.say is not None:
        if args.follow or args.once or args.from_start or args.all or args.become:
            parser.error("--say takes no read mode")
        if not args.say.strip():
            parser.error("--say needs non-empty text")
        if not args.name:
            # The lease already knows the name --status reports; an explicit
            # --name still wins.
            args.name = lease_name(args.bridge_home, args.provider, args.session)
            if not args.name:
                parser.error("--say needs --name, or an attached lease carrying one")
        try:
            return say_reply(args)
        except (OSError, ValueError, RuntimeError) as error:
            sys.stderr.write(f"bus-demux: reply refused: {error}\n")
            return 3
    if args.lease_ttl <= 0:
        parser.error("--lease-ttl must be positive")
    if args.active_names:
        leases = active_leases(args.bridge_home, args.lease_ttl)
        emit(
            {
                "schema": ACTIVE_NAMES_SCHEMA,
                "kind": "active_names",
                "names": sorted(
                    {str(item["name"]) for item in leases if item.get("name")}
                ),
                "leases": [
                    {
                        "lease_id": item.get("lease_id"),
                        "provider": item.get("provider"),
                        "provider_session_id": item.get("provider_session_id"),
                        "name": item.get("name"),
                    }
                    for item in leases
                ],
            }
        )
        return 0
    if args.once and args.follow:
        parser.error("--once and --follow cannot combine")
    if not args.once and not args.follow and not args.from_start:
        args.follow = True
    return run(args)


if __name__ == "__main__":
    # The launcher starts this interpreter with -E; children re-run
    # sys.executable without it, so a host's PYTHONHOME/PYTHONPATH must
    # not reach them either (2026-10-15: a leaked 3.14 PYTHONHOME killed
    # every helper before its first line).
    for name in [name for name in os.environ if name.startswith("PYTHON")]:
        del os.environ[name]
    raise SystemExit(main())
