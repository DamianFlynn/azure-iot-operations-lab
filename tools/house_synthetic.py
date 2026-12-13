#!/usr/bin/env python3
"""Write a SYNTHETIC day of a house's MQTT traffic, in the layout scripts/house-replay.sh expects (stdlib only).

Nothing here comes from a real house. The topics, the keys and the kinds of device are the ones this repository documents
(docs/house.md); every address is invented and every value is drawn from the simple models below. Same seed, same files.

  house_synthetic.py <dir>                  a day, 74 devices, about 80,000 messages
  house_synthetic.py <dir> --hours 2        a short one
  house_synthetic.py <dir> --seed 7         another house

  <dir>/zigbee2mqtt/replay-24h.jsonl.gz     device state, availability (a snapshot at t = 0, retained), bridge events
  <dir>/zigbee2mqtt/bridge-{state,info,devices,groups}.json   the bridge's retained documents
  <dir>/cbus/replay-24h.jsonl               C-Bus group state and level (an hourly poll re-sends all), attributes, trigger events
  <dir>/observed-commands.jsonl.gz          commands a home automation sends, most of them repeats. For
                                            house_traffic_stats.py --commands only: the replay never plays commands

Line format: {"t": <seconds from the start>, "topic", "payload", "qos", "retain"}. t = 0 is 21:00, as in tools/rules_day.py.

The house: 20 climate sensors, 22 lights, 6 metering plugs, 25 radiator valves, one light-level sensor (docs/automations.md),
40 C-Bus groups. On purpose: temperature-humidity-20 and thermostat-trv-25 are offline all day; light-22 drops off at 11:00
and is announced again at 11:40; the room of temperature-humidity-09 crosses both thresholds of rules/house-rules.json twice.
"""
import argparse
import collections
import datetime
import gzip
import io
import json
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from rules_day import lux  # noqa: E402  the same synthetic December day as the automations bench

START = datetime.datetime(2026, 1, 1, 21, 0, tzinfo=datetime.timezone.utc)
VENDOR = "Example"
OFFLINE = {"temperature-humidity-20", "thermostat-trv-25"}
DROPOUT = ("light-22", 14 * 3600, 14 * 3600 + 2400)  # 11:00 to 11:40


def hour(t):
    return (21 + t / 3600) % 24


def between(h, a, b):
    """Is hour h in [a, b)? The span may pass midnight."""
    return a <= h < b if a <= b else h >= a or h < b


def num(prop, unit="", lo=None, hi=None, access=1):
    e = {"type": "numeric", "name": prop, "property": prop, "access": access}
    if unit:
        e["unit"] = unit
    if lo is not None:
        e.update({"value_min": lo, "value_max": hi})
    return e


def binary(prop, on, off, access=1):
    return {"type": "binary", "name": prop, "property": prop, "access": access, "value_on": on, "value_off": off}


def enum(prop, values, access=7):
    return {"type": "enum", "name": prop, "property": prop, "access": access, "values": values}


LQI = num("linkquality", "lqi", 0, 255)
BATTERY = num("battery", "%", 0, 100, 5)
LAMP = [binary("state", "ON", "OFF", 7), num("brightness", "", 0, 254, 7)]
CT = num("color_temp", "mired", 150, 500, 7)
TRV = [num("local_temperature", "°C", access=5), num("occupied_heating_setpoint", "°C", 5, 35, 7),
       enum("system_mode", ["off", "heat", "auto"])]
