"""Schedule cooperating Phobos jobs across SSH and T3 sessions."""

import argparse
import base64
import fcntl
import itertools
import json
import os
import re
import signal
import sqlite3
import stat
import subprocess
import sys
import time
from contextlib import ExitStack, suppress
from dataclasses import dataclass
from pathlib import Path

UNITS = tuple(f"heavy-job-{i}.scope" for i in range(1, 4))
LEGACY = "heavy-job.scope"
MAX_GIB = 14
CTL = ["systemctl", "--user"]
cancelled = 0

# Packaged with heavy.py in the Nix store. Neither SSH hop reads job stdin.
SCRIPT = r"""
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ([Environment]::MachineName -ne 'ARES') { throw 'Expected Ares' }
$paths = @(
  '\Memory\Available Bytes'
  '\Memory\Committed Bytes'
  '\Memory\Commit Limit'
  '\Memory\Pages Input/sec'
  '\Memory\Pages Output/sec'
)
Get-Counter -Counter $paths -SampleInterval 1 -MaxSamples 7 | ForEach-Object {
  $values = @{}
  foreach ($item in $_.CounterSamples) {
    if ($item.Status -notin 0,1) { throw 'Invalid counter' }
    $values[($item.Path -replace '^\\\\[^\\]+', '')] = $item.RawValue
  }
  $vm = @(Get-Process -Name VmmemWSL)
  if ($vm.Count -ne 1) { throw 'Expected one WSL VM' }
  @{
    unixMs = ([DateTimeOffset]$_.Timestamp).ToUnixTimeMilliseconds()
    availableBytes = $values[$paths[0]]
    committedBytes = $values[$paths[1]]
    commitLimitBytes = $values[$paths[2]]
    pagesIn = $values[$paths[3]]
    pagesOut = $values[$paths[4]]
    pageBytes = [Environment]::SystemPageSize
    workingSetBytes = $vm[0].WorkingSet64
    privateBytes = $vm[0].PrivateMemorySize64
  } | ConvertTo-Json -Compress
}
"""
PROBE = (
    "timeout 14 ssh -nT -o BatchMode=yes ares "
    "powershell.exe -NoProfile -NonInteractive -EncodedCommand "
    + base64.b64encode(SCRIPT.encode("utf-16le")).decode("ascii")
)
GIB = 1024**3
MAX_PASSES = 2
PROBE_TIMEOUT = 18
STOP_TIMEOUT = 5


@dataclass(frozen=True)
class Budget:
    scope: float = 0
    external: int = 0
    reserve: int = 0

    def plus(self, other):
        return Budget(
            self.scope + other.scope,
            self.external + other.external,
            max(self.reserve, other.reserve),
        )


@dataclass(frozen=True)
class Headroom:
    fresh: int
    reusable: int
    guest: int

    def fits(self, budget):
        total = budget.scope + budget.external
        return (
            total <= MAX_GIB
            and self.guest >= total * GIB
            and self.fresh >= budget.reserve * GIB
            and self.reusable >= (budget.reserve + total) * GIB
        )


@dataclass(frozen=True)
class Shortfall:
    reason: str
    available: Headroom


def guest_memory():
    info = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        key, value, *_ = line.split()
        info[key] = int(value) * 1024
    total, available = info.get("MemTotal:", 0), info.get("MemAvailable:", 0)
    if not 0 < available <= total:
        raise ValueError("invalid Phobos memory")
    return total - available, available


