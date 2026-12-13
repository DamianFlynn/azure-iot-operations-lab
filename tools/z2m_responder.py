#!/usr/bin/env python3
"""SIMULATED Zigbee2MQTT and cbus2-mqtt command responder for the LAB house-broker stand-in (stdlib only).

There is no radio in the lab. This answers commands the way the two bridges do, so the cloud-to-device path can be
proven end to end: it never runs against a broker where a real bridge listens.

  zigbee2mqtt/<device>/set            {"state":"ON|OFF|TOGGLE","brightness":0-254,"color_temp":150-500,
                                       "occupied_heating_setpoint":5-35}  -> state echo on zigbee2mqtt/<device>
  cbus/light/<bridge>/<group>/set              ON|OFF  -> .../state and .../brightness (retained)
  cbus/light/<bridge>/<group>/brightness/set   0-100   -> .../brightness and .../state (retained)

The echo is the device's LAST KNOWN state (it watches zigbee2mqtt/<device> and the C-Bus state topics) with the
command applied and a fresh last_seen, exactly as Zigbee2MQTT republishes after a successful write. A command that
fails validation is logged and gets no echo (Zigbee2MQTT logs an error and publishes nothing for the device).

  z2m_responder.py --host mosquitto.lab-home --port 1883
"""
import argparse
import datetime
import json
import socket
import struct
import sys
import time

LIMITS = {"brightness": (0, 254), "color_temp": (150, 500), "occupied_heating_setpoint": (5, 35)}


def varint(n):
    out = bytearray()
    while True:
        b, n = n % 128, n // 128
        out.append(b | (0x80 if n else 0))
        if not n:
            return bytes(out)


def utf8(s):
    b = s.encode()
    return struct.pack("!H", len(b)) + b


def packet(first, body):
    return bytes([first]) + varint(len(body)) + body


def read_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("closed")
        buf += chunk
    return buf


def read_packet(sock):
    first = read_exact(sock, 1)[0]
    mult, length = 1, 0
    while True:
        b = read_exact(sock, 1)[0]
        length += (b & 0x7F) * mult
        mult *= 128
        if not b & 0x80:
            break
    return first, read_exact(sock, length) if length else b""


def now_iso():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def log(*a):
    print(now_iso(), *a, flush=True)


def validate(cmd):
    if not isinstance(cmd, dict) or not cmd:
        return "not a JSON object"
    for k, v in cmd.items():
        if k == "state":
            if v not in ("ON", "OFF", "TOGGLE"):
                return f"state {v!r}"
        elif k in LIMITS:
            lo, hi = LIMITS[k]
            if not isinstance(v, (int, float)) or not lo <= v <= hi:
                return f"{k} {v!r} outside {lo}..{hi}"
        elif k != "transition":
            return f"unknown key {k!r}"
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", required=True)
    ap.add_argument("--port", type=int, default=1883)
    ap.add_argument("--delay", type=float, default=0.2, help="seconds before the echo, like a radio round trip")
    a = ap.parse_args()
    while True:
        try:
            run(a)
        except (ConnectionError, OSError) as e:
            log("connection lost:", e, "- reconnecting in 5 s")
            time.sleep(5)


def run(a):
    sock = socket.create_connection((a.host, a.port), timeout=10)
    sock.sendall(packet(0x10, utf8("MQTT") + bytes([4, 0x02]) + struct.pack("!H", 60) + utf8("z2m-responder-sim")))
    read_packet(sock)
    filters = ["zigbee2mqtt/+", "zigbee2mqtt/+/set", "cbus/light/+/+/state", "cbus/light/+/+/brightness",
               "cbus/light/+/+/set", "cbus/light/+/+/brightness/set"]
    body = struct.pack("!H", 1) + b"".join(utf8(f) + b"\x00" for f in filters)
    sock.sendall(packet(0x82, body))
    log("SIMULATED responder connected; watching", ", ".join(filters))
    state, cbus = {}, {}
    sock.settimeout(20)

    def pub(topic, payload, retain=False):
        sock.sendall(packet(0x30 | (1 if retain else 0), utf8(topic) + payload.encode()))

    pinged = time.time()
    while True:
        if time.time() - pinged > 25:  # by the clock, not only when it's quiet: in a busy replay the broker hears nothing else from us
            sock.sendall(b"\xc0\x00")
            pinged = time.time()
        try:
            first, body = read_packet(sock)
        except socket.timeout:
            continue
        if first >> 4 != 3:
            continue
        tlen = struct.unpack("!H", body[:2])[0]
        topic = body[2:2 + tlen].decode()
        i = 2 + tlen + (2 if (first >> 1) & 3 else 0)
        payload = body[i:].decode(errors="replace")
        p = topic.split("/")
        if p[0] == "zigbee2mqtt" and len(p) == 2 and p[1] != "bridge":
            try:
                state[p[1]] = json.loads(payload)
            except ValueError:
                pass
        elif p[0] == "zigbee2mqtt" and len(p) == 3 and p[2] == "set":
            try:
                cmd = json.loads(payload)
            except ValueError:
                cmd = None
            err = validate(cmd)
            if err:
                log("REJECTED", topic, payload, "-", err)
                continue
            doc = dict(state.get(p[1], {}))
            for k, v in cmd.items():
                if k == "transition":
                    continue
                if k == "state" and v == "TOGGLE":
                    v = "OFF" if doc.get("state") == "ON" else "ON"
                doc[k] = v
            if "occupied_heating_setpoint" in cmd:  # a SIMULATED valve: it opens when asked for more than it measures
                want = (doc["occupied_heating_setpoint"] - doc.get("local_temperature", 18)) * 50
                doc["heating_valve_position"] = round(min(100, max(0, want)))
                doc["running_state"] = "heat" if doc["heating_valve_position"] else "idle"
            doc["last_seen"] = now_iso()
            state[p[1]] = doc
            time.sleep(a.delay)
            pub(f"zigbee2mqtt/{p[1]}", json.dumps(doc, separators=(",", ":")))
            log("command", topic, payload, "-> echo", f"zigbee2mqtt/{p[1]}",
                json.dumps({k: doc.get(k) for k in cmd if k != "transition"}))
        elif p[0] == "cbus" and len(p) == 5 and p[4] in ("state", "brightness"):
            cbus.setdefault(p[3], {})[p[4]] = payload
        elif p[0] == "cbus" and (p[-1] == "set") and len(p) in (5, 6):
            base = "/".join(p[:4])
            g = cbus.setdefault(p[3], {})
            if len(p) == 5 and payload in ("ON", "OFF"):
                g["state"], g["brightness"] = payload, ("100" if payload == "ON" else "0")
            elif len(p) == 6 and p[4] == "brightness" and payload.isdigit() and 0 <= int(payload) <= 100:
                g["brightness"], g["state"] = payload, ("ON" if int(payload) > 0 else "OFF")
            else:
                log("REJECTED", topic, payload)
                continue
            time.sleep(a.delay)
            pub(f"{base}/state", g["state"], True)
            pub(f"{base}/brightness", g["brightness"], True)
            log("command", topic, payload, "-> echo", f"{base}/state={g['state']} brightness={g['brightness']}")


if __name__ == "__main__":
    sys.exit(main())