# What each invented model DECLARES (Zigbee2MQTT's `exposes`). What it sends differs, as with real devices: docs/house.md.
MODELS = {
    "TH-A": ("Temperature and humidity sensor", [num("temperature", "°C", access=5), num("humidity", "%", access=5), BATTERY,
             num("temperature_calibration", access=7), num("humidity_calibration", access=7), LQI]),
    "TH-B": ("Temperature and humidity sensor", [num("temperature", "°C", access=5), num("humidity", "%", access=5), BATTERY,
             num("temperature_calibration", access=7), num("humidity_calibration", access=7), num("voltage", "mV"),
             enum("temperature_units", ["celsius", "fahrenheit"]), LQI]),
    "LAMP-D": ("Dimmable lamp", [{"type": "light", "features": LAMP}, enum("effect", ["blink", "stop"]), LQI]),
    "LAMP-W": ("Tunable white lamp", [{"type": "light", "features": LAMP + [CT]}, enum("effect", ["blink", "stop"]),
               enum("power_on_behavior", ["off", "on", "previous"]), LQI]),
    "LAMP-C": ("Colour lamp", [{"type": "light", "features": LAMP + [CT, num("color_hue", access=7), num("color_saturation", access=7)]},
               enum("effect", ["blink", "stop"]), LQI]),
    "PLUG-M": ("Plug with metering", [{"type": "switch", "features": [binary("state", "ON", "OFF", 7)]}, num("power", "W"),
               num("current", "A"), num("voltage", "V"), num("energy_today", "kWh"), num("energy_yesterday", "kWh"),
               num("total_energy", "kWh"), num("overload_power", "W", 0, 3680, 7), binary("network_indicator", True, False, 7), LQI]),
    "TRV-A": ("Radiator valve", [{"type": "climate", "features": TRV + [enum("running_state", ["idle", "heat"], 5)]},
              num("external_temperature_input", "°C", access=7), num("heating_valve_position", "%", 0, 100), BATTERY, LQI]),
    "TRV-B": ("Radiator valve", [{"type": "climate", "features": TRV + [enum("running_state", ["idle", "heat"], 5)]},
              num("external_temperature_input", "°C", access=7), num("away_preset_temperature", "°C", 5, 35, 7),
              binary("smart_temperature_control", True, False, 7), BATTERY, LQI]),
    "TRV-C": ("Radiator valve", [{"type": "climate", "features": TRV}, num("away_preset_temperature", "°C", 5, 35, 7),
              enum("smart_temperature_control", ["on", "off"]), BATTERY, LQI]),
    "LUX-A": ("Light-level sensor", [num("illuminance", "lx"), BATTERY, LQI]),
}


