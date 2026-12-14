"""Collect OpenWrt counters without installing an exporter on the 8 MB AP."""

import hashlib
import os
import subprocess
from pathlib import Path

directory = Path(os.environ["RUNTIME_DIRECTORY"])
key = Path(os.environ["CREDENTIALS_DIRECTORY"]) / "router-key"


def read(host, command):
    return subprocess.check_output(
        [
            "ssh",
            "-F",
            "/dev/null",
            "-i",
            str(key),
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=yes",
            "-o",
            "UserKnownHostsFile=/dev/null",
            "-o",
            "GlobalKnownHostsFile=/etc/ssh/ssh_known_hosts",
            f"root@{host}",
            command,
        ],
        timeout=12,
        text=True,
    ).splitlines()


def cerberus():
    cpu, memory, wan = read(
        "192.168.67.1",
        """
        set -e
        head -1 /proc/stat
        grep '^MemAvailable:' /proc/meminfo
        grep 'wan:' /proc/net/dev
    """,
    )
    ticks = list(map(int, cpu.split()[1:9]))
    yield f"cpu_ticks_total {sum(ticks)}"
    yield f"cpu_idle_ticks_total {ticks[3]}"
    yield f"memory_available_bytes {int(memory.split()[1]) * 1024}"
    fields = wan.split()
    for direction, start in (("receive", 1), ("transmit", 9)):
        for i, counter in enumerate(("bytes", "packets", "errors", "drops")):
            yield f"wan_{direction}_{counter}_total {int(fields[start + i])}"


def hermes():
    lines = read(
        "192.168.67.2",
        """
        set -e
        for radio in phy0-ap0 phy1-ap0; do
            echo "radio $radio"
            iw dev "$radio" survey dump
            iw dev "$radio" station dump
        done
    """,
    )
    for line in lines:
        fields = line.split()
        if line.startswith("radio "):
            radio = f'radio="{fields[1]}"'
            active = False
        elif line.startswith("Station "):
            # Keep raw client addresses out of the cluster.
            client = hashlib.sha256(fields[1].encode()).hexdigest()[:12]
            labels = f'{radio},client="{client}"'
        elif fields[:1] == ["frequency:"]:
            active = "[in use]" in line
        elif active and fields[:1] == ["channel"] and fields[1] in ("active", "busy"):
            yield f"wifi_channel_{fields[1]}_seconds_total{{{radio}}} {int(fields[3]) / 1000}"
        elif fields[:2] == ["connected", "time:"]:
            yield f"wifi_connected_seconds{{{labels}}} {int(fields[2])}"
        elif fields[:1] == ["signal:"]:
            yield f"wifi_signal_dbm{{{labels}}} {int(fields[1])}"
        # A station that has sent no data yet reports "(unknown)".
        elif fields[1:2] == ["bitrate:"] and fields[3:4] == ["MBit/s"]:
            yield f"wifi_{fields[0]}_bits_per_second{{{labels}}} {float(fields[2]) * 1e6}"
        elif fields[:1] == ["tx"] and fields[1] in ("packets:", "retries:", "failed:"):
            yield f"wifi_tx_{fields[1][:-1]}_total{{{labels}}} {int(fields[2])}"


for name, collect in (("cerberus", cerberus), ("hermes", hermes)):
    try:
        samples = [f"openwrt_{sample}\n" for sample in collect()]
        up = 1
    # Catch everything: an uncaught error would leave the last file in place.
    except Exception as error:  # noqa: BLE001
        print(f"{name} collection failed: {error}")
        samples = []
        up = 0
    samples.append(f'openwrt_up{{device="{name}"}} {up}\n')
    # Replace even on failure so Alloy never reports old readings as current.
    temp = directory / f"{name}.tmp"
    temp.write_text("".join(samples))
    temp.replace(directory / f"{name}.prom")
