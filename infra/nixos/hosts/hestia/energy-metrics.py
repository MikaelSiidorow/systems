"""Export Zigbee wall-plug readings and Finnish 15-minute spot/tariff prices for Alloy."""

from __future__ import annotations

import json
import math
import os
import signal
import sys
import threading
import time
import urllib.request
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

HELSINKI = ZoneInfo("Europe/Helsinki")
INTERVAL_SECONDS = 900
DEFAULT_STALE_SECONDS = 300
SPOT_HINTA_URL = "https://api.spot-hinta.fi/TodayAndDayForward?priceResolution=15"
PORSSISAHKO_URL = "https://api.porssisahko.net/v2/latest-prices.json"
HTTP_TIMEOUT = 15
CACHE_RETENTION_SECONDS = 48 * 3600


def is_finite_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def parse_iso_utc_epoch(raw: str) -> int:
    text = raw.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is None:
        raise ValueError(f"Timestamp missing timezone offset: {raw!r}")
    return int(dt.astimezone(timezone.utc).timestamp())


def slot_start_utc(now: float) -> int:
    return (int(math.floor(now)) // INTERVAL_SECONDS) * INTERVAL_SECONDS


def parse_tariffs(raw_tariffs: list[dict[str, Any]]) -> list[dict[str, Any]]:
    parsed: list[dict[str, Any]] = []
    for entry in raw_tariffs:
        effective_from = parse_iso_utc_epoch(entry["effectiveFrom"])
        parsed.append({**entry, "_effective_epoch": effective_from})
    parsed.sort(key=lambda item: item["_effective_epoch"])
    return parsed


def active_tariff(tariffs: list[dict[str, Any]], at_epoch: int) -> dict[str, Any] | None:
    chosen: dict[str, Any] | None = None
    for entry in tariffs:
        if entry["_effective_epoch"] <= at_epoch:
            chosen = entry
        else:
            break
    return chosen


def resolve_transfer_ex_vat(transfer_cfg: Any, at_epoch: int) -> float | None:
    """Resolve flat or Europe/Helsinki time-of-use transfer fee (EUR/kWh ex-VAT)."""
    if transfer_cfg is None:
        return None
    if is_finite_number(transfer_cfg):
        return float(transfer_cfg)
    if not isinstance(transfer_cfg, dict):
        raise ValueError(f"Unsupported transfer config: {transfer_cfg!r}")

    local_dt = datetime.fromtimestamp(at_epoch, tz=timezone.utc).astimezone(HELSINKI)
    for rule in transfer_cfg.get("rules", []):
        months = rule.get("months")
        if months is not None and local_dt.month not in months:
            continue
        weekdays = rule.get("weekdays")
        if weekdays is not None and local_dt.weekday() not in weekdays:
            continue
        start_hour = rule.get("startHour")
        end_hour = rule.get("endHour")
        if start_hour is not None and end_hour is not None:
            hour = local_dt.hour
            if start_hour < end_hour:
                if not (start_hour <= hour < end_hour):
                    continue
            elif start_hour > end_hour:
                if not (hour >= start_hour or hour < end_hour):
                    continue
        rate = rule.get("eurPerKwh")
        if is_finite_number(rate):
            return float(rate)

    default_rate = transfer_cfg.get("default")
    return float(default_rate) if is_finite_number(default_rate) else None


def compute_price_snapshot(
    spot_ex_vat: float,
    tariffs: list[dict[str, Any]],
    slot_epoch: int,
) -> dict[str, float | int | None]:
    """Compute VAT-inclusive spot and optional all-in price without double taxation."""
    tariff = active_tariff(tariffs, slot_epoch)
    vat_rate = (
        float(tariff["vatRate"])
        if tariff is not None and is_finite_number(tariff.get("vatRate"))
        else None
    )
    tax_ex_vat = (
        float(tariff["electricityTaxExVatEurPerKwh"])
        if tariff is not None and is_finite_number(tariff.get("electricityTaxExVatEurPerKwh"))
        else None
    )
    margin_ex_vat = (
        float(tariff["retailMarginExVatEurPerKwh"])
        if tariff is not None and is_finite_number(tariff.get("retailMarginExVatEurPerKwh"))
        else None
    )
    transfer_ex_vat = (
        resolve_transfer_ex_vat(tariff.get("transferExVatEurPerKwh"), slot_epoch)
        if tariff is not None
        else None
    )

    spot_incl_vat = spot_ex_vat * (1.0 + vat_rate) if vat_rate is not None else None
    all_known = (
        vat_rate is not None
        and tax_ex_vat is not None
        and margin_ex_vat is not None
        and transfer_ex_vat is not None
    )
    all_in = (
        (spot_ex_vat + margin_ex_vat + transfer_ex_vat + tax_ex_vat) * (1.0 + vat_rate)
        if all_known
        else None
    )
    return {
        "spot_ex_vat": spot_ex_vat,
        "spot_incl_vat": spot_incl_vat,
        "all_in": all_in,
        "tariff_configured": 1 if all_known else 0,
    }


def parse_spot_hinta_payload(data: Any) -> dict[int, float]:
    """Parse api.spot-hinta.fi/TodayAndDayForward?priceResolution=15 into {utc_epoch: eur_per_kwh_ex_vat}."""
    if not isinstance(data, list):
        raise ValueError("spot-hinta.fi payload is not a list")
    slots: dict[int, float] = {}
    for item in data:
        if not isinstance(item, dict):
            continue
        raw_dt = item.get("DateTime")
        raw_price = item.get("PriceNoTax")
        if not isinstance(raw_dt, str) or not is_finite_number(raw_price):
            continue
        epoch = parse_iso_utc_epoch(raw_dt)
        if epoch % INTERVAL_SECONDS != 0:
            continue
        slots[epoch] = float(raw_price)
    if not slots:
        raise ValueError("spot-hinta.fi returned no valid 15-minute slots")
    return slots


def parse_porssisahko_v2_payload(data: Any, tariffs: list[dict[str, Any]]) -> dict[int, float]:
    """Parse api.porssisahko.net/v2/latest-prices.json (snt/kWh incl. VAT) to EUR/kWh ex-VAT."""
    if not isinstance(data, dict) or not isinstance(data.get("prices"), list):
        raise ValueError("porssisahko.net v2 payload missing prices list")
    slots: dict[int, float] = {}
    for item in data["prices"]:
        if not isinstance(item, dict):
            continue
        raw_start = item.get("startDate")
        raw_end = item.get("endDate")
        raw_price = item.get("price")
        if (
            not isinstance(raw_start, str)
            or not isinstance(raw_end, str)
            or not is_finite_number(raw_price)
        ):
            continue
        start_epoch = parse_iso_utc_epoch(raw_start)
        end_epoch = parse_iso_utc_epoch(raw_end)
        duration = end_epoch - start_epoch
        if start_epoch % INTERVAL_SECONDS != 0 or not (898 <= duration <= 901):
            continue
        tariff = active_tariff(tariffs, start_epoch)
        if tariff is None or not is_finite_number(tariff.get("vatRate")):
            raise ValueError(f"No effective VAT rate for timestamp {start_epoch}")
        vat_rate = float(tariff["vatRate"])
        # Source price is Finnish VAT-inclusive cents/kWh; strip VAT once to get ex-VAT EUR/kWh.
        slots[start_epoch] = (float(raw_price) / 100.0) / (1.0 + vat_rate)
    if not slots:
        raise ValueError("porssisahko.net v2 returned no valid 15-minute slots")
    return slots


def escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def format_float(value: float) -> str:
    if value == 0.0:
        return "0"
    return f"{value:.10g}"


class EnergyState:
    def __init__(self, config: dict[str, Any], state_dir: Path | None = None) -> None:
        self.lock = threading.Lock()
        self.zone = str(config.get("zone", "FI"))
        self.tariffs = parse_tariffs(config.get("tariffs", []))
        self.plugs_cfg: list[dict[str, Any]] = list(config.get("plugs", []))
        self.topic_to_key: dict[str, tuple[str, str]] = {}
        self.plug_state: dict[tuple[str, str], dict[str, Any]] = {}
        for cfg in self.plugs_cfg:
            key = (str(cfg["host"]), str(cfg["plug"]))
            self.topic_to_key[str(cfg["topic"])] = key
            self.plug_state[key] = {
                "stale_seconds": int(cfg.get("staleSeconds", DEFAULT_STALE_SECONDS)),
                "power": None,
                "power_sample_ts": None,
                "energy": None,
                "energy_sample_ts": None,
                "last_sample_ts": None,
            }
        self.mqtt_connected = False
        self.slots: dict[int, float] = {}
        self.last_fetch_ts: float | None = None
        self.price_event = threading.Event()
        self.cache_path = state_dir / "spot-prices.json" if state_dir is not None else None
        if self.cache_path is not None:
            self._load_cache()

    def _load_cache(self) -> None:
        assert self.cache_path is not None
        if not self.cache_path.exists():
            return
        try:
            data = json.loads(self.cache_path.read_text(encoding="utf-8"))
            loaded = {
                int(k): float(v)
                for k, v in data.get("slots", {}).items()
                if is_finite_number(v)
            }
            last_fetch = data.get("last_fetch_ts")
            with self.lock:
                self.slots.update(loaded)
                if is_finite_number(last_fetch):
                    self.last_fetch_ts = float(last_fetch)
        except Exception as err:  # noqa: BLE001
            print(f"energy-metrics: ignoring unreadable cache {self.cache_path}: {err}", file=sys.stderr)

    def _save_cache_locked(self) -> None:
        if self.cache_path is None:
            return
        payload = {
            "last_fetch_ts": self.last_fetch_ts,
            "slots": {str(k): v for k, v in sorted(self.slots.items())},
        }
        tmp = self.cache_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload, separators=(",", ":")), encoding="utf-8")
        tmp.replace(self.cache_path)

    def disconnect(self) -> None:
        with self.lock:
            self.mqtt_connected = False
            for entry in self.plug_state.values():
                entry.update(power=None, energy=None, session=None)

    def receive(self, topic: str, payload: str) -> None:
        if topic == "zigbee2mqtt/bridge/state":
            self.disconnect()
            return
        key = self.topic_to_key.get(topic)
        if key is None:
            return
        # The first publication can replay state persisted before filtered_cache.
        with self.lock:
            entry = self.plug_state[key]
            if entry.get("session") is None:
                entry["session"] = time.time()
                return
        self.handle_mqtt_message(topic, payload)

    def handle_mqtt_message(self, topic: str, payload_text: str, now: float | None = None) -> bool:
        key = self.topic_to_key.get(topic)
        if key is None:
            return False
        try:
            data = json.loads(payload_text)
        except json.JSONDecodeError:
            return False
        if not isinstance(data, dict):
            return False

        power = data.get("power")
        energy = data.get("energy")
        valid_power = is_finite_number(power) and float(power) >= 0.0
        valid_energy = is_finite_number(energy) and float(energy) >= 0.0
        if not (valid_power or valid_energy):
            return False

        ts = time.time() if now is None else now
        with self.lock:
            entry = self.plug_state[key]
            if valid_power:
                entry["power"] = float(power)
                entry["power_sample_ts"] = ts
            if valid_energy:
                entry["energy"] = float(energy)
                entry["energy_sample_ts"] = ts
            entry["last_sample_ts"] = ts
            self.mqtt_connected = True
        return True

    def update_spot_slots(self, new_slots: dict[int, float], now: float | None = None) -> bool:
        ts = time.time() if now is None else now
        cutoff = slot_start_utc(ts) - CACHE_RETENTION_SECONDS
        with self.lock:
            merged = {k: v for k, v in self.slots.items() if k >= cutoff}
            merged.update({k: v for k, v in new_slots.items() if k >= cutoff})
            changed = merged != self.slots
            self.slots = merged
            self.last_fetch_ts = ts
            if changed:
                try:
                    self._save_cache_locked()
                except Exception as err:  # noqa: BLE001
                    print(f"energy-metrics: failed to write cache: {err}", file=sys.stderr)
            self.price_event.set()
            return changed

    def needs_spot_fetch(self, now: float | None = None) -> bool:
        ts = time.time() if now is None else now
        current_slot = slot_start_utc(ts)
        with self.lock:
            if current_slot not in self.slots:
                return True
            max_slot = max(self.slots)
            # Refresh if fewer than 12 hours of future prices remain.
            if max_slot - current_slot < 12 * 3600:
                return True
            # After 14:15 Helsinki time, Nord Pool day-ahead prices for tomorrow are published.
            local_now = datetime.fromtimestamp(ts, tz=timezone.utc).astimezone(HELSINKI)
            if (local_now.hour, local_now.minute) >= (14, 15):
                tomorrow_start = (
                    (local_now + timedelta(days=1))
                    .replace(hour=0, minute=0, second=0, microsecond=0)
                    .astimezone(timezone.utc)
                    .timestamp()
                )
                if max_slot < int(tomorrow_start):
                    return True
            if self.last_fetch_ts is None or (ts - self.last_fetch_ts) >= 6 * 3600:
                return True
            return False

    def price_payload(self, now: float | None = None) -> dict[str, Any]:
        """Build the current 15-minute price snapshot published to MQTT for Home Assistant."""
        ts = time.time() if now is None else now
        current_slot = slot_start_utc(ts)
        with self.lock:
            spot_ex_vat = self.slots.get(current_slot)
        if spot_ex_vat is None:
            tariff_probe = compute_price_snapshot(0.0, self.tariffs, current_slot)
            return {
                "zone": self.zone,
                "interval_start": None,
                "interval_seconds": INTERVAL_SECONDS,
                "tariff_configured": bool(tariff_probe["tariff_configured"]),
                "spot_ex_vat_eur_per_kwh": None,
                "spot_incl_vat_eur_per_kwh": None,
                "all_in_eur_per_kwh": None,
            }
        snap = compute_price_snapshot(spot_ex_vat, self.tariffs, current_slot)
        return {
            "zone": self.zone,
            "interval_start": datetime.fromtimestamp(current_slot, tz=timezone.utc).isoformat(),
            "interval_seconds": INTERVAL_SECONDS,
            "tariff_configured": bool(snap["tariff_configured"]),
            "spot_ex_vat_eur_per_kwh": round(float(snap["spot_ex_vat"]), 6),
            "spot_incl_vat_eur_per_kwh": (
                round(float(snap["spot_incl_vat"]), 6) if snap["spot_incl_vat"] is not None else None
            ),
            "all_in_eur_per_kwh": (
                round(float(snap["all_in"]), 6) if snap["all_in"] is not None else None
            ),
        }

    def render_metrics(self, now: float | None = None) -> str:
        ts = time.time() if now is None else now
        current_slot = slot_start_utc(ts)
        lines: list[str] = []

        with self.lock:
            mqtt_connected = self.mqtt_connected
            plug_snapshot = {k: dict(v) for k, v in self.plug_state.items()}
            spot_ex_vat = self.slots.get(current_slot)
            last_fetch_ts = self.last_fetch_ts

        # --- Plug metrics ---
        plug_up_lines: list[str] = []
        plug_ts_lines: list[str] = []
        plug_power_ts_lines: list[str] = []
        plug_energy_ts_lines: list[str] = []
        plug_power_lines: list[str] = []
        plug_energy_lines: list[str] = []
        for (host, plug), entry in sorted(plug_snapshot.items()):
            labels = f'host="{escape_label(host)}",plug="{escape_label(plug)}"'
            stale_seconds = entry["stale_seconds"]
            last_ts = entry["last_sample_ts"]
            power_ts = entry["power_sample_ts"]
            energy_ts = entry["energy_sample_ts"]
            power_fresh = (
                mqtt_connected
                and entry["power"] is not None
                and power_ts is not None
                and 0.0 <= (ts - power_ts) <= stale_seconds
            )
            energy_fresh = (
                mqtt_connected
                and entry["energy"] is not None
                and energy_ts is not None
                and 0.0 <= (ts - energy_ts) <= stale_seconds
            )
            plug_up_lines.append(
                f"energy_plug_up{{{labels}}} {1 if (power_fresh or energy_fresh) else 0}"
            )
            if entry.get("session") is not None:
                plug_ts_lines.append(
                    f"energy_plug_session_start_seconds{{{labels}}} {format_float(entry['session'])}"
                )
            if last_ts is not None:
                plug_ts_lines.append(
                    f"energy_plug_last_sample_timestamp_seconds{{{labels}}} {format_float(last_ts)}"
                )
            if power_ts is not None:
                plug_power_ts_lines.append(
                    f"energy_plug_power_timestamp_seconds{{{labels}}} {format_float(power_ts)}"
                )
            if energy_ts is not None:
                plug_energy_ts_lines.append(
                    f"energy_plug_energy_timestamp_seconds{{{labels}}} {format_float(energy_ts)}"
                )
            if power_fresh:
                plug_power_lines.append(
                    f"energy_plug_power_watts{{{labels}}} {format_float(entry['power'])}"
                )
            if energy_fresh:
                plug_energy_lines.append(
                    f"energy_plug_energy_kwh_total{{{labels}}} {format_float(entry['energy'])}"
                )

        if plug_up_lines:
            lines.extend(
                [
                    "# HELP energy_plug_up Whether recent MQTT readings from the smart plug are fresh (1) or stale/disconnected (0).",
                    "# TYPE energy_plug_up gauge",
                    *plug_up_lines,
                ]
            )
        if plug_ts_lines:
            lines.extend(
                [
                    "# HELP energy_plug_last_sample_timestamp_seconds UTC Unix timestamp of the most recent valid MQTT sample from the smart plug.",
                    "# TYPE energy_plug_last_sample_timestamp_seconds gauge",
                    *plug_ts_lines,
                ]
            )
        if plug_power_ts_lines:
            lines.extend(
                [
                    "# HELP energy_plug_power_timestamp_seconds UTC Unix timestamp of the most recent valid power reading from the smart plug.",
                    "# TYPE energy_plug_power_timestamp_seconds gauge",
                    *plug_power_ts_lines,
                ]
            )
        if plug_energy_ts_lines:
            lines.extend(
                [
                    "# HELP energy_plug_energy_timestamp_seconds UTC Unix timestamp of the most recent valid cumulative energy reading from the smart plug.",
                    "# TYPE energy_plug_energy_timestamp_seconds gauge",
                    *plug_energy_ts_lines,
                ]
            )
        if plug_power_lines:
            lines.extend(
                [
                    "# HELP energy_plug_power_watts Instantaneous whole-machine wall power draw reported by the smart plug in watts.",
                    "# TYPE energy_plug_power_watts gauge",
                    *plug_power_lines,
                ]
            )
        if plug_energy_lines:
            lines.extend(
                [
                    "# HELP energy_plug_energy_kwh_total Cumulative whole-machine wall energy reported by the smart plug in kilowatt-hours.",
                    "# TYPE energy_plug_energy_kwh_total counter",
                    *plug_energy_lines,
                ]
            )

        # --- Spot & tariff price metrics ---
        zlabel = f'zone="{escape_label(self.zone)}"'
        price_up = 1 if spot_ex_vat is not None else 0
        lines.extend(
            [
                "# HELP energy_price_up Whether an active 15-minute spot price slot covers the current time.",
                "# TYPE energy_price_up gauge",
                f"energy_price_up{{{zlabel}}} {price_up}",
                "# HELP energy_price_interval_seconds Settlement interval length in seconds.",
                "# TYPE energy_price_interval_seconds gauge",
                f"energy_price_interval_seconds{{{zlabel}}} {INTERVAL_SECONDS}",
            ]
        )

        if last_fetch_ts is not None:
            lines.extend(
                [
                    "# HELP energy_price_last_fetch_timestamp_seconds UTC Unix timestamp of the last successful upstream spot price fetch.",
                    "# TYPE energy_price_last_fetch_timestamp_seconds gauge",
                    f"energy_price_last_fetch_timestamp_seconds{{{zlabel}}} {format_float(last_fetch_ts)}",
                ]
            )

        if spot_ex_vat is not None:
            snap = compute_price_snapshot(spot_ex_vat, self.tariffs, current_slot)
            lines.extend(
                [
                    "# HELP energy_price_tariff_configured Whether all tariff components (VAT, tax, transfer, margin) are known for the active slot.",
                    "# TYPE energy_price_tariff_configured gauge",
                    f"energy_price_tariff_configured{{{zlabel}}} {snap['tariff_configured']}",
                    "# HELP energy_price_interval_start_timestamp_seconds UTC Unix timestamp for the start of the active 15-minute settlement interval.",
                    "# TYPE energy_price_interval_start_timestamp_seconds gauge",
                    f"energy_price_interval_start_timestamp_seconds{{{zlabel}}} {current_slot}",
                    "# HELP energy_price_spot_ex_vat_eur_per_kwh Active 15-minute spot electricity price excluding VAT in EUR/kWh (signed).",
                    "# TYPE energy_price_spot_ex_vat_eur_per_kwh gauge",
                    f"energy_price_spot_ex_vat_eur_per_kwh{{{zlabel}}} {format_float(float(snap['spot_ex_vat']))}",
                ]
            )
            if snap["spot_incl_vat"] is not None:
                lines.extend(
                    [
                        "# HELP energy_price_spot_incl_vat_eur_per_kwh Active 15-minute spot electricity price including effective VAT in EUR/kWh (signed).",
                        "# TYPE energy_price_spot_incl_vat_eur_per_kwh gauge",
                        f"energy_price_spot_incl_vat_eur_per_kwh{{{zlabel}}} {format_float(float(snap['spot_incl_vat']))}",
                    ]
                )
            if snap["all_in"] is not None:
                lines.extend(
                    [
                        "# HELP energy_price_all_in_eur_per_kwh Active 15-minute all-in electricity price (spot + margin + transfer + tax, VAT applied once) in EUR/kWh.",
                        "# TYPE energy_price_all_in_eur_per_kwh gauge",
                        f"energy_price_all_in_eur_per_kwh{{{zlabel}}} {format_float(float(snap['all_in']))}",
                    ]
                )
        else:
            tariff_probe = compute_price_snapshot(0.0, self.tariffs, current_slot)
            lines.extend(
                [
                    "# HELP energy_price_tariff_configured Whether all tariff components (VAT, tax, transfer, margin) are known for the active slot.",
                    "# TYPE energy_price_tariff_configured gauge",
                    f"energy_price_tariff_configured{{{zlabel}}} {tariff_probe['tariff_configured']}",
                ]
            )

        return "\n".join(lines) + "\n"


