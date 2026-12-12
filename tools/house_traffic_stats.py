#!/usr/bin/env python3
"""What edge filtering saves: messages and bytes a house sends to the cloud, with and without it.

Reads a replay capture (JSON lines {t, topic, payload, qos, retain}, plain or .gz) of Zigbee2MQTT and C-Bus
(cbus2-mqtt) topics, applies the same rules as the lab's edge pipeline, and prints counts and bytes per step:

  raw         every device message as published (Zigbee2MQTT includes its `device` block)
  projected   each message mapped to the cloud shape (infra/aio/dataflows-house.bicep), JSON
  downsampled plugs: one report a minute (last_seen seconds 00-09: the data flow filter)
  change-only TRVs, climate sensors, lights, C-Bus: only when a mapped value changes (Node-RED, nodered/)
  filtered    downsampled plugs + change-only for the rest  = what the lab sends to the cloud

Optional --commands file (observed Home Assistant commands, same line format): share of commands that repeat
the previous command to the same topic. Analysis only: commands are never replayed.

  house_traffic_stats.py replay-zigbee.jsonl.gz replay-cbus.jsonl --commands observed-commands.jsonl.gz
"""
import argparse
import gzip
import json

# Cloud shape per device class: the fields the data flows keep (besides ts, deviceId, label, model, vendor).
FIELDS = {
    "trv": ["local_temperature", "occupied_heating_setpoint", "running_state", "system_mode",
            "heating_valve_position", "external_temperature_input", "battery"],
    "climate": ["temperature", "humidity", "battery"],
    "light": ["state", "brightness", "color_temp", "color_mode"],
    "plug": ["state", "power", "current", "voltage", "energy_today", "total_energy"],
}
CLASS_OF_PREFIX = {"thermostat-trv": "trv", "temperature-humidity": "climate", "light": "light",
                   "plug-power": "plug"}


def rows_of(path):
    op = gzip.open if path.endswith(".gz") else open
    with op(path, "rt") as f:
        for line in f:
            if line.strip():
                yield json.loads(line)


def zclass(topic):
    parts = topic.split("/")
    if parts[0] != "zigbee2mqtt" or len(parts) != 2 or parts[1] == "bridge":
        return None
    prefix = parts[1].rsplit("-", 1)[0]
    return CLASS_OF_PREFIX.get(prefix)


