"""Offline Windows admission tests. No real SSH, scopes or shared locks."""

import fcntl
import io
import json
import os
import signal
import sys
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import heavy


class Admission(unittest.TestCase):
    def setUp(self):
        self.rows = [
            {
                "unixMs": 94000 + i * 1000,
                "availableBytes": 8 * heavy.GIB,
                "committedBytes": 8 * heavy.GIB,
                "commitLimitBytes": 16 * heavy.GIB,
                "pagesIn": 0,
                "pagesOut": 0,
                "pageBytes": 4096,
                "workingSetBytes": 0,
                "privateBytes": 0,
            }
            for i in range(7)
        ]
        self.enterContext(patch.object(heavy.time, "time", return_value=100))
        self.enterContext(patch.object(heavy, "cancelled", 0))
        self.enterContext(patch.object(signal, "signal"))
        self.enterContext(patch.dict(os.environ))
        runtime = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.runtime = runtime
        self.cgroup = runtime / "cgroup"
        self.cgroup.write_text("0::/system.slice/t3code.service")
        self.enterContext(
            patch.object(
                heavy,
                "Path",
                side_effect=lambda p: (
                    self.cgroup if p == "/proc/self/cgroup" else runtime
                ),
            )
        )
        heavy.Path.home.return_value = runtime
        heavy.Path.cwd.return_value = runtime / ".t3/worktrees/example/feature"
        self.real_loaded = heavy.loaded
        self.enterContext(patch.object(heavy, "loaded", return_value=False))
        self.guest = self.enterContext(
            patch.object(
                heavy, "guest_memory", return_value=(3 * heavy.GIB, 20 * heavy.GIB)
            )
        )
        self.run_job = self.enterContext(patch.object(heavy, "run", return_value=42))
        self.ssh = self.enterContext(patch.object(heavy.subprocess, "Popen"))
        self.child = self.ssh.return_value.__enter__.return_value
        self.child.returncode = 0

    def launch(self, *args):
        data = "\n".join(map(json.dumps, self.rows)).encode()
        self.child.communicate.return_value = (data, None)
        with patch.object(sys, "argv", ["heavy", *args, "--", "true"]):
            return heavy.main()

    def test_scratch_project(self):
        for folder, description, expected in (
            (".", "Demo development environment", "demo"),
            ("source", "Example-App development shell", "example-app"),
            ("repo", "sample dev shell", "sample"),
        ):
            with self.subTest(folder=folder):
                scratch = self.runtime / ("build-" + folder)
                root = scratch / folder
                root.mkdir(parents=True)
                (root / "flake.nix").write_text(
                    '{\n  description = "' + description + '";\n}'
                )
                if folder == ".":
                    (root / "source").touch()
                heavy.Path.cwd.return_value = scratch
                self.assertEqual(self.launch(), 42)
        self.assertEqual(self.launch("--project", "override"), 42)
        db = heavy.sqlite3.connect(self.runtime / ".local/state/saha-heavy/jobs.db")
        try:
            self.assertEqual(
                db.execute("SELECT project FROM jobs ORDER BY rowid").fetchall(),
                [("demo",), ("example-app",), ("sample",), ("override",)],
            )
        finally:
            db.close()

    def test_unidentified_scratch_project(self):
        root = self.runtime / "private-job"
        root.mkdir()
        heavy.Path.cwd.return_value = root
        self.assertEqual(heavy.project_name(), "")
        flake = root / "flake.nix"
        flake.write_text('{ description = "private/path development shell"; }')
        self.assertEqual(heavy.project_name(), "")
        flake.unlink()
        for sub in ("source", "repo"):
            (root / sub).mkdir()
            (root / sub / "flake.nix").write_text(
                '{ description = "' + sub + ' development shell"; }'
            )
        self.assertEqual(heavy.project_name(), "")
        flake.write_text('{ description = "Harness development shell"; }')
        (root / "repo").rename(self.runtime / "external")
        self.assertEqual(heavy.project_name(), "")
        flake.write_text('{ description = "Unrelated project"; }')
        self.assertEqual(heavy.project_name(), "")
        flake.unlink()
        (root / "source/flake.nix").unlink()
        (root / "source/flake.nix").symlink_to(self.runtime / "external/flake.nix")
        self.assertEqual(heavy.project_name(), "")
        (root / "source/flake.nix").unlink()
        (root / "repo").symlink_to(self.runtime / "external")
        self.assertEqual(heavy.project_name(), "")
        (root / "repo").unlink()
        os.mkfifo(flake)
        self.assertEqual(heavy.project_name(), "")

    def test_history(self):
        checkout = heavy.Path.cwd.return_value
        checkout.mkdir(parents=True)
        (checkout / "flake.nix").write_text('{ description = "Other dev shell"; }')
        with patch.object(heavy, "probe", return_value="low"):
            self.assertEqual(self.launch("--try", "--label", "private"), 75)
        with patch.object(heavy, "probe", return_value=None):
            self.run_job.return_value = 75
            self.assertEqual(self.launch("--project", "other"), 75)
        path = self.runtime / ".local/state/saha-heavy/jobs.db"
        db = heavy.sqlite3.connect(path)
        try:
            rows = db.execute("SELECT project, run, result FROM jobs ORDER BY rowid")
            self.assertEqual(rows.fetchone(), ("example", None, 75))
            project, run, result = rows.fetchone()
            self.assertEqual((project, result), ("other", 75))
            self.assertIsNotNone(run)
        finally:
            db.close()
        self.assertNotIn(b"private", path.read_bytes())
        with patch.object(heavy, "record", side_effect=OSError):
            self.assertEqual(self.launch(), 75)

    def test_skipped_admission_and_lost_output(self):
        with (self.runtime / "heavy.admission").open("a") as owner:
            fcntl.flock(owner, fcntl.LOCK_EX)
            self.assertEqual(self.launch("--try"), 75)

        with patch.object(os, "write", side_effect=BrokenPipeError):

            def finish(*_):
                heavy.Path.cwd.side_effect = FileNotFoundError
                return 42

            self.run_job.side_effect = finish
            self.assertEqual(self.launch(), 42)
        db = heavy.sqlite3.connect(self.runtime / ".local/state/saha-heavy/jobs.db")
        try:
            rows = db.execute(
                "SELECT project, admission, result FROM jobs ORDER BY rowid"
            )
            self.assertEqual(rows.fetchone(), ("example", None, 75))
            project, admission, result = rows.fetchone()
            self.assertEqual((project, result), ("example", 42))
            self.assertIsNotNone(admission)
        finally:
            db.close()

    def test_both_entry_points(self):
        for ssh in (True, False):
            if ssh:
                os.environ["SSH_CONNECTION"] = "test"
                self.cgroup.write_text("0::/user.slice/session-3.scope")
            else:
                os.environ.pop("SSH_CONNECTION", None)
                os.environ.pop("XDG_RUNTIME_DIR", None)
                self.cgroup.write_text("0::/system.slice/t3code.service")
            self.assertEqual(self.launch("--try"), 42)
            self.assertEqual(self.run_job.call_args.args[0].memory_gib, 4)
            self.assertEqual(self.ssh.call_args.args[0][-2:], ["hestia", heavy.PROBE])
            self.assertEqual(self.launch("--try", "--memory-gib", "7"), 75)
        self.assertEqual(self.run_job.call_count, 2)

    def test_idle_wsl_credit_requires_reserve_commit_and_guest_capacity(self):
        for row in self.rows:
            row.update(
                availableBytes=int(2.68 * heavy.GIB),
                committedBytes=14 * heavy.GIB,
                workingSetBytes=int(16.69 * heavy.GIB),
                privateBytes=int(19.2 * heavy.GIB),
            )
        sized = ("--try", "--memory-gib", "5", "--external-gib", "2")
        self.assertEqual(self.launch(*sized), 42)
        self.assertEqual(self.launch("--try"), 75)
        for key, value in (
            ("availableBytes", 2 * heavy.GIB - 1),
            ("committedBytes", 14 * heavy.GIB + 1),
            ("workingSetBytes", 9 * heavy.GIB),
            ("privateBytes", 10 * heavy.GIB - 1),
            ("privateBytes", None),
            ("pagesOut", 1025),
        ):
            with self.subTest(key=key), patch.dict(self.rows[-1], {key: value}):
                self.assertEqual(self.launch(*sized), 75)
        self.guest.return_value = (3 * heavy.GIB, 7 * heavy.GIB - 1)
        self.assertEqual(self.launch(*sized), 75)
        self.run_job.assert_called_once()

    def test_three_slots_share_reservations_and_exclusive_drains(self):
        units = []

        def run(args, command):
            units.append(args.unit)
            if len(units) == 1:
                self.assertEqual(self.launch("--try", "--exclusive"), 75)
                self.assertEqual(self.launch("--try", "--memory-gib", "11"), 75)
                # Retain the unsized owner's reserve and all active budgets.
                self.assertEqual(self.launch("--try", "--memory-gib", "2"), 75)
                for row in self.rows:
                    row.update(
                        workingSetBytes=20 * heavy.GIB, privateBytes=20 * heavy.GIB
                    )
                self.assertEqual(self.launch("--try", "--external-gib", "1"), 42)
                with (self.runtime / "heavy.admission").open("a") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    bench = self.register("bench", exclusive=True)
                    quick = self.register("quick", short=True)
                self.assertFalse(heavy.take_turn(*bench)[1])
                self.assertFalse(heavy.take_turn(*quick)[1])
                self.assertIn("Queue 1: bench", self.status())
            elif len(units) == 2:
                self.guest.return_value = (3 * heavy.GIB, 14 * heavy.GIB - 1)
                self.assertEqual(self.launch("--try", "--memory-gib", "5"), 75)
                self.guest.return_value = (3 * heavy.GIB, 14 * heavy.GIB)
                self.assertEqual(self.launch("--try", "--memory-gib", "5"), 42)
            else:
                self.assertEqual(self.status().count("Slot owner:"), 3)
                self.assertNotIn("Queue 1", self.status())
                self.assertEqual(self.launch("--try", "--focused"), 75)
            return 42

        self.run_job.side_effect = run
        self.assertEqual(self.launch("--try"), 42)
        self.assertEqual(units, list(heavy.UNITS))

    def test_exclusive_blocks_even_short_jobs_and_offers(self):
        def run(args, command):
            self.assertEqual(self.launch("--short", "--try"), 75)
            self.assertEqual(self.launch("--try"), 75)
            return 42

        self.run_job.side_effect = run
        self.assertEqual(self.launch("--exclusive"), 42)
        self.ssh.assert_called_once()
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            head = self.register("head")
            self.register("bench", exclusive=True)
            self.register("small", short=True, required=4)
        self.assertFalse(
            heavy.offer_turn(
                head[2], self.headroom(6 * heavy.GIB), None, heavy.Budget()
            )
        )

    def test_explicit_scope_reserves_two_gib(self):
        for row in self.rows:
            row["availableBytes"] = 6 * heavy.GIB
            row["commitLimitBytes"] = row["committedBytes"] + 6 * heavy.GIB
        self.assertEqual(self.launch("--try"), 75)
        self.assertEqual(self.launch("--try", "--memory-gib", "4"), 42)
        trial = ("--try", "--memory-gib", "3", "--external-gib", "1")
        self.assertEqual(self.launch(*trial), 42)
        self.assertEqual(self.run_job.call_args.args[0].memory_gib, 3)
        for field in ("availableBytes", "commitLimitBytes"):
            with patch.dict(self.rows[2], {field: self.rows[2][field] - 1}):
                self.assertEqual(self.launch(*trial), 75)
        with patch.dict(self.rows[-1], {"pagesIn": 16385, "pagesOut": 1}):
            self.assertEqual(self.launch(*trial), 75)
        self.assertEqual(self.run_job.call_count, 2)

    def test_focused_window(self):
        self.rows[-1]["pagesIn"] = 77960  # Mapped reads alone are not pressure.
        for row in self.rows:
            row["availableBytes"] = int(3.67 * heavy.GIB)
            row["commitLimitBytes"] = row["committedBytes"] + int(8.84 * heavy.GIB)
        with patch.object(sys, "stderr", new_callable=io.StringIO) as stderr:
            self.assertEqual(self.launch("--try"), 75)
            self.assertEqual(self.launch("--try", "--memory-gib", "2"), 75)
            self.assertEqual(self.launch("--try", "--focused"), 42)
        for amount in (
            "RAM 3.67",
            "commit free 8.84",
            "need 8 GiB",
            "need 4 GiB",
            "need 3.5 GiB",
        ):
            self.assertIn(amount, stderr.getvalue())
        self.assertEqual(self.run_job.call_args.args[0].memory_gib, 1.5)
        for field, value in [
            ("availableBytes", 3584 * 2**20 - 1),
            ("commitLimitBytes", self.rows[-1]["committedBytes"] + 3584 * 2**20 - 1),
            ("pagesOut", 1025),
        ]:
            with self.subTest(field=field), patch.dict(self.rows[-1], {field: value}):
                self.assertEqual(self.launch("--try", "--focused"), 75)
        with patch.object(heavy.time, "time", return_value=103):
            self.assertEqual(self.launch("--try", "--focused"), 75)
        self.rows.clear()
        self.assertEqual(self.launch("--try", "--focused"), 75)
        self.run_job.assert_called_once()

    def test_external_memory_is_admission_only(self):
        with patch.object(sys, "stderr", new_callable=io.StringIO) as stderr:
            self.assertEqual(
                self.launch("--try", "--memory-gib", "2", "--external-gib", "6"), 75
            )
            self.assertIn("need 10 GiB", stderr.getvalue())
        self.assertEqual(self.launch("--try", "--external-gib", "2"), 75)
        self.assertEqual(
            self.launch("--try", "--memory-gib", "2", "--external-gib", "2"), 42
        )
        self.assertEqual(self.run_job.call_args.args[0].memory_gib, 2)
        for flags in [
            ("--f",),
            ("--focused", "--memory-gib", "4"),
            ("--focused", "--external-gib", "1"),
            ("--external-gib", "-1"),
            ("--memory-gib", "1"),
        ]:
            with self.subTest(flags=flags):
                with self.assertRaises(SystemExit) as error:
                    self.launch("--try", *flags)
                self.assertEqual(error.exception.code, 2)
        self.run_job.assert_called_once()

    def test_denials(self):
        for field, value in [
            ("availableBytes", 8 * heavy.GIB - 1),
            ("committedBytes", 8 * heavy.GIB + 1),
            ("pagesOut", 1025),
            ("unixMs", 100501),
            ("pageBytes", 0),
            ("pagesOut", None),
        ]:
            with self.subTest(field=field), patch.dict(self.rows[-1], {field: value}):
                self.assertEqual(self.launch("--try"), 75)
        with patch.dict(self.rows[2], {"pagesOut": 1}):
            self.assertEqual(self.launch("--try"), 75)
        with patch.dict(self.rows[2], {"unixMs": 95000}):
            self.assertEqual(self.launch("--try"), 75)
        with patch.object(heavy.time, "time", return_value=103):
            self.assertEqual(self.launch("--try"), 75)
        with patch.object(self.child, "communicate", side_effect=[(b"not json", None)]):
            self.assertEqual(self.launch("--try"), 75)
        with patch.object(self, "rows", self.rows[:-1]):
            self.assertEqual(self.launch("--try"), 75)
        self.child.returncode = 255
        self.assertEqual(self.launch("--try"), 75)
        self.run_job.assert_not_called()

    def test_status_reports_wait_without_probing(self):
        def check_status(_):
            with (
                patch.object(sys, "argv", ["heavy", "status"]),
                patch.object(sys, "stdout", new_callable=io.StringIO) as output,
            ):
                self.assertEqual(heavy.main(), 0)
                self.assertIn(f"build (supervisor {os.getpid()})", output.getvalue())
                self.assertIn("Windows paging", output.getvalue())
            heavy.cancel(signal.SIGTERM, None)

        with (
            patch.object(heavy, "probe", return_value="Windows paging"),
            patch.object(heavy.time, "sleep", check_status),
        ):
            self.assertEqual(self.launch("--label", "build"), 143)
        self.ssh.assert_not_called()

    def status(self):
        with patch.object(sys, "stdout", new_callable=io.StringIO) as output:
            heavy.queue_status(self.runtime)
            return output.getvalue()

    def test_fifo_across_handoff(self):
        # A previous generation holds the slot while two callers register.
        path = self.runtime / "heavy.admission"
        with path.open("w") as old:
            fcntl.flock(old, fcntl.LOCK_EX)
            print("stale (supervisor 606476)", file=old, flush=True)
            benchmark = self.register("[exclusive] bench")
            later = self.register("build")
            status = self.status()
            self.assertNotIn("606476", status)
            self.assertIn("transitioning", status)
            self.assertIn("Queue 1: [exclusive] bench", status)
            self.assertIn("Queue 2: build", status)

        # The slot is free. Neither a new try nor a faster poller may jump.
        self.assertEqual(self.launch("--try"), 75)
        self.assertFalse(heavy.take_turn(*later)[1])
        self.assertTrue(heavy.take_turn(*benchmark)[1])
        self.assertIn("waiting for prior scope to drain", self.status())
        heavy.publish(benchmark[3], benchmark[2], "Windows paging")
        self.assertIn("Queue 1: build", self.status())
        benchmark[1].close()  # abrupt death leaves both files behind
        self.assertTrue(heavy.take_turn(*later)[1])
        self.assertNotIn("bench", self.status())
        self.assertNotIn("paging", self.status())
        self.ssh.assert_not_called()

    def register(self, name, short=False, required=8, exclusive=False, external=0):
        stack = self.enterContext(ExitStack())
        lock = stack.enter_context((self.runtime / "heavy.admission").open("a"))
        args = SimpleNamespace(
            wait=None,
            description=name,
            short=short,
            exclusive=exclusive,
            blocked=None,
            runtime=120,
            remaining=120,
            passes=0,
            reserve_gib=2,
            memory_gib=required - 2 - external,
            external_gib=external,
        )
        ticket, owner = heavy.take_turn(self.runtime, stack, None, lock, args)
        self.assertFalse(owner)
        return self.runtime, stack, ticket, lock, args

    def test_short_turns_alternate_without_preempting_the_owner(self):
        path = self.runtime / "heavy.admission"
        register = self.register
        with path.open("w") as old:
            fcntl.flock(old, fcntl.LOCK_EX)
            bench = register("[exclusive] bench")
            build = register("[short] ordinary label")
            cancelled = register("cancelled", True)
            first = register("first", True)
            second = register("second", True)
            cancelled[1].close()
            status = self.status()
            self.assertNotIn("cancelled", status)
            self.assertIn("Queue 1: first", status)
            self.assertIn("Queue 2: [exclusive] bench", status)
            self.assertIn("Queue 3: second", status)
            self.assertIn("Queue 4: [short] ordinary label", status)

        self.assertEqual(self.launch("--short", "--try"), 75)
        self.assertFalse(heavy.take_turn(*bench)[1])
        self.assertTrue(heavy.take_turn(*first)[1])
        self.assertIn("Slot owner: first", self.status())
        self.assertIn("Queue 1: [exclusive] bench", self.status())
        self.assertFalse(heavy.take_turn(*bench)[1])
        # A kill between truncating the status and writing the new reason
        # must not erase the fact that a short turn was granted.
        first[3].truncate(0)
        first[1].close()
        self.assertFalse(heavy.take_turn(*second)[1])
        self.assertTrue(heavy.take_turn(*bench)[1])
        third = register("third", True)
        self.assertIn("Slot owner: [exclusive] bench", self.status())
        bench[1].close()
        for job in (second, build, third):
            self.assertTrue(heavy.take_turn(*job)[1])
            job[1].close()
        self.ssh.assert_not_called()

    def headroom(self, available):
        return heavy.Headroom(available, available, 20 * heavy.GIB)

    def test_only_two_fitting_jobs_can_pass_and_head_rechecks_each_time(self):
        waiting = []
        requests = []
        low = heavy.Shortfall("low commit", self.headroom(8 * heavy.GIB - 1))

        def probe(deadline, budget):
            required = budget.reserve + budget.scope + budget.external
            requests.append(required)
            clock.return_value += 1
            if not waiting:
                # The oldest job misses by one byte.
                self.register("too big")
                waiting.extend(self.register(f"small{i}", required=6) for i in range(3))
            if required == 6:
                # The first offer went stale. It cannot run on the old reading.
                return "paging" if requests.count(6) == 1 else None
            return low if requests.count(14) <= 3 else None

        def poll(seconds):
            clock.return_value += seconds
            if "Slot owner: large" in self.status():
                return
            self.assertLess(requests.count(6), 2)
            small = waiting[0]
            self.assertIn("Queue 1: small0", self.status())
            self.assertFalse(heavy.take_turn(*waiting[1])[1])
            self.assertTrue(heavy.take_turn(*small)[1])
            self.assertIn("Queue 1: large", self.status())
            _, stack, ticket, lock, args = small
            allowed = heavy.admit(lock, ticket, args, 0)
            if allowed:
                stack.close()
            else:
                self.assertIsNone(allowed)
                fcntl.flock(lock, fcntl.LOCK_UN)
            self.assertIn("Queue 1: large", self.status())

        clock = Mock(return_value=0)
        with (
            patch.object(heavy, "probe", side_effect=probe),
            patch.object(heavy.time, "monotonic", clock),
            patch.object(heavy.time, "sleep", poll),
        ):
            self.assertEqual(
                self.launch(
                    "--wait",
                    "600",
                    "--memory-gib",
                    "5",
                    "--external-gib",
                    "7",
                    "--label",
                    "large",
                ),
                42,
            )
        self.assertEqual(requests, [14, 6, 14, 6, 14, 14])
        # Four probes plus one retry delay. The two borrowed probes and
        # polling time contribute to the queue only.
        db = heavy.sqlite3.connect(self.runtime / ".local/state/saha-heavy/jobs.db")
        try:
            self.assertEqual(
                db.execute(
                    "SELECT project, queue, admission, run, result FROM jobs"
                ).fetchall(),
                [("example", 16500, 14000, 0, 42)],
            )
        finally:
            db.close()
        self.run_job.assert_called_once()

    def test_cancelled_offer_returns_to_head_and_invalid_readings_never_yield(self):
        with (self.runtime / "heavy.admission").open("a") as owner:
            fcntl.flock(owner, fcntl.LOCK_EX)
            head = self.register("large", required=10)
        self.assertTrue(heavy.take_turn(*head)[1])
        _, _, ticket, lock, args = head
        small = self.register("small", short=True, required=6)
        other = self.register("other", short=True, required=6)
        with patch.dict(self.rows[-1], {"pagesOut": 1025}):
            self.assertIn(
                "paging",
                heavy.pressure(
                    "\n".join(map(json.dumps, self.rows)), heavy.Budget(8, 0, 2)
                ),
            )
        with (
            patch.object(heavy, "probe", side_effect=["invalid", None]),
            patch.object(
                heavy.time,
                "sleep",
                side_effect=lambda _: heavy.cancel(signal.SIGHUP, None),
            ),
        ):
            self.assertFalse(heavy.admit(lock, ticket, args, 0))
        self.assertEqual(args.passes, 0)
        heavy.cancelled = 0
        # A 120 s job plus two probes and teardown cannot fit in 160 s.
        self.assertFalse(
            heavy.offer_turn(ticket, self.headroom(6 * heavy.GIB), 160, heavy.Budget())
        )
        self.assertTrue(
            heavy.offer_turn(ticket, self.headroom(6 * heavy.GIB), None, heavy.Budget())
        )
        fcntl.flock(lock, fcntl.LOCK_UN)
        small[1].close()
        self.assertIn("Queue 1: large", self.status())
        self.assertFalse(heavy.take_turn(*other)[1])
        self.assertTrue(heavy.take_turn(*head)[1])

    def test_borrower_dies_during_handoff(self):
        with (self.runtime / "heavy.admission").open("a") as owner:
            fcntl.flock(owner, fcntl.LOCK_EX)
            head = self.register("large", required=10)
        self.assertTrue(heavy.take_turn(*head)[1])
        first = self.register("first", short=True, required=6)
        second = self.register("second", short=True, required=6)
        self.assertTrue(
            heavy.offer_turn(
                head[2], self.headroom(6 * heavy.GIB), None, heavy.Budget()
            )
        )
        fcntl.flock(head[3], fcntl.LOCK_UN)

        def interrupted_write(path, data):
            path.open("w").close()
            raise InterruptedError

        with (
            patch.object(Path, "write_text", interrupted_write),
            self.assertRaises(InterruptedError),
        ):
            heavy.take_turn(*first)
        first[1].close()
        self.assertFalse(heavy.take_turn(*second)[1])
        self.assertTrue(heavy.take_turn(*head)[1])

    def test_default_wait_does_not_yield_without_time_to_probe_again(self):
        clock = Mock(return_value=0)

        def late_shortfall(deadline, required):
            self.register("small", required=6)
            clock.return_value = deadline - 4
            return heavy.Shortfall("low", self.headroom(6 * heavy.GIB))

        with (
            patch.object(heavy, "probe", side_effect=late_shortfall),
            patch.object(heavy.time, "monotonic", clock),
            patch.object(
                heavy.time,
                "sleep",
                side_effect=lambda _: heavy.cancel(signal.SIGHUP, None),
            ),
            patch.object(heavy, "offer_turn", wraps=heavy.offer_turn) as offer,
        ):
            self.assertEqual(self.launch(), 129)
            offer.assert_not_called()

    def test_short_limits_runtime_and_probes_without_discounting_memory(self):
        for flags in [("--runtime", "121"), ("--exclusive",), ("--runtime", "0")]:
            with self.assertRaises(SystemExit) as error:
                self.launch("--short", *flags)
            self.assertEqual(error.exception.code, 2)
        self.assertEqual(self.launch("--short"), 42)
        args = self.run_job.call_args.args[0]
        self.assertEqual((args.runtime, args.memory_gib, args.reserve_gib), (120, 4, 4))
        self.assertIn("[short]", args.description)
        with patch.object(heavy, "probe", side_effect=["low", None]) as probe:
            self.assertEqual(self.launch("--short", "--wait", "600"), 75)
            probe.assert_called_once()
        self.run_job.assert_called_once()
        self.assertEqual(self.launch("--short", "--runtime", "30", "--focused"), 42)
        self.assertEqual(self.run_job.call_args.args[0].runtime, 30)
        self.assertEqual(self.launch("--exclusive"), 42)
        self.assertEqual(self.run_job.call_args.args[0].runtime, 7200)

    def test_cancel_and_timeout_release_ticket(self):
        with (self.runtime / "heavy.admission").open("a") as owner:
            fcntl.flock(owner, fcntl.LOCK_EX)
            with patch.object(
                heavy.time, "sleep", lambda _: heavy.cancel(signal.SIGHUP, None)
            ):
                self.assertEqual(self.launch("--exclusive"), 129)
            heavy.cancelled = 0
            clock = Mock(return_value=0)

            def advance(seconds):
                clock.return_value += seconds

            with (
                patch.object(heavy.time, "monotonic", clock),
                patch.object(heavy.time, "sleep", advance),
            ):
                self.assertEqual(self.launch("--wait", "1"), 75)
            self.assertNotIn("Queue 1", self.status())
        self.assertEqual(self.launch("--exclusive", "--try", "--label", "bench"), 42)
        self.assertIn("[exclusive] bench", self.run_job.call_args.args[0].description)
        self.assertEqual(self.ssh.call_count, 1)

    def active_job(self, required=6, slot=0):
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            _, stack, ticket, _, _ = self.register("active", required=required)
        (self.runtime / heavy.UNITS[slot]).write_text(ticket.name)
        return stack

    def test_backfill_reserves_the_blocked_turn_until_the_pool_drains(self):
        owner = self.active_job(required=10)  # 8 GiB running
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            head = self.register("large", required=14, external=7)
            small = self.register("small", required=6)
            later = self.register("later", required=4)
        head[4].passes = heavy.MAX_PASSES
        self.assertFalse(heavy.take_turn(*head)[1])
        self.assertFalse(heavy.take_turn(*later)[1])
        self.assertTrue(heavy.take_turn(*small)[1])
        quick = self.register("quick", short=True, required=4)
        _, stack, ticket, lock, args = small
        with patch.object(heavy, "probe", return_value=None) as probe:
            self.assertTrue(heavy.admit(lock, ticket, args, 0))
        self.assertEqual(probe.call_args.args[1], heavy.Budget(12, 0, 2))
        owner.close()
        # A stream of younger jobs must not keep the pool above the cap.
        self.assertFalse(heavy.take_turn(*quick)[1])
        stack.close()
        self.assertFalse(heavy.take_turn(*quick)[1])
        self.assertTrue(heavy.take_turn(*head)[1])

    def test_backfill_cannot_extend_its_own_delay(self):
        self.active_job(required=4)  # 2 GiB stays active.
        owner = self.active_job(required=8, slot=1)
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            head = self.register("large", required=12)
            small = self.register("small", required=6)
            later = self.register("later", required=6)
        self.assertTrue(heavy.take_turn(*small)[1])
        _, stack, ticket, lock, args = small
        with patch.object(heavy, "probe", return_value=None):
            self.assertTrue(heavy.admit(lock, ticket, args, 0))
        owner.close()
        self.assertFalse(heavy.take_turn(*later)[1])
        stack.close()
        self.assertTrue(heavy.take_turn(*head)[1])

    def test_backfills_alternate_and_back_off_after_failed_probes(self):
        self.active_job(required=10)
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            head = self.register("large", required=14)
            self.register("too big", required=12)
            small = self.register("small", required=6)
            first = self.register("first", short=True, required=4)
            second = self.register("second", short=True, required=4)
            heavy.save_turn(head[2], head[2])
        self.assertTrue(heavy.take_turn(*first)[1])
        first[1].close()
        self.assertFalse(heavy.take_turn(*second)[1])
        self.assertTrue(heavy.take_turn(*small)[1])
        _, _, ticket, lock, args = small
        low = heavy.Shortfall("low", self.headroom(12 * heavy.GIB))
        for reason in (low, "Windows probe failed via Hestia"):
            args.blocked = None
            with patch.object(heavy, "probe", return_value=reason):
                self.assertIsNone(heavy.admit(lock, ticket, args, 0))
            self.assertEqual(args.blocked, set(args.running.values()))

    def test_backfill_stops_at_exclusive_ticket(self):
        self.active_job(required=10)
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.register("large", required=14)
            self.register("bench", exclusive=True, required=14)
            small = self.register("small", short=True, required=4)
        self.assertFalse(heavy.take_turn(*small)[1])

    def test_over_pool_limit_can_offer_an_open_slot(self):
        self.active_job()  # 4 GiB running, 10 GiB left in the pool.
        with (self.runtime / "heavy.admission").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            head = self.register("large", required=13)
            small = self.register("small", required=4)
        self.assertTrue(heavy.take_turn(*head)[1])
        _, _, ticket, lock, args = head
        for row in self.rows:
            row.update(workingSetBytes=12 * heavy.GIB, privateBytes=12 * heavy.GIB)
        self.rows[-1]["pagesIn"] = 77960
        data = "\n".join(map(json.dumps, self.rows)).encode()
        self.child.communicate.return_value = (data, None)
        self.assertIsNone(heavy.admit(lock, ticket, args, 0))
        self.assertEqual(args.passes, 1)
        fcntl.flock(lock, fcntl.LOCK_UN)
        self.assertTrue(heavy.take_turn(*small)[1])

    def test_busy_guard_after_probe_does_not_block_or_launch(self):
        with (self.runtime / "heavy.guard").open("a") as guard:

            def suspend(*_):
                fcntl.flock(guard, fcntl.LOCK_EX)

            with patch.object(heavy, "probe", side_effect=suspend):
                self.assertEqual(self.launch("--try"), 75)
        self.run_job.assert_not_called()

    def test_orphan_during_probe_blocks_launch(self):
        owner = self.active_job()

        def killed(*_):
            owner.close()
            heavy.loaded.side_effect = lambda unit, deadline: unit == heavy.UNITS[0]

        with patch.object(heavy, "probe", side_effect=killed):
            self.assertEqual(self.launch("--try"), 75)
        self.run_job.assert_not_called()

    def test_slow_orphan_check_respects_deadline_and_releases_guard(self):
        owner = self.active_job()
        clock = Mock(return_value=0)

        def killed(*_):
            owner.close()
            clock.return_value = 7
            heavy.loaded.side_effect = self.real_loaded

        def slow(command, *, timeout, text):
            self.assertNotIn("Queue transitioning", self.status())
            self.assertEqual(timeout, 1)
            clock.return_value += timeout
            raise heavy.subprocess.TimeoutExpired(command, timeout)

        with (
            patch.object(heavy, "probe", side_effect=killed),
            patch.object(heavy.time, "monotonic", clock),
            patch.object(heavy.subprocess, "check_output", side_effect=slow) as show,
        ):
            self.assertEqual(self.launch("--wait", "8"), 75)
        show.assert_called_once()
        self.run_job.assert_not_called()

    def test_reservation_wait_outlasts_default_memory_timeout(self):
        self.check_reservation_wait()

    def test_paging_during_over_limit_offer_preserves_reservation_wait(self):
        for row in self.rows:
            row.update(workingSetBytes=12 * heavy.GIB, privateBytes=12 * heavy.GIB)
        self.check_reservation_wait("--memory-gib", "11")

    def check_reservation_wait(self, *flags):
        owner = self.active_job()
        clock = Mock(return_value=0)

        def advance(seconds):
            if flags and not clock.return_value:
                with (self.runtime / "heavy.admission").open("a") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    self.register("small", required=4)
            clock.return_value += seconds
            if clock.return_value >= 600:
                owner.close()

        def sample(timeout):
            paging = flags and clock.return_value < 600
            advance(8)
            if paging:
                with patch.dict(self.rows[-1], {"pagesOut": 1025}):
                    return "\n".join(map(json.dumps, self.rows)).encode(), None
            return self.child.communicate.return_value

        self.child.communicate.side_effect = sample
        with (
            patch.object(heavy.time, "monotonic", clock),
            patch.object(heavy.time, "sleep", advance),
        ):
            self.assertEqual(self.launch(*flags), 42)
        self.assertGreaterEqual(clock.return_value, 600)

    def test_orphan_drains_before_probe(self):
        def draining(_):
            self.ssh.assert_not_called()
            with (
                patch.object(sys, "argv", ["heavy", "status"]),
                patch.object(sys, "stdout", new_callable=io.StringIO) as output,
                patch.object(heavy, "memory_sample", return_value="peak=10 MiB"),
                patch.object(heavy.subprocess, "call", return_value=0) as show,
            ):
                self.assertEqual(heavy.main(), 0)
                self.assertIn("Slot owner: next", output.getvalue())
                self.assertIn("waiting for prior scope to drain", output.getvalue())
                self.assertIn("Description", " ".join(show.call_args.args[0]))
            heavy.loaded.return_value = False

        heavy.loaded.return_value = True
        with patch.object(heavy.time, "sleep", side_effect=draining) as sleep:
            self.assertEqual(self.launch("--label", "next"), 42)
        sleep.assert_called_once()
        self.ssh.assert_called_once()

    def test_probe_timeout(self):
        clock = Mock(return_value=0)

        def timeout(timeout):
            clock.return_value += timeout
            raise heavy.subprocess.TimeoutExpired("ssh", timeout)

        self.child.communicate.side_effect = timeout
        with patch.object(heavy.time, "monotonic", clock):
            self.assertEqual(self.launch("--try"), 75)
            self.assertEqual(clock.return_value, 18)
        self.child.kill.assert_called_once()
        self.run_job.assert_not_called()

    def test_retry_timeout_and_cancel(self):
        clock = Mock(return_value=0)

        def advance(seconds):
            clock.return_value += seconds

        with (
            patch.object(heavy.time, "monotonic", clock),
            patch.object(heavy.time, "sleep", advance),
        ):
            with patch.object(heavy, "probe", side_effect=["low", None]):
                self.assertEqual(self.launch("--wait", "20"), 42)
            with patch.object(heavy, "probe", return_value="missing"):
                self.assertEqual(self.launch("--wait", "1"), 75)
                self.assertEqual(self.launch(), 75)
            self.assertEqual(clock.return_value, 131)

        def interrupt(**kwargs):
            heavy.cancel(signal.SIGTERM, None)
            raise heavy.subprocess.TimeoutExpired("ssh", 0.25)

        self.child.communicate.side_effect = interrupt
        self.assertEqual(self.launch(), 143)
        self.child.kill.assert_called_once()
        self.assertEqual(self.run_job.call_count, 1)

    def test_nested_and_busy_skip_probe(self):
        with patch.object(heavy, "loaded", return_value=True):
            self.assertEqual(self.launch("--try"), 75)
        self.cgroup.write_text("0::/heavy.slice/heavy-job.scope")
        with (
            patch.object(os, "execvp", side_effect=SystemExit),
            self.assertRaises(SystemExit),
        ):
            self.launch("--try")
        self.ssh.assert_not_called()