def pressure(data, budget):
    rows = [json.loads(line) for line in data.splitlines()]
    fields = (
        "unixMs",
        "availableBytes",
        "commitLimitBytes",
        "committedBytes",
        "pagesIn",
        "pagesOut",
        "pageBytes",
        "workingSetBytes",
        "privateBytes",
    )
    if len(rows) != 7:
        return "missing Windows samples"
    for row in rows:
        if (
            not isinstance(row, dict)
            or any(type(row.get(k)) is not int or row[k] < 0 for k in fields)
            or row["pageBytes"] != 4096
        ):
            return "invalid Windows counters"
    for a, b in itertools.pairwise(rows):
        if not 500 <= b["unixMs"] - a["unixMs"] <= 2000 or any(
            b[k] < a[k] for k in ("pagesIn", "pagesOut")
        ):
            return "Windows sample gap or counter reset"
    if not -500 <= time.time() * 1000 - rows[-1]["unixMs"] <= 2000:
        return "stale or future Windows sample"
    ram = min(r["availableBytes"] for r in rows)
    commit = min(r["commitLimitBytes"] - r["committedBytes"] for r in rows)
    pages_in = rows[-1]["pagesIn"] - rows[0]["pagesIn"]
    pages_out = rows[-1]["pagesOut"] - rows[0]["pagesOut"]
    active, guest = guest_memory()
    # Take minima independently so reclaim during the window cannot count twice.
    resident = min(guest, max(0, min(r["workingSetBytes"] for r in rows) - active))
    private = max(0, min(r["privateBytes"] for r in rows) - active)
    room = Headroom(min(ram, commit), min(ram + resident, commit + private), guest)
    amounts = (
        f"Windows RAM {ram / GIB:.2f} GiB, commit free {commit / GIB:.2f} GiB, "
        f"WSL credit {resident / GIB:.2f}/{private / GIB:.2f} GiB, "
        f"Phobos available {guest / GIB:.2f} GiB"
    )
    # Pages Input/sec includes mapped file reads, even without memory pressure.
    if pages_out > 1024 or (pages_out > 0 and pages_in > 16384):
        return f"{amounts}, paging ({pages_in} pages in, {pages_out} out)"
    if not room.fits(budget):
        return Shortfall(amounts, room)
    print(f"heavy: {amounts}", file=sys.stderr)
    return None


def probe(deadline, budget):
    end = min(deadline, time.monotonic() + PROBE_TIMEOUT)
    try:
        with subprocess.Popen(
            ["ssh", "-nT", "-o", "BatchMode=yes", "hestia", PROBE],
            stdout=subprocess.PIPE,
        ) as child:
            while not cancelled and (left := end - time.monotonic()) > 0:
                try:
                    data, _ = child.communicate(timeout=min(left, 0.25))
                except subprocess.TimeoutExpired:
                    continue
                if child.returncode:
                    return "Windows probe failed via Hestia"
                return pressure(data, budget)
            child.kill()
            return "Windows probe timed out"
    except (OSError, ValueError):
        return "Windows probe unavailable or malformed"


def try_lock(file):
    try:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except BlockingIOError:
        return False


def live_tickets(runtime):
    # Under the short queue guard only. Death (even SIGKILL) releases the
    # private flock. Never remove the shared guard or slot lock.
    tickets = []
    for path in sorted(runtime.glob("heavy.ticket.*"), key=lambda p: p.suffix):
        with path.open() as file:
            if try_lock(file):
                path.unlink()
            else:
                tickets.append(path)
    return tickets


SHORT = "heavy.ticket.short."
EXCLUSIVE = "heavy.ticket.exclusive."


def ticket_budget(ticket):
    scope, external, reserve, seconds = map(
        int, ticket.stem.rsplit(".", 1)[1].split("-")
    )
    return Budget(scope / 1024, external, reserve), seconds


def pool(runtime):
    # Under heavy.guard. Only the admission owner writes a slot, once,
    # before releasing admission. Its ticket flock lives through teardown.
    tickets = live_tickets(runtime)
    running = {}
    for unit in UNITS:
        path = runtime / unit
        if path.exists():
            ticket = runtime / path.read_text()
            if ticket in tickets:
                running[unit] = ticket
                tickets.remove(ticket)
    return tickets, running


