"""Publish a small Hestia ops snapshot (T3, heavy, host, Gatus) to MQTT for Home Assistant."""

from __future__ import annotations

import json
import os
import re
import signal
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.request
from collections.abc import Callable
from pathlib import Path
from typing import Any

MAX_TITLES = 5
MAX_TEXT = 80
SQLITE_TIMEOUT = 1.0
SSH_TIMEOUT = 6
HTTP_TIMEOUT = 5

# T3's projections. Both queries stay on its partial indexes: the database is
# several gigabytes, so a scan of the wrong table every 30 seconds would hurt.
# Including 'queued' in the IN list matches runs_recovery_idx's WHERE predicate.
ACTIVE_THREADS = """
SELECT DISTINCT r.thread_id
FROM orchestration_v2_projection_runs r
JOIN orchestration_v2_projection_threads t USING (thread_id)
WHERE r.status IN ('queued', 'preparing', 'starting', 'running', 'waiting')
  AND r.status <> 'queued'
  AND t.deleted_at IS NULL AND t.archived_at IS NULL
"""
# A request whose run was cancelled can stay pending for good, so check the
# originating run through its node rather than the thread's latest run.
# A completed run can still have an open question.
WAITING_THREADS = """
SELECT t.thread_id, t.title
FROM orchestration_v2_projection_runtime_requests q
JOIN orchestration_v2_projection_threads t USING (thread_id)
LEFT JOIN orchestration_v2_projection_nodes n ON n.node_id = q.node_id
LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = n.run_id
WHERE q.status = 'pending'
  AND t.deleted_at IS NULL AND t.archived_at IS NULL
  AND COALESCE(r.status, '') NOT IN ('cancelled', 'failed', 'interrupted', 'rolled_back')
GROUP BY t.thread_id
ORDER BY MIN(q.created_at)
"""


def clip(text: str) -> str:
    text = " ".join(text.split())
    return text if len(text) <= MAX_TEXT else text[: MAX_TEXT - 1] + "…"


def read_t3(database: Path) -> dict[str, Any]:
    deadline = time.monotonic() + SQLITE_TIMEOUT
    connection = sqlite3.connect(f"file:{database}?mode=ro", uri=True, timeout=SQLITE_TIMEOUT)
    try:
        # Aborts a query that outlives the deadline, whatever its plan.
        connection.set_progress_handler(lambda: time.monotonic() > deadline, 10_000)
        active = {row[0] for row in connection.execute(ACTIVE_THREADS)}
        waiting = dict(connection.execute(WAITING_THREADS).fetchall())
    finally:
        connection.close()
    return {
        "running": len(active - waiting.keys()),
        "needs_you": len(waiting),
        "waiting": [clip(title) for title in list(waiting.values())[:MAX_TITLES]],
    }


def parse_heavy(output: str) -> dict[str, Any]:
    """Read `heavy status` (phobos/heavy.py). Raises when it isn't one."""
    owners = re.findall(r"^Slot owner: (.*)$", output, re.MULTILINE)
    scopes = re.findall(r"^Description=(.*)$", output, re.MULTILINE)
    # Prefer running scopes over a concurrent admission wait. Each live
    # supervisor also has an owner line, so never add the two counts.
    labels = scopes or owners
    queued = len(re.findall(r"^Queue \d+:", output, re.MULTILINE))
    if scopes:
        queued += len(re.findall(r"^Slot: (?!admitted).*", output, re.MULTILINE))
    if labels or re.search(r"^(Slot|Queue) transitioning", output, re.MULTILINE):
        label = ", ".join(re.sub(r" \(supervisor \d+\)$", "", name) for name in labels)
        state = "busy"
    elif re.search(r"^No slot owner$", output, re.MULTILINE):
        state, label = "idle", ""
    else:
        raise ValueError("unrecognised heavy status")
    result = {
        "state": state,
        "label": clip(label),
        "queued": queued,
    }
    if (
        owners
        and not scopes
        and re.search(r"^Slot: Windows RAM ", output, re.MULTILINE)
        and re.search(r"^No active heavy scope$", output, re.MULTILINE)
    ):
        result["waiting_for_memory"] = True
    return result