def fetch_json(url: str) -> Any:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "hestia-energy-metrics/1.0", "Accept": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
        return json.loads(resp.read().decode("utf-8"))


def fetch_spot_prices(tariffs: list[dict[str, Any]]) -> tuple[str, dict[int, float]]:
    errors: list[str] = []
    try:
        slots = parse_spot_hinta_payload(fetch_json(SPOT_HINTA_URL))
        # Hourly rows also fall on quarter boundaries. Require today's full
        # Helsinki day (92, 96 or 100 quarters) before trusting this source.
        today = datetime.fromtimestamp(time.time(), HELSINKI).replace(
            hour=0, minute=0, second=0, microsecond=0
        )
        end = int((today + timedelta(days=1)).timestamp())
        if any(at not in slots for at in range(int(today.timestamp()), end, INTERVAL_SECONDS)):
            raise ValueError("incomplete Finnish delivery day")
        return ("spot-hinta.fi", slots)
    except Exception as err:  # noqa: BLE001
        errors.append(f"spot-hinta.fi: {err}")

    try:
        slots = parse_porssisahko_v2_payload(fetch_json(PORSSISAHKO_URL), tariffs)
        return ("porssisahko.net", slots)
    except Exception as err:  # noqa: BLE001
        errors.append(f"porssisahko.net: {err}")

    raise RuntimeError("; ".join(errors))