def turn_order(tickets, previous, priority=()):
    # Alternate while both classes wait. The slot record survives handoff,
    # including a denied admission or a killed supervisor. Labels are opaque.
    rest = [t for t in tickets if t not in priority]
    # A later short job must never displace a draining benchmark.
    for i, t in enumerate(rest):
        if t.name.startswith(EXCLUSIVE):
            return turn_order(rest[:i], previous, priority) + [t] + rest[i + 1 :]
    short = [t for t in rest if t.name.startswith(SHORT)]
    regular = [t for t in rest if not t.name.startswith(SHORT)]
    if priority:
        previous = priority[-1].name
    groups = (regular, short) if previous.startswith(SHORT) else (short, regular)
    return list(priority) + [
        t for pair in itertools.zip_longest(*groups) for t in pair if t
    ]


def turn_state(runtime, tickets):
    path = runtime / "heavy.turn"
    if not path.exists():
        return "", []
    previous, *names = path.read_text().split()
    live = {t.name: t for t in tickets}
    return previous, [live[name] for name in names if name in live]


def save_turn(owner, *priority):
    # Under heavy.guard. Publish the last grant and reserved turns together.
    # A kill while updating the status in heavy.admission cannot change the order.
    temporary = owner.parent / "heavy.turn.tmp"
    temporary.write_text("\n".join(t.name for t in (owner, *priority)))
    temporary.replace(owner.parent / "heavy.turn")


def offer_turn(ticket, available, remaining, active):
    if ticket.name.startswith(EXCLUSIVE):
        return False
    runtime = ticket.parent
    with (runtime / "heavy.guard").open("a") as guard:
        if not try_lock(guard):
            return False
        waiting = [t for t in pool(runtime)[0] if t != ticket]
        for other in turn_order(waiting, ticket.name):
            if other.name.startswith(EXCLUSIVE):
                break
            try:
                budget, seconds = ticket_budget(other)
            except ValueError:  # Older launcher without a scope breakdown.
                continue
            if not available.fits(active.plus(budget)):
                continue
            # Leave time for both fresh probes and scope teardown.
            if (
                remaining is not None
                and int(seconds) + 2 * PROBE_TIMEOUT + STOP_TIMEOUT > remaining
            ):
                continue
            save_turn(ticket, other, ticket)
            return True
    return False


def backfill_demand(ticket):
    if ticket.name.startswith(EXCLUSIVE):
        return None
    try:
        budget, _ = ticket_budget(ticket)
    except ValueError:  # Never pass an unknown reservation.
        return None
    return budget.scope + budget.external


def take_turn(runtime, stack, ticket, lock, args):
    with (runtime / "heavy.guard").open("a") as guard:
        if not try_lock(guard):
            return ticket, False
        tickets, running = pool(runtime)
        if ticket is None:
            if tickets and args.wait == 0:
                return None, False
            number = time.monotonic_ns()
            if tickets:
                number = max(number, int(tickets[-1].suffix[1:]) + 1)
            prefix = (
                EXCLUSIVE
                if args.exclusive
                else SHORT
                if args.short
                else "heavy.ticket."
            )
            ticket = (
                runtime / f"{prefix}{int(args.memory_gib * 1024)}-{args.external_gib}-"
                f"{args.reserve_gib}-{args.runtime}.{number:020d}"
            )
            file = stack.enter_context(ticket.open("x"))
            fcntl.flock(file, fcntl.LOCK_EX)
            print(args.description, file=file, flush=True)
            tickets.append(ticket)
        if (
            args.blocked
            and args.blocked.issubset(running.values())
            and time.monotonic() < args.retry_at
        ):
            return ticket, False
        args.blocked = None
        if len(running) == len(UNITS) or (args.exclusive and running):
            return ticket, False
        previous, priority = turn_state(runtime, tickets)
        head = turn_order(tickets, previous, priority)[0]
        free = older_free = MAX_GIB
        for other in running.values():
            if other.name.startswith(EXCLUSIVE):
                return ticket, False
            budget, _ = ticket_budget(other)
            free -= budget.scope + budget.external
            if other.suffix < head.suffix:
                older_free -= budget.scope + budget.external
        reserved = priority[1:]
        over = args.memory_gib + args.external_gib > free
        if ticket != head or over:
            # Stop backfilling as soon as the head fits alongside older
            # jobs, so younger jobs cannot keep one another ahead of it.
            demand = backfill_demand(head)
            if not running or demand is None or demand <= older_free:
                return ticket, False
            reserved = [head]
        if over:
            # Only the head can probe above the cap to offer a smaller job.
            can_offer = len(tickets) > 1 and not args.short and args.passes < MAX_PASSES
            if ticket != head or not can_offer:
                return ticket, False
        elif ticket != head:
            # Alternate only among fitting jobs before the first barrier.
            fitting = []
            for other in tickets:
                demand = backfill_demand(other)
                if demand is None:
                    break
                if demand <= free:
                    fitting.append(other)
            if not fitting or turn_order(fitting, previous)[0] != ticket:
                return ticket, False
        if not try_lock(lock):
            return ticket, False
        args.unit = next(unit for unit in UNITS if unit not in running)
        args.running = running
        args.borrowed = ticket != head or len(priority) == 2
        save_turn(ticket, *reserved)
        publish(lock, ticket, "waiting for prior scope to drain")
        return ticket, True