class House:
    def __init__(self, seed, seconds):
        self.seed, self.end = seed, seconds
        self.zigbee, self.cbus, self.commands = [], [], []
        self.devices = []
        # (name prefix, how many, first address, models in turn). Addresses are small numbers: no maker has that prefix.
        for prefix, count, base, models in (("plug-power", 6, 0xA00, ["PLUG-M"]), ("temperature-humidity", 20, 0xB00, ["TH-A", "TH-A", "TH-B"]),
                                            ("thermostat-trv", 25, 0xC00, ["TRV-A", "TRV-B", "TRV-C"]),
                                            ("light", 22, 0xD00, ["LAMP-W", "LAMP-D", "LAMP-C", "LAMP-W"]), ("light-level", 1, 0xE0, ["LUX-A"])):
            for i in range(1, count + 1):
                self.devices.append({"name": f"{prefix}-{i:02d}", "ieee": f"0x{base + i:016x}", "nwk": base + i, "model": models[(i - 1) % len(models)],
                                     "mains": prefix in ("plug-power", "light")})
        self.by_name = {d["name"]: d for d in self.devices}

    def rng(self, name):
        """One independent stream per device, so adding a device changes nothing for the others."""
        return random.Random(f"{self.seed}/{name}")

    def add(self, stream, t, topic, payload, qos=0, retain=False):
        if 0 <= t < self.end:
            body = payload if isinstance(payload, str) else json.dumps(payload, separators=(",", ":"), ensure_ascii=False)
            stream.append({"t": round(t, 3), "topic": topic, "payload": body, "qos": qos, "retain": retain})

    def report(self, t, name, doc, rng):
        """A device's state, in Zigbee2MQTT's envelope: link quality, last_seen, the device block, the firmware block."""
        if name in OFFLINE or (name == DROPOUT[0] and DROPOUT[1] <= t < DROPOUT[2]):
            return
        d = self.by_name[name]
        seen = (START + datetime.timedelta(seconds=round(t, 3))).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        self.add(self.zigbee, t, f"zigbee2mqtt/{name}", {
            **doc, "linkquality": int(60 + d["nwk"] * 37 % 120 + 12 * rng.random()), "last_seen": seen,
            "device": {"applicationVersion": 1, "friendlyName": name, "ieeeAddr": d["ieee"], "manufacturerName": VENDOR, "model": d["model"],
                       "networkAddress": d["nwk"], "powerSource": "Mains (single phase)" if d["mains"] else "Battery",
                       "type": "Router" if d["mains"] else "EndDevice", "zclVersion": 3},
            "update": {"installed_version": 1, "latest_version": 1, "state": "idle"}})

    # ---------- rooms: one temperature curve per room, for its climate sensor and its valves ----------
    def rooms(self):
        """Heated to a set point by day, cooling towards a cold night outside: one value a minute."""
        self.room = {}
        for i in range(1, 21):
            rng = self.rng(f"room-{i:02d}")
            day, night = 19.5 + 0.5 * int(4 * rng.random()), 16 + 0.5 * int(3 * rng.random())
            up, down = 5.5 + 1.5 * rng.random(), 21.5 + 1.5 * rng.random()
            hold_hours, temp = 38 + 20 * rng.random(), day - 0.4 * rng.random()
            away = None
            if i == 9:  # a room that loses heat fast and is empty at night and during the working day: rule 2 has something to do
                day, night, up, down, hold_hours, temp, away = 20.0, 15.0, 6.5, 22.0, 19.0, 19.8, (9.0, 15.5)
            curve, heating = [], False
            for minute in range(1441):
                h = hour(minute * 60)
                want = day if between(h, up, down) and not (away and between(h, *away)) else night
                heating = temp < want - 0.2 or (heating and temp < want + 0.2)
                outside = 5 + 3 * math.sin(2 * math.pi * (h - 9) / 24)
                temp += (2.4 if heating else 0) / 60 - (temp - outside) / (hold_hours * 60)
                curve.append((temp, want, heating))
            self.room[i] = curve

    def at(self, room, t):
        return self.room[room][int(t // 60)]

    def climate(self):
        for i in range(1, 21):
            name = f"temperature-humidity-{i:02d}"
            rng, model = self.rng(name), self.by_name[f"temperature-humidity-{i:02d}"]["model"]
            base, t = 48 + 10 * rng.random(), 600 * rng.random()
            doc = {"temperature": round(self.at(i, 0)[0], 1), "humidity": round(base), "battery": 100 - int(30 * rng.random()),
                   "temperature_calibration": 0, "humidity_calibration": 0}
            while t < self.end:
                # It wakes up and sends temperature and humidity as two reports, so every message repeats one of them.
                doc["temperature"] = round(self.at(i, t)[0] + 0.05 * (rng.random() - 0.5), 1)
                extra = {"voltage": 2900 + int(100 * rng.random()), "temperature_units": "celsius"} if model == "TH-B" and rng.random() < 0.15 else {}
                self.report(t, name, {**doc, **extra}, rng)
                doc["humidity"] = round(base + 4 * math.sin(2 * math.pi * (hour(t) - 6) / 24) + 0.2 * rng.random())
                self.report(t + 1 + rng.random(), name, doc, rng)
                t += 900 + 600 * rng.random()

    def valves(self):
        for i in range(1, 26):
            name, room = f"thermostat-trv-{i:02d}", (i - 1) % 20 + 1
            rng, model = self.rng(name), self.by_name[f"thermostat-trv-{i:02d}"]["model"]
            battery, t, external, sent = 100 - int(40 * rng.random()), 240 * rng.random(), None, 0.0
            while t < self.end:
                temp, want, heating = self.at(room, t)
                if external is None or t - sent > 900:  # the home automation writes the room sensor's value every 15 minutes
                    external, sent = round(temp * 5) / 5, t
                doc = {"local_temperature": round((temp + 0.4) * 2) / 2, "occupied_heating_setpoint": want, "system_mode": "heat", "battery": battery}
                if model != "TRV-C":
                    doc.update({"running_state": "heat" if heating else "idle", "external_temperature_input": external})
                if model == "TRV-A":
                    doc.update({"heating_valve_position": max(0, min(100, 20 * round(5 * (want + 0.4 - temp)))) if heating else 0,
                                "internal_heating_setpoint": want})  # sent, not declared
                if model == "TRV-B":
                    doc.update({"away_preset_temperature": 16, "smart_temperature_control": False})
                if model == "TRV-C":
                    doc.update({"away_preset_temperature": "16", "smart_temperature_control": "off"})  # declared a number, sent as text
                self.report(t, name, doc, rng)
                t += 190 + 60 * rng.random()
            for t in range(60, self.end, 300):
                self.add(self.commands, t + i, f"zigbee2mqtt/{name}/set/external_temperature_input", str(round(self.at(room, t // 900 * 900)[0] * 5) / 5))

    def lights(self):
        for i in range(1, 23):
            name = f"light-{i:02d}"
            rng, model = self.rng(name), self.by_name[f"light-{i:02d}"]["model"]
            evening = (15.8 + 4 * rng.random(), (21.5 + 3 * rng.random()) % 24)
            morning = (6.3 + rng.random(), 7.5 + rng.random()) if rng.random() < 0.6 else None
            full, t = 140 + int(110 * rng.random()), 130 * rng.random()

            def state(t):
                h = hour(t)
                on = between(h, *evening) or bool(morning and between(h, *morning))
                step = int(h * 4) / 4  # in the evening the automation dims and warms the lamp every quarter of an hour
                late = min(1, max(0, (step - 18) / 5)) if step >= 18 else (1 if step < 5 else 0)
                doc = {"state": "ON" if on else "OFF", "brightness": round(full * (1 - 0.6 * late)) if on else full}
                if model != "LAMP-D":
                    doc.update({"color_temp": round(300 + 120 * late) if on else 300, "color_mode": "color_temp"})  # color_mode: not declared
                return doc

            while t < self.end:
                self.report(t, name, {**state(t), **({"vendor_raw": "00ff"} if model == "LAMP-C" else {})}, rng)  # vendor_raw: not declared
                t += 110 + 40 * rng.random()
            before = None
            for t in range(i, self.end, 300):
                doc = state(t)
                if doc["state"] == "ON" or before == "ON":
                    self.add(self.commands, t, f"zigbee2mqtt/{name}/set", {k: doc[k] for k in ("state", "brightness") if doc["state"] == "ON" or k == "state"})
                before = doc["state"]

    def plugs(self):
        """Every plug reports every 10 s, on or off: the volume question of step 3."""
        loads = [lambda h, t: 85 if t % 2700 < 1000 else 2,              # a fridge: the compressor runs a third of the time
                 lambda h, t: 60 if between(h, 8.5, 12.5) or between(h, 13.2, 17) else 1,       # a desk
                 lambda h, t: 110 if between(h, 19, 23) else 0.5,       # a television, then standby
                 lambda h, t: (2000 if t % 3600 < 900 else 150) if between(h, 10, 12) else 0,   # a washing machine, one run
                 lambda h, t: 0, lambda h, t: 0]                        # nothing plugged in, and still reporting
        for i, load in enumerate(loads, 1):
            name = f"plug-power-{i:02d}"
            rng = self.rng(name)
            today, total, t, yesterday, midnight = 0.3 * rng.random(), 20 + 200 * rng.random(), 10 * rng.random(), 0.5, 3 * 3600
            if i >= 5:
                today = yesterday = 0.0
            while t < self.end:
                power = load(hour(t), t)
                power = round(power * (0.98 + 0.04 * rng.random()), 1)
                volts = round(231 + 3 * math.sin(2 * math.pi * (hour(t) - 3) / 12) + 0.8 * (rng.random() - 0.5), 1)
                if midnight is not None and t >= midnight:
                    yesterday, today, midnight = today, 0.0, None
                today += power * 10 / 3.6e6
                total += power * 10 / 3.6e6
                amps = round(power / volts, 2)
                self.report(t, name, {"state": "OFF" if i == 6 else "ON", "power": power, "current": amps, "voltage": volts,
                                      "energy_today": round(today, 2), "energy_yesterday": round(yesterday, 2), "total_energy": round(total, 2),
                                      "overload_power": 3680, "network_indicator": True,
                                      "ac_current_current_value": amps}, rng)  # the last one: sent, not declared
                t += 10 + 0.02 * (rng.random() - 0.5)

    def light_level(self):
        rng = self.rng("light-level-01")
        for t in range(0, self.end, 300):
            self.report(t + 2, "light-level-01", {"illuminance": lux(hour(t)), "battery": 100}, rng)

    def availability(self):
        for d in self.devices:
            self.add(self.zigbee, 0, f"zigbee2mqtt/{d['name']}/availability", {"state": "offline" if d["name"] in OFFLINE else "online"}, 1, True)
        name, gone, back = DROPOUT
        self.add(self.zigbee, gone, f"zigbee2mqtt/{name}/availability", {"state": "offline"}, 1, True)
        self.add(self.zigbee, back, "zigbee2mqtt/bridge/event",
                 {"type": "device_announce", "data": {"friendly_name": name, "ieee_address": self.by_name[name]["ieee"]}})
        self.add(self.zigbee, back + 1, f"zigbee2mqtt/{name}/availability", {"state": "online"}, 1, True)

    def cbus_groups(self):
        rng = self.rng("cbus")
        groups = {}
        for i in range(1, 41):
            dimmer = i <= 30
            base = f"cbus/light/cbus2-mqtt/cbus_254_56_{i}"
            groups[i] = {"base": base, "dimmer": dimmer, "level": 0, "full": 10 * (4 + int(6 * rng.random())) if dimmer else 100}
            self.add(self.cbus, 0, f"{base}/attributes", {"unit_type": "dimmer" if dimmer else "relay", "unit_model": "DIM-X" if dimmer else "REL-X"}, 0, True)
        changes = []  # (t, group, button or None)
        for i in groups:
            for _ in range(2 + int(3 * rng.random())):  # on in the evening or the morning, off some time later
                start = 3600 * ((7 - 21) % 24 + 2 * rng.random() if rng.random() < 0.3 else (17 - 21) % 24 + 4 * rng.random())
                changes += [(start, i, None), (start + 600 + 5400 * rng.random(), i, None)]
        changes += [(3600 * 24 * rng.random(), 1 + int(40 * rng.random()), 1 + int(4 * rng.random())) for _ in range(16)]  # a wall switch
        todo = [(t, "change", i, button) for t, i, button in changes] + [(h * 3600 + 5, "poll", 0, None) for h in range(25)]
        for t, what, i, button in sorted(todo, key=lambda c: (c[0], c[2])):
            if what == "poll":  # every group's state and level, changed or not
                for n, g in groups.items():
                    self.level(t + 0.2 * n, g)
                continue
            g = groups[i]
            if button:
                self.add(self.cbus, t - 0.3, f"cbus/event/cbus2-mqtt/cbus_254_202_{button}/state",
                         {"event_type": f"Action Selector {button}", "trigger_unit": str(9 + button)})
            g["level"] = 0 if g["level"] else g["full"]
            self.level(t, g)
            base = g["base"]
            self.add(self.commands, t - 0.2, f"{base}/set", "ON" if g["level"] else "OFF")

    def level(self, t, g):
        self.add(self.cbus, t, f"{g['base']}/state", "ON" if g["level"] else "OFF", 0, True)
        self.add(self.cbus, t + 0.05, f"{g['base']}/brightness", str(g["level"]), 0, True)

    def bridge_devices(self):
        rows = [{"ieee_address": "0x0000000000000001", "type": "Coordinator", "network_address": 0, "supported": True, "friendly_name": "Coordinator",
                 "definition": None}]
        for d in self.devices:
            text, exposes = MODELS[d["model"]]
            rows.append({"ieee_address": d["ieee"], "type": "Router" if d["mains"] else "EndDevice", "network_address": d["nwk"], "supported": True,
                         "disabled": False, "friendly_name": d["name"], "manufacturer": VENDOR, "model_id": d["model"],
                         "power_source": "Mains (single phase)" if d["mains"] else "Battery", "interview_completed": True,
                         "definition": {"model": d["model"], "vendor": VENDOR, "description": text, "exposes": exposes}})
        return rows


def write(path, text):
    """Plain or gzip; the gzip header carries no time and no name, so the same seed gives the same file."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as raw:
        if path.endswith(".gz"):
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as z, io.TextIOWrapper(z, "utf-8") as f:
                f.write(text)
        else:
            raw.write(text.encode())


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("out", help="directory to write (created; files of an earlier run are replaced)")
    ap.add_argument("--seed", default="1")
    ap.add_argument("--hours", type=float, default=24, help="up to 24")
    a = ap.parse_args()
    if not 0 < a.hours <= 24:
        ap.error("--hours must be above 0 and at most 24")
    house = House(a.seed, int(a.hours * 3600))
    for step in (house.rooms, house.availability, house.climate, house.lights, house.plugs, house.valves, house.light_level, house.cbus_groups):
        step()
    files = {"zigbee2mqtt/replay-24h.jsonl.gz": house.zigbee, "cbus/replay-24h.jsonl": house.cbus, "observed-commands.jsonl.gz": house.commands}
    for name, rows in files.items():
        rows.sort(key=lambda r: r["t"])  # stable: messages of the same moment keep the order they were made in
        write(os.path.join(a.out, name), "".join(json.dumps(r, separators=(",", ":"), ensure_ascii=False) + "\n" for r in rows))
    documents = {"state": {"state": "online"}, "info": {"version": "synthetic", "coordinator": {"type": "synthetic"}, "config": {}},
                 "devices": house.bridge_devices(), "groups": []}
    for name, doc in documents.items():
        write(os.path.join(a.out, "zigbee2mqtt", f"bridge-{name}.json"), json.dumps(doc, ensure_ascii=False) + "\n")
    print(f"SYNTHETIC house, seed {a.seed}, {a.hours:g} h -> {a.out}")
    for name, rows in files.items():
        print(f"  {name:<34} {len(rows):>6} messages {os.path.getsize(os.path.join(a.out, name)) / 1e6:>6.2f} MB on disk")
    kinds = collections.Counter(d["name"].rsplit("-", 1)[0] for d in house.devices)
    print("  devices: " + ", ".join(f"{n} {k}" for k, n in kinds.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
