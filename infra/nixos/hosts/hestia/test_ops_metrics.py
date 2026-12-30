"""Unit tests for ops-metrics.py (T3 queries, heavy status, Gatus, offline sources, payload)."""

from __future__ import annotations

import importlib.util
import json
import sqlite3
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr
from io import StringIO
from pathlib import Path
from unittest.mock import patch

MODULE_PATH = Path(__file__).with_name("ops-metrics.py")
SPEC = importlib.util.spec_from_file_location("ops_metrics", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
om = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(om)

PRESSURE = "cpu some avg10=0.00 avg60=0.00 avg300=0.00 total=1\n"
IDLE = PRESSURE + "No slot owner\nNo active heavy scope\n"
BUSY = (
    PRESSURE
    + "Slot owner: [exclusive] hirsi tests (supervisor 4242)\n"
    + "Slot: admitted (starting, running or draining scope)\n"
    + "Queue 1: build (supervisor 4300) (waiting for slot)\n"
    + "Queue 2: godot (supervisor 4301) (waiting for earlier jobs)\n"
    + "Systemd scope (original supervisor may have exited):\n"
    + "Description=[exclusive] hirsi tests (supervisor 4242)\nActiveState=active\n"
)


class T3Test(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "statev2.sqlite"
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.executescript(
            """
            CREATE TABLE orchestration_v2_projection_threads (
              thread_id TEXT PRIMARY KEY, title TEXT, archived_at TEXT, deleted_at TEXT);
            CREATE TABLE orchestration_v2_projection_runs (
              run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT);
            CREATE TABLE orchestration_v2_projection_nodes (
              node_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT);
            CREATE TABLE orchestration_v2_projection_runtime_requests (
              thread_id TEXT, node_id TEXT, status TEXT, created_at TEXT);
            """
        )

    def thread(
        self,
        name: str,
        *runs: str,
        asks: str | None = None,
        ask_run: int = -1,
        archived: str | None = None,
    ) -> None:
        self.db.execute(
            "INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, ?, NULL)",
            (name, f"Title {name}", archived),
        )
        run_ids = []
        for ordinal, status in enumerate(runs):
            run_id = f"{name}-run-{ordinal}"
            run_ids.append(run_id)
            self.db.execute(
                "INSERT INTO orchestration_v2_projection_runs VALUES (?, ?, ?, ?)",
                (run_id, name, ordinal, status),
            )
        if asks:
            node_id = f"{name}-node"
            self.db.execute(
                "INSERT INTO orchestration_v2_projection_nodes VALUES (?, ?, ?)",
                (node_id, name, run_ids[ask_run]),
            )
            self.db.execute(
                "INSERT INTO orchestration_v2_projection_runtime_requests VALUES (?, ?, 'pending', ?)",
                (name, node_id, asks),
            )
        self.db.commit()

    def test_counts_running_and_waiting_threads_once(self) -> None:
        self.thread("a", "completed", "running")
        self.thread("q", "queued")
        self.thread("b", "completed")
        self.thread("late", "running", asks="2026-12-29T12:00:00Z")
        self.thread("early", "completed", asks="2026-12-29T11:00:00Z")
        self.assertEqual(
            om.read_t3(self.path),
            {"running": 1, "needs_you": 2, "waiting": ["Title early", "Title late"]},
        )

    def test_ignores_stale_and_archived_requests(self) -> None:
        self.thread("stopped", "completed", "cancelled", asks="2026-12-02T20:00:00Z")
        self.thread("resumed", "cancelled", "running", asks="2026-12-02T20:00:00Z", ask_run=0)
        self.thread("old", "running", asks="2026-12-02T20:00:00Z", archived="2026-12-03T00:00:00Z")
        self.assertEqual(om.read_t3(self.path), {"running": 1, "needs_you": 0, "waiting": []})

    def test_missing_database_raises_instead_of_creating_one(self) -> None:
        missing = self.path.with_name("missing.sqlite")
        with self.assertRaises(sqlite3.Error):
            om.read_t3(missing)
        self.assertFalse(missing.exists())


class HeavyTest(unittest.TestCase):
    def test_parses_idle_and_busy(self) -> None:
        self.assertEqual(om.parse_heavy(IDLE), {"state": "idle", "label": "", "queued": 0})
        self.assertEqual(
            om.parse_heavy(BUSY),
            {"state": "busy", "label": "[exclusive] hirsi tests", "queued": 2},
        )

    def test_memory_wait_keeps_the_slot_owner_out_of_the_queue(self) -> None:
        output = (
            "Slot owner: k49env (supervisor 655822)\n"
            "Slot: Windows RAM 6.88 GiB, commit free 19.44 GiB, need 10 GiB each\n"
            "Queue 1: build (supervisor 4300) (waiting for slot)\n"
            "No active heavy scope\n"
        )
        self.assertEqual(
            om.parse_heavy(output),
            {"state": "busy", "label": "k49env", "queued": 1, "waiting_for_memory": True},
        )

    def test_running_slots_take_precedence_over_a_memory_wait(self) -> None:
        output = (
            "Slot owner: build (supervisor 1)\nSlot: admitted in heavy-job-1.scope\n"
            "Slot owner: test (supervisor 2)\nSlot: admitted in heavy-job-2.scope\n"
            "Slot owner: bench (supervisor 3)\nSlot: Windows RAM 1.99 GiB\n"
            "Queue 1: lint (supervisor 4) (waiting for slot)\n"
            "Description=build (supervisor 1)\nDescription=test (supervisor 2)\n"
        )
        self.assertEqual(
            om.parse_heavy(output), {"state": "busy", "label": "build, test", "queued": 2}
        )

    def test_scope_without_a_supervisor_is_busy(self) -> None:
        output = "No slot owner\nSystemd scope (original supervisor may have exited):\n"
        parsed = om.parse_heavy(output + "Description=cargo test\n")
        self.assertEqual((parsed["state"], parsed["label"]), ("busy", "cargo test"))

    def test_transitioning_slot_is_busy_without_a_label(self) -> None:
        for line in ("Queue transitioning", "Slot transitioning or held by an older launcher"):
            self.assertEqual(om.parse_heavy(line), {"state": "busy", "label": "", "queued": 0})

    def test_offline_when_ares_is_off_or_ssh_fails(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            standby = Path(directory) / "standby"
            self.assertEqual(om.read_heavy(["echo", "No slot owner"], standby)["state"], "idle")

            ssh_failed: set[str] = set()
            log = StringIO()
            with redirect_stderr(log):
                self.assertEqual(
                    om.read_heavy(["sh", "-c", "exit 255"], standby, ssh_failed=ssh_failed)[
                        "state"
                    ],
                    "offline",
                )
                self.assertEqual(
                    om.read_heavy(["sh", "-c", "exit 255"], standby, ssh_failed=ssh_failed)[
                        "state"
                    ],
                    "offline",
                )
            self.assertEqual(log.getvalue().count("exited 255"), 1)

            with self.assertRaises(RuntimeError):
                om.read_heavy(["false"], standby)
            with self.assertRaises(OSError):
                om.read_heavy(["/nonexistent"], standby)
            with self.assertRaises(ValueError):
                om.read_heavy(["echo", "unexpected"], standby)

            hung = subprocess.TimeoutExpired("ssh", om.SSH_TIMEOUT)
            with patch.object(om.subprocess, "run", side_effect=hung):
                self.assertEqual(om.read_heavy(["ssh"], standby)["state"], "offline")
            standby.touch()
            with patch.object(om.subprocess, "run") as run:
                self.assertEqual(
                    om.read_heavy(["ssh"], standby, ssh_failed=ssh_failed)["state"], "offline"
                )
            run.assert_not_called()
            self.assertEqual(ssh_failed, set())


class HostAndGatusTest(unittest.TestCase):
    def test_ram_percent_uses_available_memory(self) -> None:
        meminfo = "MemTotal:       16000 kB\nMemFree:  100 kB\nMemAvailable:    4000 kB\n"
        self.assertEqual(om.parse_ram_percent(meminfo), 75)

    def test_gatus_uses_the_newest_result(self) -> None:
        endpoints = [
            {"name": "Grafana", "results": [{"success": False}, {"success": True}]},
            {"name": "Wger", "results": [{"success": True}, {"success": False}]},
            {"name": "New", "results": []},
        ]
        self.assertEqual(om.parse_gatus(endpoints), {"total": 3, "failing": 1, "names": ["Wger"]})


class PayloadTest(unittest.TestCase):
    def test_failed_source_is_null_and_logged_once(self) -> None:
        def broken() -> dict:
            raise OSError("connection refused")

        collector = om.Collector({"host": lambda: {"ram_percent": 40}, "gatus": broken})
        log = StringIO()
        with redirect_stderr(log):
            collector.collect()
            snapshot = collector.collect()
        self.assertEqual(
            json.loads(om.format_payload(snapshot)), {"host": {"ram_percent": 40}, "gatus": None}
        )
        self.assertEqual(log.getvalue().count("gatus unavailable"), 1)

    def test_titles_are_clipped(self) -> None:
        self.assertEqual(len(om.clip("x" * 200)), om.MAX_TEXT)
        self.assertEqual(om.clip("two\n lines"), "two lines")


if __name__ == "__main__":
    unittest.main()