def queue_status(runtime):
    with (runtime / "heavy.guard").open("a") as guard:
        if not try_lock(guard):
            print("Queue transitioning")
            return
        tickets, running = pool(runtime)
        for unit, ticket in running.items():
            print("Slot owner:", ticket.read_text().strip())
            print("Slot: admitted in", unit)
        with (runtime / "heavy.admission").open("a+") as lock:
            busy = not try_lock(lock)
            lock.seek(0)
            token, _, reason = lock.read().partition("\n")
        head = next((t for t in tickets if t.name == token), None)
        if busy and head:
            tickets.remove(head)
            with head.open() as file:
                if try_lock(file):
                    print("Slot transitioning")
                else:
                    print("Slot owner:", file.read().strip())
                    print("Slot:", reason.strip() or "transitioning")
        elif busy:
            print("Slot transitioning or held by an older launcher")
        elif not running:
            print("No slot owner")
        order = turn_order(tickets, *turn_state(runtime, tickets))
        for position, ticket in enumerate(order, 1):
            reason = "waiting for slot" if position == 1 else "waiting for earlier jobs"
            print(f"Queue {position}: {ticket.read_text().strip()} ({reason})")


def publish(lock, ticket, reason):
    lock.truncate(0)
    print(ticket.name, reason, sep="\n", file=lock, flush=True)


def reserve_slot(lock, ticket, args, deadline):
    # Admission is still locked, so the set can only shrink. Check lost
    # supervisors outside the queue guard, then recheck the survivors.
    pending = set(args.running)
    while True:
        with (ticket.parent / "heavy.guard").open("a") as guard:
            if not try_lock(guard):
                return "queue transitioning"
            _, running = pool(ticket.parent)
            missing = pending - running.keys()
            if not missing:
                if cancelled or time.monotonic() >= deadline:
                    return "admission expired"
                (ticket.parent / args.unit).write_text(ticket.name)
                fcntl.flock(lock, fcntl.LOCK_UN)
                return None
        if any(loaded(unit, deadline) for unit in missing):
            return "waiting for prior scope to drain"
        pending -= missing