def compute_price_publish(
    state: EnergyState,
    now: float,
    connect_gen: int,
    last_published: str | None,
    last_gen: int,
) -> tuple[str | None, int]:
    """Return (payload_to_publish_or_none, next_slot_utc_epoch) using a single timestamp."""
    payload = json.dumps(state.price_payload(now=now), separators=(",", ":"))
    next_slot = slot_start_utc(now) + INTERVAL_SECONDS
    if connect_gen != last_gen or payload != last_published:
        return (payload, next_slot)
    return (None, next_slot)


def mqtt_worker(state: EnergyState, config: dict[str, Any], stop_event: threading.Event) -> None:
    import paho.mqtt.client as mqtt

    price_topic = str(config.get("priceTopic", "hestia/energy/price"))
    status_topic = str(config.get("statusTopic", "hestia/energy/status"))
    conn_lock = threading.Lock()
    connected = False
    connect_gen = 0
    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2)
    client.will_set(status_topic, "offline", qos=1, retain=True)

    def subscribe(client, userdata, flags, reason, properties):
        nonlocal connected, connect_gen
        if not reason.is_failure:
            client.subscribe([(t, 0) for t in ["zigbee2mqtt/bridge/state", *state.topic_to_key]])
            client.publish(status_topic, "online", qos=1, retain=True)
            with conn_lock:
                connected = True
                connect_gen += 1
            state.price_event.set()

    def on_disconnect(*_args):
        nonlocal connected
        with conn_lock:
            connected = False
        state.disconnect()

    def receive(client, userdata, message):
        if not message.retain:
            state.receive(message.topic, message.payload.decode(errors="replace"))

    client.on_connect = subscribe
    client.on_disconnect = on_disconnect
    client.on_message = receive
    client.connect_async(config.get("mqttHost", "127.0.0.1"), int(config.get("mqttPort", 1883)))
    client.loop_start()

    last_published: str | None = None
    last_gen = 0
    try:
        while not stop_event.is_set():
            state.price_event.clear()
            now = time.time()
            with conn_lock:
                is_connected = connected
                gen = connect_gen
            if is_connected:
                payload, next_slot = compute_price_publish(
                    state, now, gen, last_published, last_gen
                )
                if payload is not None:
                    info = client.publish(price_topic, payload, qos=1, retain=True)
                    if info.rc == mqtt.MQTT_ERR_SUCCESS:
                        last_published = payload
                        last_gen = gen
            else:
                next_slot = slot_start_utc(now) + INTERVAL_SECONDS
                last_published = None
                last_gen = 0
            wait_seconds = max(0.0, min(next_slot - time.time() + 0.25, float(INTERVAL_SECONDS)))
            # Wake early on price fetch/reconnect or shutdown.
            deadline = time.monotonic() + wait_seconds
            while not stop_event.is_set() and not state.price_event.is_set():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                stop_event.wait(min(remaining, 1.0))
    finally:
        with conn_lock:
            is_connected = connected
        if is_connected:
            client.publish(status_topic, "offline", qos=1, retain=True).wait_for_publish(timeout=2)
        client.disconnect()
        client.loop_stop()


