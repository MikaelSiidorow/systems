"""Unit tests for energy-metrics.py (MQTT plug readings, FI 15-min pricing, VAT, DST)."""

from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from unittest.mock import patch
from datetime import datetime, timezone
from pathlib import Path

MODULE_PATH = Path(__file__).with_name("energy-metrics.py")
SPEC = importlib.util.spec_from_file_location("energy_metrics", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
em = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(em)


DEFAULT_TARIFFS = [
    {
        "effectiveFrom": "2024-09-01T00:00:00+03:00",
        "vatRate": 0.255,
        "electricityTaxExVatEurPerKwh": 0.02253,
        "transferExVatEurPerKwh": None,
        "retailMarginExVatEurPerKwh": None,
    },
    {
        "effectiveFrom": "2026-04-01T00:00:00+03:00",
        "vatRate": 0.255,
        "electricityTaxExVatEurPerKwh": 0.02325,
        "transferExVatEurPerKwh": None,
        "retailMarginExVatEurPerKwh": None,
    },
]


def parse_prom(text: str) -> dict[str, float]:
    out: dict[str, float] = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        name, raw_val = line.rsplit(" ", 1)
        out[name] = float(raw_val)
    return out


class EnergyMetricsTest(unittest.TestCase):
    def test_spot_hinta_ex_vat_and_negative_prices(self) -> None:
        payload = [
            {
                "DateTime": "2026-12-21T12:45:00+02:00",
                "PriceNoTax": 0.1063,
                "PriceWithTax": 0.13341,
            },
            {
                "DateTime": "2026-12-21T13:00:00+02:00",
                "PriceNoTax": -0.02,
                "PriceWithTax": -0.0251,
            },
        ]
        slots = em.parse_spot_hinta_payload(payload)
        t1 = int(datetime(2026, 12, 21, 10, 45, tzinfo=timezone.utc).timestamp())
        t2 = int(datetime(2026, 12, 21, 11, 0, tzinfo=timezone.utc).timestamp())
        self.assertAlmostEqual(slots[t1], 0.1063, places=6)
        self.assertAlmostEqual(slots[t2], -0.02, places=6)

        tariffs = em.parse_tariffs(DEFAULT_TARIFFS)
        neg_snap = em.compute_price_snapshot(slots[t2], tariffs, t2)
        self.assertAlmostEqual(neg_snap["spot_ex_vat"], -0.02, places=6)
        self.assertAlmostEqual(neg_snap["spot_incl_vat"], -0.0251, places=6)
        # Transfer and margin are unknown -> all_in must stay None.
        self.assertIsNone(neg_snap["all_in"])
        self.assertEqual(neg_snap["tariff_configured"], 0)

    def test_hourly_primary_falls_back_to_quarter_hour_prices(self) -> None:
        hour = [{"DateTime": f"2026-12-22T{h:02d}:00:00+02:00", "PriceNoTax": 0.1}
                for h in range(24)]
        fallback = {"prices": [{
            "startDate": "2026-12-22T12:15:00+02:00",
            "endDate": "2026-12-22T12:30:00+02:00",
            "price": 12.55,
        }]}
        now = em.parse_iso_utc_epoch("2026-12-22T12:15:00+02:00")
        with patch.object(em.time, "time", return_value=now), patch.object(
            em, "fetch_json", side_effect=[hour, fallback]
        ):
            source, slots = em.fetch_spot_prices(em.parse_tariffs(DEFAULT_TARIFFS))
        self.assertEqual(source, "porssisahko.net")
        self.assertAlmostEqual(slots[now], 0.1)

    def test_porssisahko_v2_strips_vat_once_without_double_taxation(self) -> None:
        tariffs = em.parse_tariffs(DEFAULT_TARIFFS)
        # 13.341 snt/kWh incl. 25.5% VAT == 0.1063027888... EUR/kWh ex-VAT.
        payload = {
            "prices": [
                {
                    "price": 13.341,
                    "startDate": "2026-12-21T10:45:00.000Z",
                    "endDate": "2026-12-21T10:59:59.999Z",
                },
                {
                    "price": -2.51,
                    "startDate": "2026-12-21T11:00:00.000Z",
                    "endDate": "2026-12-21T11:14:59.999Z",
                },
            ]
        }
        slots = em.parse_porssisahko_v2_payload(payload, tariffs)
        t1 = int(datetime(2026, 12, 21, 10, 45, tzinfo=timezone.utc).timestamp())
        t2 = int(datetime(2026, 12, 21, 11, 0, tzinfo=timezone.utc).timestamp())
        self.assertAlmostEqual(slots[t1], 0.13341 / 1.255, places=6)
        self.assertAlmostEqual(slots[t2], -0.02, places=6)

        # Re-applying VAT in compute_price_snapshot must return the original VAT-inclusive price,
        # NOT multiply by 1.255 a second time.
        snap = em.compute_price_snapshot(slots[t1], tariffs, t1)
        self.assertAlmostEqual(snap["spot_incl_vat"], 0.13341, places=6)

    def test_effective_dated_tax_and_all_in_tariff_calculation(self) -> None:
        tariffs = em.parse_tariffs(
            [
                {
                    "effectiveFrom": "2024-09-01T00:00:00+03:00",
                    "vatRate": 0.255,
                    "electricityTaxExVatEurPerKwh": 0.02253,
                    "transferExVatEurPerKwh": 0.03,
                    "retailMarginExVatEurPerKwh": 0.004,
                },
                {
                    "effectiveFrom": "2026-04-01T00:00:00+03:00",
                    "vatRate": 0.255,
                    "electricityTaxExVatEurPerKwh": 0.02325,
                    "transferExVatEurPerKwh": 0.032,
                    "retailMarginExVatEurPerKwh": 0.0045,
                },
            ]
        )
        before_hike = int(datetime(2026, 3, 31, 20, 45, tzinfo=timezone.utc).timestamp())
        after_hike = int(datetime(2026, 3, 31, 21, 0, tzinfo=timezone.utc).timestamp())  # 00:00+03:00

        s_before = em.compute_price_snapshot(0.10, tariffs, before_hike)
        s_after = em.compute_price_snapshot(0.10, tariffs, after_hike)
        self.assertEqual(s_before["tariff_configured"], 1)
        self.assertEqual(s_after["tariff_configured"], 1)
        self.assertAlmostEqual(s_before["all_in"], (0.10 + 0.004 + 0.03 + 0.02253) * 1.255, places=8)
        self.assertAlmostEqual(s_after["all_in"], (0.10 + 0.0045 + 0.032 + 0.02325) * 1.255, places=8)

        # Negative spot price with all-in tariff still applies VAT symmetrically once.
        s_neg = em.compute_price_snapshot(-0.08, tariffs, after_hike)
        expected_neg = (-0.08 + 0.0045 + 0.032 + 0.02325) * 1.255
        self.assertAlmostEqual(s_neg["all_in"], expected_neg, places=8)
        self.assertLess(s_neg["all_in"], 0.0)

    def test_dst_spring_forward_and_fall_back_distinct_utc_slots_and_tou(self) -> None:
        # 2026 Europe/Helsinki DST:
        #   Spring forward: 2026-03-29 03:00+02:00 -> 04:00+03:00 (00:45Z -> 01:00Z jumps 02:45+02 -> 04:00+03)
        #   Fall back:      2026-10-25 04:00+03:00 -> 03:00+02:00 (00:00Z is 03:00+03, 01:00Z is 03:00+02)
        payload = [
            # Fall-back repeated 03:00 local hour has two distinct offsets and distinct prices
            {"DateTime": "2026-10-25T03:00:00+03:00", "PriceNoTax": 0.05},
            {"DateTime": "2026-10-25T03:00:00+02:00", "PriceNoTax": 0.09},
            # Spring-forward transition across 02:45+02:00 -> 04:00+03:00
            {"DateTime": "2026-03-29T02:45:00+02:00", "PriceNoTax": 0.04},
            {"DateTime": "2026-03-29T04:00:00+03:00", "PriceNoTax": 0.06},
        ]
        slots = em.parse_spot_hinta_payload(payload)
        self.assertEqual(len(slots), 4)
        fb_first = int(datetime(2026, 10, 25, 0, 0, tzinfo=timezone.utc).timestamp())
        fb_second = int(datetime(2026, 10, 25, 1, 0, tzinfo=timezone.utc).timestamp())
        self.assertEqual(fb_second - fb_first, 3600)
        self.assertAlmostEqual(slots[fb_first], 0.05)
        self.assertAlmostEqual(slots[fb_second], 0.09)

        sf_before = int(datetime(2026, 3, 29, 0, 45, tzinfo=timezone.utc).timestamp())
        sf_after = int(datetime(2026, 3, 29, 1, 0, tzinfo=timezone.utc).timestamp())
        self.assertEqual(sf_after - sf_before, 900)
        self.assertAlmostEqual(slots[sf_before], 0.04)
        self.assertAlmostEqual(slots[sf_after], 0.06)

        # Time-of-use transfer rule using Europe/Helsinki local hours (day 07:00-22:00)
        tou_cfg = {
            "default": 0.02,
            "rules": [{"startHour": 7, "endHour": 22, "eurPerKwh": 0.04}],
        }
        # 06:45+03:00 (03:45Z) -> night rate 0.02; 07:00+03:00 (04:00Z) -> day rate 0.04
        night_epoch = int(datetime(2026, 3, 29, 3, 45, tzinfo=timezone.utc).timestamp())
        day_epoch = int(datetime(2026, 3, 29, 4, 0, tzinfo=timezone.utc).timestamp())
        self.assertAlmostEqual(em.resolve_transfer_ex_vat(tou_cfg, night_epoch), 0.02)
        self.assertAlmostEqual(em.resolve_transfer_ex_vat(tou_cfg, day_epoch), 0.04)

    def test_plug_freshness_staleness_and_unknown_tariff_rendering(self) -> None:
        cfg = {
            "zone": "FI",
            "plugs": [
                {
                    "host": "ares",
                    "plug": "pc_plug",
                    "topic": "zigbee2mqtt/pc_plug",
                    "staleSeconds": 300,
                }
            ],
            "tariffs": DEFAULT_TARIFFS,
        }
        with tempfile.TemporaryDirectory() as tmp:
            state = em.EnergyState(cfg, state_dir=Path(tmp))
            t0 = int(datetime(2026, 12, 21, 10, 45, tzinfo=timezone.utc).timestamp())
            state.update_spot_slots({t0: 0.1063}, now=t0 + 10)
            self.assertTrue(
                state.handle_mqtt_message(
                    "zigbee2mqtt/pc_plug",
                    json.dumps({"power": 77.43, "energy": 66.49, "state": "ON"}),
                    now=t0 + 15,
                )
            )

            fresh = parse_prom(state.render_metrics(now=t0 + 30))
            self.assertEqual(fresh['energy_plug_up{host="ares",plug="pc_plug"}'], 1.0)
            self.assertAlmostEqual(fresh['energy_plug_power_watts{host="ares",plug="pc_plug"}'], 77.43)
            self.assertAlmostEqual(fresh['energy_plug_energy_kwh_total{host="ares",plug="pc_plug"}'], 66.49)
            self.assertEqual(
                fresh['energy_plug_last_sample_timestamp_seconds{host="ares",plug="pc_plug"}'],
                float(t0 + 15),
            )
            self.assertEqual(
                fresh['energy_plug_power_timestamp_seconds{host="ares",plug="pc_plug"}'],
                float(t0 + 15),
            )
            self.assertEqual(
                fresh['energy_plug_energy_timestamp_seconds{host="ares",plug="pc_plug"}'],
                float(t0 + 15),
            )
            self.assertEqual(fresh['energy_price_up{zone="FI"}'], 1.0)
            self.assertEqual(fresh['energy_price_tariff_configured{zone="FI"}'], 0.0)
            self.assertEqual(fresh['energy_price_interval_start_timestamp_seconds{zone="FI"}'], float(t0))
            self.assertAlmostEqual(fresh['energy_price_spot_ex_vat_eur_per_kwh{zone="FI"}'], 0.1063)
            self.assertAlmostEqual(
                fresh['energy_price_spot_incl_vat_eur_per_kwh{zone="FI"}'],
                0.1063 * 1.255,
                places=6,
            )
            self.assertNotIn('energy_price_all_in_eur_per_kwh{zone="FI"}', fresh)

            # After 301s with no plug updates: plug metrics omitted, last_sample persists, up=0.
            stale = parse_prom(state.render_metrics(now=t0 + 316))
            self.assertEqual(stale['energy_plug_up{host="ares",plug="pc_plug"}'], 0.0)
            self.assertNotIn('energy_plug_power_watts{host="ares",plug="pc_plug"}', stale)
            self.assertNotIn('energy_plug_energy_kwh_total{host="ares",plug="pc_plug"}', stale)
            self.assertEqual(
                stale['energy_plug_last_sample_timestamp_seconds{host="ares",plug="pc_plug"}'],
                float(t0 + 15),
            )
            self.assertEqual(
                stale['energy_plug_power_timestamp_seconds{host="ares",plug="pc_plug"}'],
                float(t0 + 15),
            )
            self.assertEqual(
                stale['energy_plug_energy_timestamp_seconds{host="ares",plug="pc_plug"}'],
                float(t0 + 15),
            )

            # Cache reload preserves spot slots across restart.
            reloaded = em.EnergyState(cfg, state_dir=Path(tmp))
            after_restart = parse_prom(reloaded.render_metrics(now=t0 + 60))
            self.assertEqual(after_restart['energy_price_up{zone="FI"}'], 1.0)
            self.assertAlmostEqual(
                after_restart['energy_price_spot_ex_vat_eur_per_kwh{zone="FI"}'],
                0.1063,
            )

            # Outside any known 15-min slot: price_up=0 and price gauges omitted.
            missing_slot = parse_prom(reloaded.render_metrics(now=t0 + 1800))
            self.assertEqual(missing_slot['energy_price_up{zone="FI"}'], 0.0)
            self.assertNotIn('energy_price_spot_ex_vat_eur_per_kwh{zone="FI"}', missing_slot)
            self.assertNotIn('energy_price_interval_start_timestamp_seconds{zone="FI"}', missing_slot)

    def test_partial_mqtt_payloads_expire_power_and_energy_independently(self) -> None:
        cfg = {
            "zone": "FI",
            "plugs": [
                {
                    "host": "ares",
                    "plug": "pc_plug",
                    "topic": "zigbee2mqtt/pc_plug",
                    "staleSeconds": 300,
                }
            ],
            "tariffs": DEFAULT_TARIFFS,
        }
        state = em.EnergyState(cfg)
        t0 = 1797849900
        topic = "zigbee2mqtt/pc_plug"
        state.receive(topic, '{"power":40,"energy":66}')
        self.assertNotIn("energy_plug_energy_kwh_total{", state.render_metrics())
        state.receive(topic, '{"energy":67}')
        self.assertIn("energy_plug_energy_kwh_total{", state.render_metrics())
        state.disconnect()
        state.receive(topic, '{"energy":67,"power":45}')
        state.receive(topic, '{"power":46}')
        self.assertNotIn("energy_plug_energy_kwh_total{", state.render_metrics())
        self.assertIn("energy_plug_power_watts{", state.render_metrics())
        state.receive("zigbee2mqtt/bridge/state", '{"state":"offline"}')
        self.assertNotIn("energy_plug_power_watts{", state.render_metrics())
        state = em.EnergyState(cfg)
        # Initial combined payload sets both timestamps to t0.
        self.assertTrue(
            state.handle_mqtt_message(
                "zigbee2mqtt/pc_plug",
                json.dumps({"power": 80.0, "energy": 66.50}),
                now=t0,
            )
        )

        # At t0 + 250, power-only message arrives: power_ts advances, energy_ts stays at t0.
        self.assertTrue(
            state.handle_mqtt_message(
                "zigbee2mqtt/pc_plug",
                json.dumps({"power": 95.5}),
                now=t0 + 250,
            )
        )
        # At t0 + 310, energy (from t0) is >300s old and must expire, while power (from t0+250) stays live.
        after_power_only = parse_prom(state.render_metrics(now=t0 + 310))
        self.assertEqual(after_power_only['energy_plug_up{host="ares",plug="pc_plug"}'], 1.0)
        self.assertAlmostEqual(after_power_only['energy_plug_power_watts{host="ares",plug="pc_plug"}'], 95.5)
        self.assertNotIn('energy_plug_energy_kwh_total{host="ares",plug="pc_plug"}', after_power_only)
        self.assertEqual(
            after_power_only['energy_plug_power_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0 + 250),
        )
        self.assertEqual(
            after_power_only['energy_plug_energy_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0),
        )
        self.assertEqual(
            after_power_only['energy_plug_last_sample_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0 + 250),
        )

        # At t0 + 500, energy-only message arrives: energy_ts advances, power_ts stays at t0+250.
        self.assertTrue(
            state.handle_mqtt_message(
                "zigbee2mqtt/pc_plug",
                json.dumps({"energy": 66.55}),
                now=t0 + 500,
            )
        )
        # At t0 + 560, power (from t0+250) is >300s old and must expire, while energy (from t0+500) stays live.
        after_energy_only = parse_prom(state.render_metrics(now=t0 + 560))
        self.assertEqual(after_energy_only['energy_plug_up{host="ares",plug="pc_plug"}'], 1.0)
        self.assertAlmostEqual(after_energy_only['energy_plug_energy_kwh_total{host="ares",plug="pc_plug"}'], 66.55)
        self.assertNotIn('energy_plug_power_watts{host="ares",plug="pc_plug"}', after_energy_only)
        self.assertEqual(
            after_energy_only['energy_plug_power_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0 + 250),
        )
        self.assertEqual(
            after_energy_only['energy_plug_energy_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0 + 500),
        )

        # At t0 + 810, both fields are >300s old: up=0, both value series omitted, timestamps persist.
        both_stale = parse_prom(state.render_metrics(now=t0 + 810))
        self.assertEqual(both_stale['energy_plug_up{host="ares",plug="pc_plug"}'], 0.0)
        self.assertNotIn('energy_plug_power_watts{host="ares",plug="pc_plug"}', both_stale)
        self.assertNotIn('energy_plug_energy_kwh_total{host="ares",plug="pc_plug"}', both_stale)
        self.assertEqual(
            both_stale['energy_plug_power_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0 + 250),
        )
        self.assertEqual(
            both_stale['energy_plug_energy_timestamp_seconds{host="ares",plug="pc_plug"}'],
            float(t0 + 500),
        )

    def test_price_payload_for_home_assistant_mqtt(self) -> None:
        configured_tariffs = [
            {
                "effectiveFrom": "2026-10-01T00:00:00+03:00",
                "vatRate": 0.255,
                "electricityTaxExVatEurPerKwh": 0.02325,
                "transferExVatEurPerKwh": 0.0277 / 1.255,
                "retailMarginExVatEurPerKwh": 0.0059 / 1.255,
            }
        ]
        state = em.EnergyState({"zone": "FI", "plugs": [], "tariffs": configured_tariffs})
        t0 = int(datetime(2026, 12, 23, 9, 15, tzinfo=timezone.utc).timestamp())

        # Missing slot yields null prices so HA marks sensors unavailable.
        missing = state.price_payload(now=t0 + 10)
        self.assertIsNone(missing["interval_start"])
        self.assertIsNone(missing["spot_incl_vat_eur_per_kwh"])
        self.assertIsNone(missing["all_in_eur_per_kwh"])
        self.assertTrue(missing["tariff_configured"])

        # Populated slot exposes exact rounded EUR/kWh incl. VAT and all-in price.
        state.update_spot_slots({t0: 0.10}, now=t0 + 10)
        present = state.price_payload(now=t0 + 20)
        self.assertEqual(present["interval_start"], "2026-12-23T09:15:00+00:00")
        self.assertAlmostEqual(present["spot_ex_vat_eur_per_kwh"], 0.10, places=6)
        self.assertAlmostEqual(present["spot_incl_vat_eur_per_kwh"], 0.1255, places=6)
        self.assertAlmostEqual(present["all_in_eur_per_kwh"], 0.188279, places=6)
        self.assertTrue(present["tariff_configured"])

        # Unconfigured tariff leaves all_in null while keeping spot_incl_vat populated.
        unconfigured = em.EnergyState({"zone": "FI", "plugs": [], "tariffs": DEFAULT_TARIFFS})
        unconfigured.update_spot_slots({t0: -0.02}, now=t0 + 10)
        partial = unconfigured.price_payload(now=t0 + 20)
        self.assertAlmostEqual(partial["spot_incl_vat_eur_per_kwh"], -0.0251, places=6)
        self.assertIsNone(partial["all_in_eur_per_kwh"])
        self.assertFalse(partial["tariff_configured"])

    def test_price_publish_republishes_on_reconnect_and_never_skips_slot_boundary(self) -> None:
        state = em.EnergyState({"zone": "FI", "plugs": [], "tariffs": DEFAULT_TARIFFS})
        t0 = int(datetime(2026, 12, 23, 9, 0, tzinfo=timezone.utc).timestamp())
        t1 = t0 + em.INTERVAL_SECONDS
        state.update_spot_slots({t0: 0.05, t1: 0.12}, now=t0 + 1)

        # First connection publishes current slot.
        p1, next1 = em.compute_price_publish(state, t0 + 10, connect_gen=1, last_published=None, last_gen=0)
        self.assertIsNotNone(p1)
        self.assertEqual(next1, t1)

        # Same connection and unchanged slot does not republish.
        p_dup, _ = em.compute_price_publish(state, t0 + 20, connect_gen=1, last_published=p1, last_gen=1)
        self.assertIsNone(p_dup)

        # Fast reconnect (connect_gen increments without observing disconnect) MUST republish
        # the unchanged slot so a restarted broker regains its retained price message.
        p_reconn, _ = em.compute_price_publish(state, t0 + 30, connect_gen=2, last_published=p1, last_gen=1)
        self.assertEqual(p_reconn, p1)

        # Sampling 1 ms before the t1 boundary schedules next_slot == t1 (not t1 + 900),
        # even if wall clock crosses t1 while publishing.
        p_edge, next_edge = em.compute_price_publish(
            state, t1 - 0.001, connect_gen=2, last_published=None, last_gen=1
        )
        self.assertIsNotNone(p_edge)
        self.assertEqual(json.loads(p_edge)["interval_start"], "2026-12-23T09:00:00+00:00")
        self.assertEqual(next_edge, t1)
        # Immediately after crossing t1, the populated next slot is published.
        p_next, next_after = em.compute_price_publish(
            state, t1 + 0.001, connect_gen=2, last_published=p_edge, last_gen=2
        )
        self.assertIsNotNone(p_next)
        self.assertEqual(json.loads(p_next)["interval_start"], "2026-12-23T09:15:00+00:00")
        self.assertEqual(next_after, t1 + em.INTERVAL_SECONDS)

    def test_ignores_nan_and_negative_plug_readings(self) -> None:
        cfg = {
            "zone": "FI",
            "plugs": [{"host": "ares", "plug": "pc_plug", "topic": "zigbee2mqtt/pc_plug"}],
            "tariffs": DEFAULT_TARIFFS,
        }
        state = em.EnergyState(cfg)
        self.assertFalse(state.handle_mqtt_message("zigbee2mqtt/pc_plug", '{"power": -5, "energy": -1}', now=1000))
        self.assertFalse(state.handle_mqtt_message("zigbee2mqtt/pc_plug", "not json", now=1000))
        self.assertFalse(state.handle_mqtt_message("zigbee2mqtt/other", '{"power": 10}', now=1000))
        self.assertFalse(state.handle_mqtt_message("zigbee2mqtt/pc_plug", '{"power": NaN}', now=1000))


if __name__ == "__main__":
    unittest.main()
