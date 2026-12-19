"""Serialize cooperating Phobos jobs across SSH and T3 sessions."""

import argparse
import fcntl
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

UNIT = "heavy-job.scope"
CTL = ["systemctl", "--user"]
cancelled = 0


def cancel(signum, frame):
    global cancelled
    cancelled = 128 + signum


def scope_property(name):
    # A supervisor killed with SIGKILL loses its flock before its scope exits.
    return subprocess.check_output(
        [*CTL, "show", UNIT, "--property=" + name, "--value"], text=True
    ).strip()


def loaded():
    return scope_property("LoadState") != "not-found"


def run(args, command):
    for name, value in (
        ("CARGO_BUILD_JOBS", "4"),
        ("RAYON_NUM_THREADS", "4"),
        ("RUST_TEST_THREADS", "2"),
    ):
        os.environ.setdefault(name, value)

    description = f"{args.label} (supervisor {os.getpid()})".strip()
    child = subprocess.Popen(
        [
            "systemd-run",
            "--user",
            "--scope",
            "--expand-environment=no",
            "--quiet",
            "--collect",
            "--unit=" + UNIT,
            "--slice=heavy.slice",
            "--description=" + description,
            f"--property=RuntimeMaxSec={args.runtime}",
            "--property=TimeoutStopSec=5",
            "--",
            *command,
        ]
    )
    try:
        while child.poll() is None and not cancelled:
            try:
                child.wait(timeout=0.25)
            except subprocess.TimeoutExpired:
                pass
    finally:
        # Keep the lock through teardown, including children left by a batch.
        if child.poll() is None:
            child.terminate()
        if scope_property("Description") == description:
            # --collect can unload the scope between show and stop.
            stop = subprocess.run(
                [*CTL, "--quiet", "stop", UNIT],
                check=False,
                stderr=subprocess.PIPE,
                text=True,
            )
            if stop.returncode and scope_property("Description") == description:
                sys.exit(stop.stderr.strip() or "heavy: scope teardown failed")
        child.wait()
    return cancelled or (
        child.returncode if child.returncode >= 0 else 128 - child.returncode
    )


def main():
    parser = argparse.ArgumentParser(prog="heavy")
    wait = parser.add_mutually_exclusive_group()
    wait.add_argument("--try", dest="wait", action="store_const", const=0)
    wait.add_argument("--wait", type=int, metavar="SECONDS")
    parser.add_argument("--runtime", type=int, default=7200, metavar="SECONDS")
    parser.add_argument("--label", default="Phobos heavy job")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command or args.runtime <= 0 or (args.wait is not None and args.wait < 0):
        parser.error("supply a command, positive runtime and nonnegative wait")

    runtime = Path(f"/run/user/{os.getuid()}")
    os.environ.setdefault("XDG_RUNTIME_DIR", str(runtime))
    if command == ["status"]:
        for resource in ("cpu", "memory", "io"):
            pressure = Path("/proc/pressure") / resource
            if pressure.exists():
                print(resource, pressure.read_text().splitlines()[0], flush=True)
        if not loaded():
            print("No active heavy scope")
            return 0
        return subprocess.call(
            [
                *CTL,
                "show",
                UNIT,
                "-p",
                "Description,ActiveState,ActiveEnterTimestamp,MemoryCurrent,TasksCurrent",
            ]
        )

    if UNIT in Path("/proc/self/cgroup").read_text().strip().split("/"):
        os.execvp(command[0], command)

    for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
        signal.signal(sig, cancel)

    start = time.monotonic()
    with (runtime / "heavy.lock").open("a") as lock:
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
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                pass
            else:
                if not loaded():
                    break
            if args.wait == 0:
                print("heavy: busy", file=sys.stderr)
                return 75
            if not queued:
                print("heavy: waiting for the Phobos slot", file=sys.stderr)
                queued = True
            time.sleep(0.25)
        if cancelled:
            return cancelled
        admitted = time.monotonic()
        print(f"heavy: queued {admitted - start:.2f}s", file=sys.stderr)
        result = run(args, command)
        print(
            f"heavy: ran {time.monotonic() - admitted:.2f}s, exit {result}",
            file=sys.stderr,
        )
        return result


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"heavy: {error}")