def admit(lock, ticket, args, start):
    # Only the slot owner samples. Bound the memory wait even without --wait.
    deadline = start + args.wait if args.wait else time.monotonic() + args.remaining

    reserve = args.reserve_gib
    required = reserve + args.memory_gib + args.external_gib
    budget = (
        f"need {required} GiB each (Windows {reserve}, "
        f"scope {args.memory_gib}, external {args.external_gib})"
    )
    print(f"heavy: {budget}", file=sys.stderr)
    publish(lock, ticket, "checking Windows memory, " + budget)
    # Admission is serial. Reserve the whole snapshot until we commit or
    # yield, even if a supervisor dies in the middle of the probe.
    active = Budget()
    for other in args.running.values():
        active = active.plus(ticket_budget(other)[0])
    combined = active.plus(Budget(args.memory_gib, args.external_gib, reserve))
    while not cancelled and time.monotonic() < deadline:
        reason = probe(deadline, combined)
        if cancelled:
            return False
        if reason is None:
            reason = reserve_slot(lock, ticket, args, deadline)
            if reason is None:
                return True
        low = isinstance(reason, Shortfall)
        message = reason.reason if low else reason
        print(f"heavy: {message}", file=sys.stderr)
        publish(lock, ticket, message)
        if args.wait == 0 or args.short:
            return False
        if (
            low
            and not args.borrowed
            and args.passes < MAX_PASSES
            and deadline - time.monotonic() >= PROBE_TIMEOUT
            and offer_turn(
                ticket,
                reason.available,
                deadline - time.monotonic() if args.wait else None,
                active,
            )
        ):
            args.passes += 1
            print(
                f"heavy: yielding for a smaller job ({args.passes}/{MAX_PASSES})",
                file=sys.stderr,
            )
            return None
        if args.running and (
            low or args.borrowed or combined.scope + combined.external > MAX_GIB
        ):
            # Back off between probes while waiting on active reservations.
            args.blocked = set(args.running.values())
            args.retry_at = time.monotonic() + 10
            return None
        if args.borrowed:
            # Return a borrowed turn immediately after a failed probe.
            return None
        retry = min(deadline, time.monotonic() + 10)
        while not cancelled and time.monotonic() < retry:
            time.sleep(0.25)
    return False


def cancel(signum, frame):
    global cancelled
    cancelled = 128 + signum


def scope_property(unit, name, timeout=None):
    # A supervisor killed with SIGKILL loses its flock before its scope exits.
    return subprocess.check_output(
        [*CTL, "show", unit, "--property=" + name, "--value"],
        text=True,
        timeout=timeout,
    ).strip()


def loaded(unit, deadline=None):
    timeout = 2 if deadline is None else min(2, deadline - time.monotonic())
    if timeout <= 0:
        return True
    try:
        return scope_property(unit, "LoadState", timeout) != "not-found"
    except subprocess.TimeoutExpired:
        return True


def memory_sample(unit, pid=None):
    # --collect can remove a finished scope before its supervisor wakes up.
    # Don't accidentally report the parent cgroup or change the job exit code.
    try:
        # systemd-run --scope execs the command. Avoid spawning systemctl
        # every second while the command is running.
        if pid is None:
            group = scope_property(unit, "ControlGroup")
        else:
            group = Path(f"/proc/{pid}/cgroup").read_text().strip().removeprefix("0::")
        if not group.endswith("/" + unit):
            return None
        path = Path("/sys/fs/cgroup") / group.lstrip("/")

        def counters(name):
            return dict(line.split() for line in (path / name).read_text().splitlines())

        stat = counters("memory.stat")
        events = counters("memory.events")
        peak = int((path / "memory.peak").read_text())
        return (
            f"peak={peak // 2**20} MiB anon={int(stat['anon']) // 2**20} MiB "
            f"file={int(stat['file']) // 2**20} MiB "
            f"high_events={events['high']} oom_kills={events['oom_kill']}"
        )
    except (OSError, subprocess.CalledProcessError, KeyError, ValueError):
        return None


def report(message):
    # A disconnected reader must not turn a finished job into exit 120
    # when Python flushes buffered stderr at shutdown.
    with suppress(OSError):
        os.write(2, (message + "\n").encode())