class ScopeMemory(unittest.TestCase):
    def test_scope_and_failure_report(self):
        args = Mock(unit=heavy.UNITS[1], description="job", memory_gib=5, runtime=60)
        with (
            patch.dict(os.environ),
            patch.object(heavy.subprocess, "Popen") as start,
            patch.object(heavy, "scope_property", return_value=""),
            patch.object(
                heavy, "memory_sample", return_value="high_events=3"
            ) as sample,
            patch.object(os, "write") as stderr,
        ):
            child = start.return_value
            child.pid = 123
            child.returncode = None
            child.poll.side_effect = lambda: child.returncode

            def wait(timeout=None):
                if child.returncode is None:
                    child.returncode = 42
                    raise heavy.subprocess.TimeoutExpired("job", timeout)
                return child.returncode

            child.wait.side_effect = wait
            self.assertEqual(heavy.run(args, ["false"]), 42)
            sample.assert_called_with(heavy.UNITS[1], child.pid)
            self.assertIn("--unit=heavy-job-2.scope", start.call_args.args[0])
            flags = start.call_args.args[0]
            self.assertIn("--property=MemoryHigh=5120M", flags)
            self.assertIn("--property=RuntimeMaxSec=60", flags)
            self.assertNotIn("MemoryMax", " ".join(flags))
            self.assertNotIn("MemorySwapMax", " ".join(flags))
            self.assertIn(b"high_events=3", stderr.call_args.args[1])

    def test_descendant_counters_and_scope_disappearance(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            group = root / heavy.UNITS[1]
            group.mkdir()
            (root / "cgroup").write_text("0::/" + heavy.UNITS[1])
            (group / "memory.peak").write_text("4194304")
            (group / "memory.stat").write_text("anon 1048576\nfile 2097152\n")
            (group / "memory.events").write_text("high 3\noom_kill 0\n")
            with (
                patch.object(
                    heavy,
                    "Path",
                    side_effect={
                        "/proc/123/cgroup": root / "cgroup",
                        "/sys/fs/cgroup": root,
                    }.__getitem__,
                ),
                patch.object(
                    heavy, "scope_property", return_value="/" + heavy.UNITS[1]
                ),
            ):
                self.assertEqual(
                    heavy.memory_sample(heavy.UNITS[1], 123),
                    heavy.memory_sample(heavy.UNITS[1]),
                )
                self.assertEqual(
                    heavy.memory_sample(heavy.UNITS[1]),
                    "peak=4 MiB anon=1 MiB file=2 MiB high_events=3 oom_kills=0",
                )
                (group / "memory.peak").unlink()
                self.assertIsNone(heavy.memory_sample(heavy.UNITS[1]))


if __name__ == "__main__":
    unittest.main()