def projected(cls, doc, label):
    dev = doc.get("device") or {}
    out = {"ts": doc.get("last_seen"), "site": "edge01", "deviceId": dev.get("ieeeAddr"), "label": label,
           "model": dev.get("model"), "vendor": dev.get("manufacturerName"), "deviceClass": cls}
    for k in FIELDS[cls]:
        out[k] = doc.get(k)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+")
    ap.add_argument("--commands")
    ap.add_argument("--hours", type=float, default=0, help="covered hours, for per-day figures (0 = from t)")
    a = ap.parse_args()

    rows = sorted((r for p in a.files for r in rows_of(p)), key=lambda r: r["t"])
    span_h = a.hours or ((rows[-1]["t"] - rows[0]["t"]) / 3600 if rows else 1)
    acc = {}  # (stream, step) -> [messages, bytes]

    def add(stream, step, nbytes):
        m = acc.setdefault((stream, step), [0, 0])
        m[0] += 1
        m[1] += nbytes

    last_vals = {}
    for r in rows:
        topic, payload = r["topic"], r["payload"]
        cls = zclass(topic)
        if cls:
            raw = len(payload.encode())
            try:
                doc = json.loads(payload)
            except ValueError:
                continue
            label = topic.split("/")[1]
            proj = projected(cls, doc, label)
            pbytes = len(json.dumps(proj, separators=(",", ":")).encode())
            add(cls, "raw", raw)
            add(cls, "projected", pbytes)
            if cls == "plug":
                ts = doc.get("last_seen") or ""
                if len(ts) >= 19 and ts[17] == "0":
                    add(cls, "filtered", pbytes)
            else:
                key = tuple(proj[k] for k in FIELDS[cls])
                if last_vals.get(topic) != key:
                    add(cls, "filtered", pbytes)
                    last_vals[topic] = key
        elif topic.startswith("cbus/light/") and topic.rsplit("/", 1)[-1] in ("state", "brightness"):
            group = topic.split("/")[3]
            kind = topic.rsplit("/", 1)[-1]
            raw = len(payload.encode())
            rec = {"ts": None, "site": "edge01", "source": "cbus", "deviceId": group,
                   "on": payload == "ON" if kind == "state" else None,
                   "brightnessPct": int(payload) if kind == "brightness" and payload.isdigit() else None}
            pbytes = len(json.dumps(rec, separators=(",", ":")).encode()) + 24  # + an ISO timestamp
            add("cbus-group", "raw", raw)
            add("cbus-group", "projected", pbytes)
            if last_vals.get(topic) != payload:
                add("cbus-group", "filtered", pbytes)
                last_vals[topic] = payload
        elif topic.startswith("cbus/event/"):
            raw = len(payload.encode())
            for step in ("raw", "projected", "filtered"):
                add("cbus-event", step, raw + (60 if step != "raw" else 0))

    streams = ["plug", "trv", "light", "climate", "cbus-group", "cbus-event"]
    print(f"covered hours: {span_h:.1f}")
    print(f"{'stream':<11} {'raw msgs':>9} {'raw MB':>8} {'proj MB':>8} {'filt msgs':>10} {'filt MB':>8}")
    tot = {"raw": [0, 0], "projected": [0, 0], "filtered": [0, 0]}
    for s in streams:
        r, p, f = (acc.get((s, k), [0, 0]) for k in ("raw", "projected", "filtered"))
        for k, v in (("raw", r), ("projected", p), ("filtered", f)):
            tot[k][0] += v[0]
            tot[k][1] += v[1]
        print(f"{s:<11} {r[0]:>9} {r[1] / 1e6:>8.2f} {p[1] / 1e6:>8.2f} {f[0]:>10} {f[1] / 1e6:>8.2f}")
    print(f"{'TOTAL':<11} {tot['raw'][0]:>9} {tot['raw'][1] / 1e6:>8.2f} {tot['projected'][1] / 1e6:>8.2f} "
          f"{tot['filtered'][0]:>10} {tot['filtered'][1] / 1e6:>8.2f}")
    plug_share = acc.get(("plug", "raw"), [0, 0])
    print(f"plugs: {100 * plug_share[0] / max(tot['raw'][0], 1):.0f} % of raw messages, "
          f"{100 * plug_share[1] / max(tot['raw'][1], 1):.0f} % of raw bytes")
    day = 24 / span_h
    print("per 24 h:  raw {:.0f} msgs {:.1f} MB | projected {:.1f} MB | filtered {:.0f} msgs {:.1f} MB".format(
        tot["raw"][0] * day, tot["raw"][1] * day / 1e6, tot["projected"][1] * day / 1e6,
        tot["filtered"][0] * day, tot["filtered"][1] * day / 1e6))

    if a.commands:
        seen, kinds = {}, {}
        for r in sorted(rows_of(a.commands), key=lambda r: r["t"]):
            t = r["topic"]
            kind = ("light /set" if t.startswith("zigbee2mqtt/light-") and t.endswith("/set") else
                    "trv external_temperature_input" if t.endswith("/set/external_temperature_input") else
                    "cbus" if t.startswith("cbus/") else "other")
            k = kinds.setdefault(kind, [0, 0])
            k[0] += 1
            if seen.get(t) == r["payload"]:
                k[1] += 1
            seen[t] = r["payload"]
        print("commands (analysis only, never replayed):")
        all_n = sum(v[0] for v in kinds.values())
        all_rep = sum(v[1] for v in kinds.values())
        for kind, (n, rep) in sorted(kinds.items()):
            print(f"  {kind:<32} {n:>6}  repeat previous {rep:>6} ({100 * rep / max(n, 1):.0f} %)")
        print(f"  {'all':<32} {all_n:>6}  repeat previous {all_rep:>6} ({100 * all_rep / max(all_n, 1):.0f} %)")
    return 0


if __name__ == "__main__":
    main()