def run(args, command):
    for name, value in (
        ("CARGO_BUILD_JOBS", "4"),
        ("RAYON_NUM_THREADS", "4"),
        ("RUST_TEST_THREADS", "2"),
    ):
        os.environ.setdefault(name, value)

    unit = args.unit
    description = args.description
    child = subprocess.Popen(
        [
            "systemd-run",
            "--user",
            "--scope",
            "--expand-environment=no",
            "--quiet",
            "--collect",
            "--unit=" + unit,
            "--slice=heavy.slice",
            "--description=" + description,
            f"--property=MemoryHigh={int(args.memory_gib * 1024)}M",
            f"--property=RuntimeMaxSec={args.runtime}",
            f"--property=TimeoutStopSec={STOP_TIMEOUT}",
            "--",
            # A SIGKILL between fork and scope creation releases the ticket
            # before systemd can see the orphan. Check again inside the scope.
            "/bin/sh",
            "-c",
            '[ "$PPID" = "$1" ] || exit 75; shift; exec "$@"',
            "heavy",
            str(os.getpid()),
            *command,
        ]
    )
    sample = None
    next_sample = time.monotonic()
    try:
        while child.poll() is None and not cancelled:
            try:
                child.wait(timeout=0.25)
            except subprocess.TimeoutExpired:
                if time.monotonic() >= next_sample:
                    sample = memory_sample(unit, child.pid) or sample
                    next_sample = time.monotonic() + 1
    finally:
        # Keep the lock through teardown, including children left by a batch.
        if child.poll() is None:
            child.terminate()
        if scope_property(unit, "Description") == description:
            # --collect can unload the scope between show and stop.
            stop = subprocess.run(
                [*CTL, "--quiet", "stop", unit],
                check=False,
                stderr=subprocess.PIPE,
                text=True,
            )
            if stop.returncode and scope_property(unit, "Description") == description:
                sys.exit(stop.stderr.strip() or "heavy: scope teardown failed")
        child.wait()
    if sample or child.returncode:
        report(
            f"heavy: MemoryHigh={args.memory_gib} GiB, last sample: "
            f"{sample or 'unavailable'}"
        )
    return cancelled or (
        child.returncode if child.returncode >= 0 else 128 - child.returncode
    )


PROJECT = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}")


# Scratch checkouts often have no .git directory. Read only the conventional
# dev-shell declaration at the start of the flake. Never evaluate project code.
SHELL_NAME = re.compile(
    rb'\s*\{\s*description\s*=\s*"([^"]+) '
    rb'(?:development|dev) (?:environment|shell)"\s*;'
)


def shell_project(root):
    # A FIFO or symlink in a staged checkout must not stall or redirect a read.
    with ExitStack() as stack:
        try:
            directory = os.open(root, os.O_DIRECTORY | os.O_NOFOLLOW)
            stack.callback(os.close, directory)
            fd = os.open(
                "flake.nix",
                os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                dir_fd=directory,
            )
        except FileNotFoundError:
            return None
        except NotADirectoryError:
            # A regular file named source or repo cannot contain a flake.
            return None if stat.S_ISREG(root.lstat().st_mode) else ""
        except OSError:
            return ""
        stack.callback(os.close, fd)
        info = os.fstat(fd)
        if info.st_uid == os.getuid() and stat.S_ISREG(info.st_mode):
            match = SHELL_NAME.match(os.read(fd, 512))
            if match:
                name = match[1].decode("ascii", errors="replace")
                if PROJECT.fullmatch(name):
                    return name.lower()
    return ""


def project_name():
    # Never use an arbitrary scratch directory name, command or label.
    cwd = Path.cwd()
    home = Path.home()
    for root in (home / ".t3/projects", home / ".t3/worktrees", home / "git"):
        if cwd != root and cwd.is_relative_to(root):
            name = cwd.relative_to(root).parts[0]
            if PROJECT.fullmatch(name):
                return name
    if home not in cwd.parents and Path("/tmp") not in cwd.parents:
        return ""
    # A wrapper and its staged checkout may describe different projects.
    # Ignore missing files only. An unreadable or unfamiliar flake vetoes a match.
    names = {shell_project(root) for root in (cwd, cwd / "source", cwd / "repo")}
    names.discard(None)
    return names.pop() if len(names) == 1 else ""


