#!/usr/bin/env python3
"""A SIMULATED room for the house rules (docs/automations.md): the rule acts, and the room answers. Stdlib only.

Everything here is synthetic, nothing comes from a house. The room loses heat all day; the valve's reported position is
what warms it. So the loop is closed: the room gets cold -> the rule sends a command -> the valve reports that it opened
-> the room gets warm -> the rule closes it again. The light level is the December day of tools/rules_day.py.

  rules_room.py --rules house-rules.json --engine nodered --from 11 --hours 8 --speed 20

Runs in the house-sim pod against the LAB broker stand-in, next to the SIMULATED responder (tools/z2m_responder.py).
"""
import argparse
import datetime
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from rules_bench import Bus  # noqa: E402
from rules_day import lux  # noqa: E402

LOSS, HEAT = 0.6, 1.2  # degrees an hour: lost all the time, gained with the valve fully open


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="mosquitto.lab-home.svc.cluster.local")
    ap.add_argument("--port", type=int, default=1883)
    ap.add_argument("--rules", required=True)
    ap.add_argument("--engine", default="nodered")
    ap.add_argument("--from", dest="start", type=float, default=11, help="hour of the day the simulation starts at (UTC)")
    ap.add_argument("--hours", type=float, default=8)
    ap.add_argument("--speed", type=float, default=20, help="20 = one house hour in three minutes")
    ap.add_argument("--step", type=float, default=5, help="house minutes between two readings")
    a = ap.parse_args()
    cfg = json.load(open(a.rules))
    light, valve = cfg["targets"][a.engine]["dusk"], cfg["targets"][a.engine]["cold"]
    bus = Bus(a.host, a.port)
    midnight = datetime.datetime.now(datetime.timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)
    t0, room, position, seen = time.time(), 17.6, 0.0, 0

    def stamp(hour):
        return (midnight + datetime.timedelta(hours=hour)).isoformat(timespec="milliseconds").replace("+00:00", "Z")

    bus.pub(light, {"state": "OFF", "brightness": cfg["dusk"]["fire"]["brightness"], "last_seen": stamp(a.start)})
    bus.pub(valve, {**cfg["cold"]["reset"], "heating_valve_position": 0, "running_state": "idle", "last_seen": stamp(a.start)})
    for i in range(int(a.hours * 60 / a.step) + 1):
        hour = a.start + i * a.step / 60
        time.sleep(max(0, t0 + i * a.step * 60 / a.speed - time.time()))
        for _, device, kind, doc in bus.seen[seen:]:  # what happened since the last reading
            if device == valve and kind == "state":
                position = doc.get("heating_valve_position", position)
            if device in (light, valve):
                print(f"{hour:5.2f}h {'command' if kind == 'set' else 'reports'} {device} "
                      f"{json.dumps({k: v for k, v in doc.items() if k != 'last_seen'})}", flush=True)
        seen = len(bus.seen)
        if i:
            room += (HEAT * position / 100 - LOSS) * a.step / 60
        bus.pub(cfg["dusk"]["sensor"], {"illuminance": lux(hour % 24), "last_seen": stamp(hour)})
        bus.pub(cfg["cold"]["sensor"], {"temperature": round(room, 1), "last_seen": stamp(hour)})
    time.sleep(3)
    print("done")


if __name__ == "__main__":
    main()
