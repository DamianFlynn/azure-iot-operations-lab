#!/usr/bin/env python3
"""Drive and time the two house rules on the LAB house broker (stdlib only). Runs in the house-sim pod.

It plays SYNTHETIC sensor messages into the house broker stand-in and watches the same broker, so every time below is
on one clock: sensor message out -> command in (zigbee2mqtt/<device>/set) -> state echo from the SIMULATED responder.
Each engine (nodered, flow, graph, wasm, cloud) drives its own light and its own valve from the same sensors, so they can be
measured side by side. Never run it against a broker with a real bridge.

  rules_bench.py --rules /tools/house-rules.json --engines nodered,graph,wasm --rounds 5
  rules_bench.py ... --engines nodered --only-step "dark after dusk"     one step, no reset (restart and outage tests)

A step expects either one command per engine or none. "EXTRA" = a command nobody expected, "MISSING" = none came.
"""
import argparse
import datetime
import json
import os
import socket
import statistics
import struct
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from z2m_responder import packet, read_packet, utf8  # noqa: E402


class Bus:
    def __init__(self, host, port):
        self.sock = socket.create_connection((host, port), timeout=10)
        self.sock.sendall(packet(0x10, utf8("MQTT") + bytes([4, 2]) + struct.pack("!H", 60) + utf8(f"rules-bench-{os.getpid()}")))
        read_packet(self.sock)
        self.sock.sendall(packet(0x82, struct.pack("!H", 1) + b"".join(utf8(f) + b"\0" for f in ("zigbee2mqtt/+", "zigbee2mqtt/+/set"))))
        self.seen = []  # (time, device, "set" | "state", doc)
        self.lock = threading.Lock()
        self.sock.settimeout(None)
        threading.Thread(target=self.read, daemon=True).start()
        threading.Thread(target=self.ping, daemon=True).start()

    def ping(self):
        while True:
            time.sleep(20)
            with self.lock:
                self.sock.sendall(b"\xc0\0")

    def read(self):
        while True:
            first, body = read_packet(self.sock)
            now = time.time()
            if first >> 4 != 3:
                continue
            n = struct.unpack("!H", body[:2])[0]
            parts = body[2:2 + n].decode().split("/")
            try:
                doc = json.loads(body[2 + n + (2 if first & 6 else 0):])
            except ValueError:
                continue
            self.seen.append((now, parts[1], "set" if len(parts) == 3 else "state", doc))

    def pub(self, device, doc):
        with self.lock:
            self.sock.sendall(packet(0x30, utf8(f"zigbee2mqtt/{device}") + json.dumps(doc, separators=(",", ":")).encode()))
        return time.time()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="mosquitto.lab-home.svc.cluster.local")
    ap.add_argument("--port", type=int, default=1883)
    ap.add_argument("--rules", required=True)
    ap.add_argument("--engines", default="nodered")
    ap.add_argument("--rounds", type=int, default=1)
    ap.add_argument("--timeout", type=float, default=20, help="seconds to wait for an expected command and its echo")
    ap.add_argument("--quiet", type=float, default=1.5, help="seconds to watch when no command is expected")
    ap.add_argument("--chaser", type=float, default=0, help="also send a neutral reading (inside the band) every N seconds "
                    "while waiting: shows whether an engine holds a message until the next one arrives")
    ap.add_argument("--only-step", help="run just this step, without seeding the devices")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    cfg = json.load(open(a.rules))
    engines = a.engines.split(",")
    dusk, cold = cfg["dusk"], cfg["cold"]
    today = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")

    def dev(name, ieee):
        return {"friendlyName": name, "ieeeAddr": ieee, "model": "SYNTHETIC", "manufacturerName": "Lab"}

    def lux(value, hhmm):
        # last_seen is the RULE clock: the rules read the time of day from the sensor message, so any hour can be tested.
        return dusk["sensor"], {"illuminance": value, "battery": 100, "linkquality": 120, "last_seen": f"{today}T{hhmm}:00.000Z",
                                "device": dev(dusk["sensor"], "0x00000000000000e1")}

    def temp(value):
        now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        return cold["sensor"], {"temperature": value, "humidity": 50, "battery": 100, "linkquality": 120, "last_seen": now,
                                "device": dev(cold["sensor"], "0x00000000000000e2")}

    fire, calm, off = ("dusk", dusk["fire"]), (None, None), "OFF"
    steps = [
        ("bright at noon", lux(300, "12:00"), calm),
        ("dark at noon (a thunderstorm)", lux(10, "12:05"), calm),
        ("bright again", lux(300, "12:10"), calm),
        ("dark after dusk", lux(10, "18:00"), fire),
        ("still dark", lux(8, "18:05"), calm),
        ("between the thresholds", lux(40, "18:10"), calm),
        ("dark again, not re-armed", lux(9, "18:15"), calm),
        ("somebody switches it off", off, calm),
        ("still dark after that", lux(7, "18:20"), calm),
        ("bright: re-arm", lux(300, "18:25"), calm),
        ("warm room", temp(18.4), calm),
        ("cold room", temp(16.5), ("cold", cold["fire"])),
        ("colder", temp(16.2), calm),
        ("inside the band, rising", temp(17.4), calm),
        ("warm: back to low", temp(18.1), ("cold", cold["reset"])),
        ("inside the band, falling", temp(17.3), calm),
    ]
    if a.list:
        print("\n".join(s[0] for s in steps))
        return 0
    bus = Bus(a.host, a.port)
    time.sleep(1)

    def having(rule):  # not every engine can do every rule
        return [e for e in engines if rule in cfg["targets"][e]]

    def light_off():
        for e in having("dusk"):
            bus.pub(cfg["targets"][e]["dusk"], {"state": "OFF", "brightness": 120, "last_seen": f"{today}T00:00:00.000Z"})

    def seed():
        light_off()
        for e in having("cold"):
            bus.pub(cfg["targets"][e]["cold"], {"occupied_heating_setpoint": 16, "local_temperature": 18, "last_seen": f"{today}T00:00:00.000Z"})

    if not a.only_step:
        seed()
        time.sleep(a.quiet)
    times = {(e, r): [] for e in engines for r in ("dusk", "cold")}
    bad = 0
    owner = {cfg["targets"][e][r]: (e, r) for r in ("dusk", "cold") for e in having(r)}
    for rnd in range(a.rounds):
        for name, what, (rule, command) in steps:
            if a.only_step and name != a.only_step:
                continue
            mark = len(bus.seen)
            if what == "OFF":
                light_off()
                t0 = time.time()
            else:
                if "temperature" in what[1]:  # the steps were built at the start: stamp the reading when it is sent
                    what = temp(what[1]["temperature"])
                t0 = bus.pub(*what)
            deadline = t0 + (a.timeout if rule else a.quiet)
            next_chaser = t0 + a.chaser
            while time.time() < deadline:
                if a.chaser and rule and time.time() >= next_chaser:
                    bus.pub(*(lux(40, "18:30") if rule == "dusk" else temp(17.4)))
                    next_chaser += a.chaser
                got = {}
                for t, device, kind, doc in bus.seen[mark:]:
                    if device in owner and owner[device][1] == rule and all(doc.get(k) == v for k, v in (command or {}).items()):
                        got.setdefault((owner[device][0], kind), t)
                if rule and all((e, "state") in got for e in having(rule)):
                    time.sleep(a.quiet)  # leave room for an unwanted second command
                    break
                time.sleep(0.005)
            line = []
            cmds = [(t, device, doc) for t, device, kind, doc in bus.seen[mark:] if kind == "set" and device in owner]
            for e in engines:
                mine = [(t, doc) for t, device, doc in cmds if owner[device][0] == e]
                want = [(t, doc) for t, doc in mine if rule and all(doc.get(k) == v for k, v in command.items())]
                extra = len(mine) - min(len(want), 1)
                if rule and want:
                    echo = got.get((e, "state"))
                    times[(e, rule)].append((want[0][0] - t0, (echo or float("nan")) - t0))
                    line.append(f"{e} {1000 * (want[0][0] - t0):.0f}/{1000 * ((echo or float('nan')) - t0):.0f} ms")
                elif rule in cfg["targets"][e]:
                    line.append(f"{e} MISSING")
                    bad += 1
                if extra:
                    line.append(f"{e} EXTRA x{extra} {json.dumps([d for _, d in mine])}")
                    bad += 1
            print(f"{datetime.datetime.now(datetime.timezone.utc):%H:%M:%S} r{rnd + 1} {name:<32} "
                  f"{'expect ' + json.dumps(command) if rule else 'expect nothing':<44} {'; '.join(line) or 'ok, nothing'}", flush=True)
    print("\ncommand and echo, ms after the sensor message (median, min..max)")
    for (e, r), v in times.items():
        if v:
            c, s = [1000 * x for x, _ in v], [1000 * y for _, y in v]
            print(f"  {e:<8} {r:<5} n={len(v):<3} command {statistics.median(c):6.0f} ({min(c):.0f}..{max(c):.0f})   "
                  f"echo {statistics.median(s):6.0f} ({min(s):.0f}..{max(s):.0f})")
    print("PASS" if not bad else f"{bad} deviation(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