def price_worker(state: EnergyState, stop_event: threading.Event) -> None:
    backoff = 60
    while not stop_event.is_set():
        if state.needs_spot_fetch():
            try:
                source, slots = fetch_spot_prices(state.tariffs)
                state.update_spot_slots(slots)
                print(
                    f"energy-metrics: loaded {len(slots)} 15-min slots from {source}",
                    flush=True,
                )
                backoff = 60
            except Exception as err:  # noqa: BLE001
                print(f"energy-metrics: spot price fetch failed: {err}", file=sys.stderr, flush=True)
                stop_event.wait(backoff)
                backoff = min(backoff * 2, 900)
                continue
        stop_event.wait(300)


def make_handler(state: EnergyState) -> type[BaseHTTPRequestHandler]:
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:  # noqa: N802
            if self.path not in ("/metrics", "/"):
                self.send_response(404)
                self.end_headers()
                return
            body = state.render_metrics().encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            # Silence routine 15s Alloy scrape access logs.
            return

    return Handler


def main() -> int:
    config_path = Path(os.environ["ENERGY_METRICS_CONFIG"])
    config = json.loads(config_path.read_text(encoding="utf-8"))
    state_dir_env = os.environ.get("STATE_DIRECTORY")
    state_dir = Path(state_dir_env) if state_dir_env else None
    if state_dir is not None:
        state_dir.mkdir(parents=True, exist_ok=True)

    state = EnergyState(config, state_dir=state_dir)
    stop_event = threading.Event()

    threads = [
        threading.Thread(target=mqtt_worker, args=(state, config, stop_event), daemon=True),
        threading.Thread(target=price_worker, args=(state, stop_event), daemon=True),
    ]
    for thread in threads:
        thread.start()

    listen_host = str(config.get("listenHost", "127.0.0.1"))
    listen_port = int(config.get("listenPort", 9108))
    server = ThreadingHTTPServer((listen_host, listen_port), make_handler(state))

    def shutdown(_signum: int, _frame: Any) -> None:
        stop_event.set()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)

    try:
        server.serve_forever(poll_interval=0.5)
    finally:
        stop_event.set()
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