def record(args, start, result):
    end = time.monotonic()
    stop = args.admitted if args.admitted is not None else end
    queue = round((stop - start) * 1000)
    ran = None if args.admitted is None else round((end - stop) * 1000)
    state = Path.home() / ".local/state/saha-heavy"
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(state / "jobs.db", timeout=1)
    try:
        with db:
            db.execute(
                "CREATE TABLE IF NOT EXISTS jobs "
                "(at INTEGER, project TEXT, queue INTEGER, admission INTEGER, "
                "run INTEGER, result INTEGER)"
            )
            db.execute(
                "INSERT INTO jobs VALUES (?,?,?,?,?,?)",
                (
                    int(time.time() * 1000),
                    args.project or "",
                    queue,
                    None if args.admission is None else round(args.admission * 1000),
                    ran,
                    result,
                ),
            )
            db.execute("DELETE FROM jobs WHERE rowid <= last_insert_rowid() - 10000")
    finally:
        db.close()


def main():
    parser = argparse.ArgumentParser(prog="heavy", allow_abbrev=False)
    wait = parser.add_mutually_exclusive_group()
    wait.add_argument("--try", dest="wait", action="store_const", const=0)
    wait.add_argument("--wait", type=int, metavar="SECONDS")
    parser.add_argument("--runtime", type=int, metavar="SECONDS")
    workload = parser.add_mutually_exclusive_group()
    workload.add_argument(
        "--focused",
        action="store_true",
        help="prebuilt, bounded verification only (1.5 GiB scope, 2 GiB reserve)",
    )
    workload.add_argument(
        "--memory-gib",
        type=int,
        metavar="GIB",
        help="measured scope peak and MemoryHigh (minimum 2), reserving 2 GiB "
        "for Windows. Omit for a 4 GiB scope and 4 GiB reserve",
    )
    parser.add_argument(
        "--external-gib",
        type=int,
        default=0,
        metavar="GIB",
        help="additional concurrent memory in Phobos outside the scope, admission only",
    )
    kind = parser.add_mutually_exclusive_group()
    kind.add_argument(
        "--exclusive",
        action="store_true",
        help="drain the pool and run alone",
    )
    kind.add_argument(
        "--short",
        action="store_true",
        help="alternate with ordinary jobs, one memory probe, 120s maximum runtime",
    )
    parser.add_argument("--project", help="Saha project name for scratch builds")
    parser.add_argument("--label", default="Phobos heavy job")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.project is not None and not PROJECT.fullmatch(args.project):
        parser.error("--project needs a repository name without a path")
    label = " ".join(args.label.splitlines())
    args.description = f"{label} (supervisor {os.getpid()})".strip()
    if args.exclusive:
        args.description = "[exclusive] " + args.description
    if args.runtime is None:
        args.runtime = 120 if args.short else 7200
    if args.short:
        if args.runtime > 120:
            parser.error("--short limits --runtime to 120 seconds")
        args.description = "[short] " + args.description
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command or args.runtime <= 0 or (args.wait is not None and args.wait < 0):
        parser.error("supply a command, positive runtime and nonnegative wait")
    if args.memory_gib is not None and args.memory_gib < 2:
        parser.error("--memory-gib must be at least 2")
    if args.external_gib < 0 or (args.focused and args.external_gib):
        parser.error(
            "--external-gib must be nonnegative and cannot be used with --focused"
        )
    args.reserve_gib = 2
    if args.focused:
        # Allow 512 MiB for warm workers and a full 1 GiB fixture mount.
        args.memory_gib = 1.5
    elif args.memory_gib is None:
        # External demand alone says nothing about the scope's peak.
        args.memory_gib = 4
        args.reserve_gib = 4

    if args.memory_gib + args.external_gib > MAX_GIB:
        parser.error(f"combined scope and external demand exceeds {MAX_GIB} GiB")
    args.blocked = None
    args.passes = 0
    args.remaining = 120
    runtime = Path(f"/run/user/{os.getuid()}")
    os.environ.setdefault("XDG_RUNTIME_DIR", str(runtime))
    if command == ["status"]:
        for resource in ("cpu", "memory", "io"):
            pressure = Path("/proc/pressure") / resource
            if pressure.exists():
                print(resource, pressure.read_text().splitlines()[0], flush=True)
        queue_status(runtime)
        units = [unit for unit in (*UNITS, LEGACY) if loaded(unit)]
        if not units:
            print("No active heavy scope")
        for unit in units:
            print(f"Systemd scope {unit} (original supervisor may have exited):")
            print("Scope memory:", memory_sample(unit) or "unavailable", flush=True)
            result = subprocess.call(
                [
                    *CTL,
                    "show",
                    unit,
                    "-p",
                    "Description,ActiveState,ActiveEnterTimestamp,TasksCurrent",
                    "-p",
                    "MemoryCurrent,MemoryHigh,MemoryMax,MemorySwapCurrent,MemorySwapMax",
                ]
            )
            if result:
                return result
        return 0

    if {*UNITS, LEGACY}.intersection(
        Path("/proc/self/cgroup").read_text().strip().split("/")
    ):
        signal.signal(signal.SIGPIPE, signal.SIG_DFL)
        os.execvp(command[0], command)

    for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
        signal.signal(sig, cancel)

    with suppress(OSError, RuntimeError):
        args.project = args.project or project_name()
    start = time.monotonic()
    args.admission = None
    args.admitted = None
    result = None
    try:
        result = supervise(runtime, args, command, start)
        return result
    finally:
        # After ticket and slot release. Telemetry must never change the exit.
        try:
            record(args, start, result)
        except (OSError, sqlite3.Error, RuntimeError):
            report("heavy: timing unavailable")


