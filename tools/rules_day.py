#!/usr/bin/env python3
"""Build the input of one day for the house rules (docs/automations.md), as JSON lines for tools/mqtt_replay.py (stdlib).

  REPLAYED   the temperature of one room sensor, taken from a house capture (private, not in this repo)
  SYNTHETIC  the light level (the capture has no such sensor): a December day at 53 degrees north, with a dark hour at noon
  SYNTHETIC  somebody switching every light off at 23:30

t = 0 is 21:00 house time, like the capture. Replay it with --clock-base <yesterday>T21:00:00Z, so last_seen, which is the
clock the dusk rule reads, matches the curve.

  rules_day.py --rules house-rules.json --capture replay-24h.jsonl.gz --out rules-day.jsonl
"""
import argparse
import gzip
import json
import math

SUNRISE, SUNSET = 8.5, 16.15  # hours, UTC


def lux(hour):
    """Roughly what a window sensor sees: 0 at night, twilight around sunrise and sunset, up to 900 at noon."""
    if hour < SUNRISE - 0.7 or hour > SUNSET + 0.7:
        return 0
    edge = min(hour - (SUNRISE - 0.7), (SUNSET + 0.7) - hour)
    level = 900 * math.sin(math.pi * (hour - SUNRISE + 0.7) / (SUNSET - SUNRISE + 1.4)) ** 2 if edge > 0 else 0
    if 11.5 <= hour < 12.5:
        level = 12  # a thunderstorm: as dark as dusk, at noon. The rule must stay quiet.
    return round(level)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--rules", required=True)
    ap.add_argument("--capture", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    cfg = json.load(open(a.rules))
    room = f"zigbee2mqtt/{cfg['cold']['sensor']}"
    rows = [r for r in map(json.loads, (gzip.open if a.capture.endswith(".gz") else open)(a.capture, "rt")) if r["topic"] == room]
    replayed = len(rows)

    def add(t, device, doc):
        doc.update({"last_seen": "", "device": {"friendlyName": device, "ieeeAddr": "0x00000000000000e1", "model": "SYNTHETIC"}})
        rows.append({"t": t, "topic": f"zigbee2mqtt/{device}", "payload": json.dumps(doc), "qos": 0, "retain": False})

    for t in range(0, 84600, 300):  # every 5 minutes
        add(t, cfg["dusk"]["sensor"], {"illuminance": lux((21 + t / 3600) % 24), "battery": 100, "linkquality": 120})
    for target in cfg["targets"].values():
        if "dusk" in target:
            add(9000, target["dusk"], {"state": "OFF", "brightness": cfg["dusk"]["fire"]["brightness"]})  # 23:30
    rows.sort(key=lambda r: r["t"])
    with open(a.out, "w") as f:
        f.writelines(json.dumps(r) + "\n" for r in rows)
    print(f"{replayed} replayed temperature readings, {len(rows) - replayed} synthetic messages -> {a.out}")


if __name__ == "__main__":
    main()