def read_heavy(
    command: list[str],
    standby: Path,
    *,
    ssh_failed: set[str] | None = None,
) -> dict[str, Any]:
    offline = {"state": "offline", "label": "", "queued": 0}
    # ares-port.nix creates this while ares is off, so don't try to connect.
    if standby.exists():
        if ssh_failed is not None:
            ssh_failed.clear()
        return offline
    try:
        result = subprocess.run(
            command,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            # The shared SSH connection keeps stderr open after the command
            # ends, so a pipe here would never see end of file.
            stderr=subprocess.DEVNULL,
            timeout=SSH_TIMEOUT,
            text=True,
            errors="replace",
            check=False,
        )
    except subprocess.TimeoutExpired:
        return offline
    if result.returncode == 255:
        if ssh_failed is not None and "ssh" not in ssh_failed:
            print(
                "ops-metrics: heavy ssh exited 255 (offline or auth failed)",
                file=sys.stderr,
                flush=True,
            )
            ssh_failed.add("ssh")
        return offline
    if result.returncode != 0:
        raise RuntimeError(f"heavy exited with status {result.returncode}")
    parsed = parse_heavy(result.stdout)
    if ssh_failed is not None:
        ssh_failed.clear()
    return parsed


def parse_ram_percent(meminfo: str) -> int:
    fields = dict(re.findall(r"^(\w+):\s+(\d+) kB$", meminfo, re.MULTILINE))
    return round(100 * (1 - int(fields["MemAvailable"]) / int(fields["MemTotal"])))


def disk_percent(path: str) -> int:
    """Used share of the space open to ordinary users, as `df` reports it."""
    stat = os.statvfs(path)
    used = stat.f_blocks - stat.f_bfree
    return round(100 * used / (used + stat.f_bavail))


def read_host() -> dict[str, Any]:
    return {
        "ram_percent": parse_ram_percent(Path("/proc/meminfo").read_text(encoding="ascii")),
        "disk_percent": disk_percent("/"),
    }


def parse_gatus(endpoints: Any) -> dict[str, Any]:
    # Results run oldest to newest. An endpoint without any has not failed.
    failing = [
        str(endpoint["name"])
        for endpoint in endpoints
        if endpoint.get("results") and not endpoint["results"][-1]["success"]
    ]
    return {
        "total": len(endpoints),
        "failing": len(failing),
        "names": [clip(name) for name in failing[:MAX_TITLES]],
    }


def read_gatus(url: str) -> dict[str, Any]:
    request = urllib.request.Request(url, headers={"User-Agent": "hestia-ops-metrics/1.0"})
    with urllib.request.urlopen(request, timeout=HTTP_TIMEOUT) as response:
        return parse_gatus(json.load(response))


class Collector:
    """Read every source, turning one that fails into null for this round."""

    def __init__(self, sources: dict[str, Callable[[], dict[str, Any]]]) -> None:
        self.sources = sources
        self.failed: set[str] = set()

    def collect(self) -> dict[str, Any]:
        snapshot: dict[str, Any] = {}
        for name, read in self.sources.items():
            try:
                snapshot[name] = read()
                self.failed.discard(name)
            except Exception as err:  # noqa: BLE001
                snapshot[name] = None
                # Once per outage, not every 30 seconds.
                if name not in self.failed:
                    print(f"ops-metrics: {name} unavailable: {err}", file=sys.stderr, flush=True)
                self.failed.add(name)
        return snapshot


def format_payload(snapshot: dict[str, Any]) -> str:
    return json.dumps(snapshot, separators=(",", ":"), ensure_ascii=False)


def run(config: dict[str, Any], collector: Collector, stop: threading.Event) -> None:
    import paho.mqtt.client as mqtt

    availability = config["availabilityTopic"]
    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2)
    client.will_set(availability, "offline", qos=1, retain=True)

    def on_connect(client, userdata, flags, reason, properties):
        if not reason.is_failure:
            client.publish(availability, "online", qos=1, retain=True)

    client.on_connect = on_connect
    client.connect_async(config["mqttHost"], config["mqttPort"])
    client.loop_start()
    try:
        while not stop.is_set():
            payload = format_payload(collector.collect())
            # Published even when unchanged: Home Assistant expires the
            # sensors when the snapshots stop. QoS 0 so none queue up offline.
            if client.is_connected():
                client.publish(config["stateTopic"], payload, qos=0, retain=True)
            stop.wait(config["intervalSeconds"])
    finally:
        if client.is_connected():
            client.publish(availability, "offline", qos=1, retain=True).wait_for_publish(timeout=2)
        client.disconnect()
        client.loop_stop()


def main() -> int:
    config = json.loads(Path(os.environ["OPS_METRICS_CONFIG"]).read_text(encoding="utf-8"))
    heavy_ssh_failed: set[str] = set()
    collector = Collector(
        {
            "t3": lambda: read_t3(Path(config["t3Database"])),
            "heavy": lambda: read_heavy(
                config["heavyCommand"], Path(config["aresStandby"]), ssh_failed=heavy_ssh_failed
            ),
            "host": read_host,
            "gatus": lambda: read_gatus(config["gatusUrl"]),
        }
    )
    stop = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stop.set())
    run(config, collector, stop)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