def drained(legacy, running, deadline):
    # Older supervisors take an exclusive flock. Keep a shared lock until
    # teardown. A live scope without a supervisor might be exclusive.
    try:
        fcntl.flock(legacy, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return False
    return not any(loaded(u, deadline) for u in (*UNITS, LEGACY) if u not in running)


def supervise(runtime, args, command, start):
    with (
        (runtime / "heavy.lock").open("a") as legacy,
        (runtime / "heavy.admission").open("a") as lock,
        ExitStack() as stack,
    ):
        deadline = start + args.wait if args.wait else None
        ticket = None
        owner = False
        # Python closes the descriptor on exec. Only the supervisor owns it.
        queued = False
        while not cancelled:
            if (
                queued
                and args.wait is not None
                and time.monotonic() - start >= args.wait
            ):
                print("heavy: busy", file=sys.stderr)
                return 75
            if not owner:
                ticket, owner = take_turn(runtime, stack, ticket, lock, args)
            if owner and drained(legacy, args.running, deadline):
                checking = time.monotonic()
                prior = args.admission or 0
                print(
                    f"heavy: slot wait {checking - start - prior:.2f}s", file=sys.stderr
                )
                allowed = admit(lock, ticket, args, start)
                elapsed = time.monotonic() - checking
                args.admission = prior + elapsed
                print(f"heavy: admission {args.admission:.2f}s", file=sys.stderr)
                if allowed is True:
                    break
                if not args.blocked:
                    args.remaining -= elapsed
                if allowed is False or (not args.wait and args.remaining <= 0):
                    print("heavy: admission denied", file=sys.stderr)
                    return cancelled or 75
                fcntl.flock(lock, fcntl.LOCK_UN)
                owner = False
            if args.wait == 0:
                print("heavy: busy", file=sys.stderr)
                return 75
            if not queued:
                print("heavy: waiting for the Phobos slot", file=sys.stderr)
                queued = True
            time.sleep(0.25)
        if cancelled:
            return cancelled
        admitted = args.admitted = time.monotonic()
        print(f"heavy: queued {admitted - start:.2f}s", file=sys.stderr)
        result = run(args, command)
        report(f"heavy: ran {time.monotonic() - admitted:.2f}s, exit {result}")
        return result


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"heavy: {error}")
