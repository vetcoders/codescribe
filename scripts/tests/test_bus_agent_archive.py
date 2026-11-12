"""Founder archive action releases only a dead exact owner, preserving history."""
import argparse
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HELPER = Path(__file__).resolve().parents[1] / "bus-demux.py"
SPEC = importlib.util.spec_from_file_location("bus_agent_archive", HELPER)
DEMUX = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = DEMUX
SPEC.loader.exec_module(DEMUX)


class AgentArchiveTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve() / "bridge"
        self.bus = Path(temporary.name).resolve() / "messages.jsonl"
        self.bus.write_text('{"text":"Iwo Iwo Iwo Iwo Iwo"}\n')
        self.provider, self.session, self.channel = "codex", "dead-session", "4"
        self.lease_id = DEMUX.lease_identifier(self.provider, self.session)
        self.lease = self.root / "leases" / f"{self.lease_id}.json"
        DEMUX.atomic_json(self.lease, {
            "schema": DEMUX.LEASE_SCHEMA, "provider": self.provider,
            "provider_session_id": self.session, "lease_id": self.lease_id,
            "name": "adam", "bus": str(self.bus), "cursor": 371,
            "pending": [{"delivery_id": "1" * 24, "text": "Unread take"}],
        })
        DEMUX.write_channel_binding(self.root, self.channel, "adam", self.provider, self.session)
        self.binding = self.root / DEMUX.AUDIENCE_BINDING_FILENAME
        self.archive = self.root / "archives" / f"{self.lease_id}-{self.channel}.json"
        self.arguments = argparse.Namespace(bridge_home=self.root, provider=self.provider,
            session=self.session, lease=self.lease_id, archive_agent=self.channel, bus=self.bus)
        self.original_lease, self.original_bus = self.lease.read_bytes(), self.bus.read_bytes()

    def assert_history_preserved(self):
        self.assertEqual(self.lease.read_bytes(), self.original_lease)
        self.assertEqual(self.bus.read_bytes(), self.original_bus)
        self.assertFalse((self.root / "acknowledgments").exists())

    def test_cli_archives_dead_owner_and_frees_channel_without_consuming_history(self):
        command = [sys.executable, str(HELPER), "--archive-agent", self.channel,
            "--provider", self.provider, "--session", self.session, "--lease", self.lease_id,
            "--bus", str(self.bus), "--bridge-home", str(self.root)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        receipt = json.loads(result.stdout)
        self.assertTrue(receipt["released"])
        self.assertEqual(receipt["name"], "adam")
        self.assertNotIn(self.channel, DEMUX.read_json(self.binding)["bindings"])
        self.assertEqual(DEMUX.read_json(self.archive), receipt)
        self.assert_history_preserved()
        # The exact operation is repeatable; a new session can use the freed digit.
        self.assertEqual(DEMUX.archive_agent(self.arguments), receipt)
        DEMUX.write_channel_binding(self.root, self.channel, "new-agent", "codex", "new-session")
        before = self.binding.read_bytes()
        with self.assertRaisesRegex(ValueError, "owner changed"):
            DEMUX.archive_agent(self.arguments)
        self.assertEqual(self.binding.read_bytes(), before)
        self.assert_history_preserved()

    def test_stale_click_does_not_archive_a_replacement_owner(self):
        with DEMUX.channel_bindings(self.root) as bindings:
            bindings[self.channel]["provider_session_id"] = "replacement"
        before = self.binding.read_bytes()
        with self.assertRaisesRegex(ValueError, "owner changed"):
            DEMUX.archive_agent(self.arguments)
        self.assertEqual(self.binding.read_bytes(), before)
        self.assertFalse(self.archive.exists())

    def test_live_pid_and_exclusive_lease_both_refuse_without_signaling(self):
        before = self.binding.read_bytes()
        state = DEMUX.read_json(self.lease)
        state["pid"] = os.getpid()
        DEMUX.atomic_json(self.lease, state)
        with mock.patch.object(os, "kill", wraps=os.kill) as signaling:
            with self.assertRaisesRegex(ValueError, "alive"):
                DEMUX.archive_agent(self.arguments)
            self.assertTrue(all(call.args[1] == 0 for call in signaling.call_args_list))
        self.lease.write_bytes(self.original_lease)
        with open(self.lease.with_suffix(".lock"), "a+b") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with self.assertRaisesRegex(ValueError, "running"):
                DEMUX.archive_agent(self.arguments)
        self.assertEqual(self.binding.read_bytes(), before)
        self.assertFalse(self.archive.exists())
        self.assert_history_preserved()

    def test_unreadable_or_wrong_bus_mailbox_keeps_channel(self):
        before = self.binding.read_bytes()
        for content in [b"{broken", json.dumps({**DEMUX.read_json(self.lease), "bus": "/wrong"}).encode()]:
            self.lease.write_bytes(content)
            with self.assertRaisesRegex(ValueError, "mailbox"):
                DEMUX.archive_agent(self.arguments)
            self.assertEqual(self.binding.read_bytes(), before)
            self.assertFalse(self.archive.exists())

    def test_metadata_failure_and_binding_failure_preserve_ownership(self):
        before = self.binding.read_bytes()
        original = DEMUX.atomic_json
        for rejected in [self.archive, self.binding]:
            def publish(path, value):
                if path == rejected:
                    raise OSError("fixture write refused")
                return original(path, value)
            with mock.patch.object(DEMUX, "atomic_json", side_effect=publish):
                with self.assertRaises(OSError):
                    DEMUX.archive_agent(self.arguments)
            self.assertEqual(self.binding.read_bytes(), before)
            self.assert_history_preserved()

    def test_only_selected_channel_is_released(self):
        DEMUX.write_channel_binding(self.root, "7", "adam", self.provider, self.session)
        DEMUX.archive_agent(self.arguments)
        self.assertIn("7", DEMUX.read_json(self.binding)["bindings"])
        self.assert_history_preserved()

    def test_release_reader_stops_only_a_verified_live_follower_then_archives(self):
        """Founder's drawer click on a live-but-silent agent (2026-10-14)."""
        before = self.binding.read_bytes()
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        self.addCleanup(lambda: child.poll() is None and (child.kill(), child.wait()))
        state = DEMUX.read_json(self.lease)
        state["pid"] = child.pid
        DEMUX.atomic_json(self.lease, state)
        original_lease = self.lease.read_bytes()
        release = argparse.Namespace(**vars(self.arguments), release_reader=True)

        # An unverifiable reader is never signalled: identity first, then SIGTERM.
        with mock.patch.object(DEMUX, "verified_follower", return_value=False):
            with mock.patch.object(os, "kill", wraps=os.kill) as signaling:
                with self.assertRaisesRegex(ValueError, "could not be verified"):
                    DEMUX.archive_agent(release)
                self.assertTrue(all(call.args[1] == 0 for call in signaling.call_args_list))
        self.assertIsNone(child.poll())
        self.assertEqual(self.binding.read_bytes(), before)
        self.assertFalse(self.archive.exists())

        # Without the flag the live reader still wins, exactly as before.
        with mock.patch.object(DEMUX, "verified_follower", return_value=True):
            with self.assertRaisesRegex(ValueError, "alive"):
                DEMUX.archive_agent(self.arguments)
            self.assertIsNone(child.poll())

            receipt = DEMUX.archive_agent(release)
        self.assertIsNotNone(child.wait(timeout=5), "the verified follower was stopped")
        self.assertTrue(receipt["released"])
        self.assertNotIn(self.channel, DEMUX.read_json(self.binding)["bindings"])
        self.assertEqual(DEMUX.read_json(self.archive), receipt)
        # The lease keeps its backlog and pid record; only the binding changed.
        self.assertEqual(self.lease.read_bytes(), original_lease)
        self.assertEqual(self.bus.read_bytes(), self.original_bus)
        self.assertFalse((self.root / "acknowledgments").exists())

    def test_verified_follower_accepts_sibling_x9bus_and_bus_demux_entrypoints(self):
        """A follower launched via bus-demux.py is verifiable when archived via x9bus (and vice versa)."""
        bin_dir = self.root.parent / "local-bin"
        bin_dir.mkdir(parents=True, exist_ok=True)
        demux = bin_dir / "bus-demux.py"
        x9bus = bin_dir / "x9bus"
        demux.write_text("#!/usr/bin/env python3\n")
        x9bus.write_text("#!/usr/bin/env python3\n")
        foreign = self.root.parent / "foreign" / "x9bus"
        foreign.parent.mkdir(parents=True, exist_ok=True)
        foreign.write_text("#!/usr/bin/env python3\n")

        self.assertTrue(DEMUX.same_helper_entrypoint(demux, self.root, current=x9bus))
        self.assertTrue(DEMUX.same_helper_entrypoint(x9bus, self.root, current=demux))
        self.assertFalse(DEMUX.same_helper_entrypoint(foreign, self.root, current=x9bus))

        identity = {
            "started": "Tue Nov 10 17:00:00 2026",
            "command": (
                f"{sys.executable} {demux} --bus {self.bus} --bridge-home {self.root} "
                f"--provider {self.provider} --session {self.session} --follow"
            ),
        }
        state = DEMUX.read_json(self.lease)
        state["pid"] = 42424
        state["process_identity"] = identity
        DEMUX.atomic_json(self.lease, state)
        with mock.patch.object(DEMUX, "process_identity", return_value=identity), \
                mock.patch.object(DEMUX, "__file__", str(x9bus)):
            self.assertTrue(DEMUX.verified_follower(self.root, self.lease_id, self.session, 42424))

    def test_release_reader_stale_click_refuses_before_signalling(self):
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        self.addCleanup(lambda: child.poll() is None and (child.kill(), child.wait()))
        state = DEMUX.read_json(self.lease)
        state["pid"] = child.pid
        DEMUX.atomic_json(self.lease, state)
        with DEMUX.channel_bindings(self.root) as bindings:
            bindings[self.channel]["provider_session_id"] = "replacement"
        release = argparse.Namespace(**vars(self.arguments), release_reader=True)
        with mock.patch.object(DEMUX, "verified_follower", return_value=True):
            with self.assertRaisesRegex(ValueError, "owner changed"):
                DEMUX.archive_agent(release)
        self.assertIsNone(child.poll(), "a replacement owner's reader is never touched")

    def test_release_reader_requires_archive_agent(self):
        result = subprocess.run([sys.executable, str(HELPER), "--release-reader",
            "--provider", self.provider, "--session", self.session, "--bridge-home", str(self.root)],
            capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("--release-reader is only valid with --archive-agent", result.stderr)

    def test_contradictory_commands_refuse_before_any_side_effect(self):
        before = self.binding.read_bytes()
        for extra in [["--version"], ["--detach"], ["--ack", "1" * 24]]:
            result = subprocess.run([sys.executable, str(HELPER), "--archive-agent", self.channel,
                "--provider", self.provider, "--session", self.session, "--lease", self.lease_id,
                "--bus", str(self.bus), "--bridge-home", str(self.root), *extra],
                capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertEqual(self.binding.read_bytes(), before)
            self.assertFalse(self.archive.exists())
        self.assert_history_preserved()


if __name__ == "__main__":
    unittest.main()
