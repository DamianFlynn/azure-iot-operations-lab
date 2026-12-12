#!/usr/bin/env python3
"""Replay a captured MQTT stream into a LAB broker (Python standard library only, no paho).

NEVER point this at a broker where a real Zigbee2MQTT or C-Bus bridge listens: the captures use real topic
layouts, and a bridge would act on them. The lab's target is the Mosquitto stand-in for the house broker
(k8s/home-broker), which is bridged to the Azure IoT Operations broker.

Input: JSON lines {"t": <seconds from capture start>, "topic", "payload", "qos", "retain"} (plain or .gz),
several files merged by t. Optional retained documents first (--retained-dir: zigbee2mqtt bridge-<name>.json
-> zigbee2mqtt/bridge/<name>, retain, QoS 1).

  mqtt_replay.py --host mosquitto.lab-home --port 1883 --retained-dir z2m/ \
      --speed 60 --collapse-gaps 60 replay-a.jsonl.gz replay-b.jsonl
  mqtt_replay.py ... --start 28800 --end 30600 --speed 1 replay-a.jsonl.gz      # 30 min at original timing

--virtual-clock rewrites a JSON payload's "last_seen" to replay-start + t (capture seconds), so downstream
timestamps keep the ORIGINAL spacing (a 10 s plug stays 10 s apart in last_seen) even when replay is compressed.
Prints counts and bytes per top-level topic family at the end.
"""
import argparse
import datetime
import gzip
import json
import os
import socket
import struct
import sys
import threading
import time


def varint(n):
    out = bytearray()
    while True:
        b, n = n % 128, n // 128
        out.append(b | (0x80 if n else 0))
        if not n:
            return bytes(out)


def utf8(s):
    b = s.encode() if isinstance(s, str) else s
    return struct.pack("!H", len(b)) + b


def packet(first, body):
    return bytes([first]) + varint(len(body)) + body


class Client:
    """MQTT 3.1.1 publisher (what a house bridge or Zigbee2MQTT speaks to Mosquitto)."""

    def __init__(self, host, port, client_id):
        self.sock = socket.create_connection((host, port), timeout=10)
        body = utf8("MQTT") + bytes([4, 0x02]) + struct.pack("!H", 60) + utf8(client_id)
        self.sock.sendall(packet(0x10, body))
        ack = self.sock.recv(4)
        if len(ack) < 4 or ack[0] >> 4 != 2 or ack[3] != 0:
            raise ConnectionError(f"CONNACK refused: {ack!r}")
        self.pid = 0
        self.lock = threading.Lock()
        self.sock.settimeout(None)
        threading.Thread(target=self._drain, daemon=True).start()  # PUBACKs, PINGRESPs: read and ignore
        self.last_ping = time.time()

    def _drain(self):
        try:
            while self.sock.recv(65536):
                pass
        except OSError:
            pass

    def publish(self, topic, payload, qos=0, retain=False):
        first = 0x30 | (qos << 1) | (1 if retain else 0)
        body = utf8(topic)
        if qos:
            self.pid = self.pid % 65535 + 1
            body += struct.pack("!H", self.pid)
        body += payload
        with self.lock:
            self.sock.sendall(packet(first, body))
            if time.time() - self.last_ping > 30:
                self.sock.sendall(b"\xc0\x00")
                self.last_ping = time.time()

    def close(self):
        with self.lock:
            self.sock.sendall(b"\xe0\x00")
        self.sock.close()


def read_jsonl(path):
    op = gzip.open if path.endswith(".gz") else open
    with op(path, "rt") as f:
        return [json.loads(line) for line in f if line.strip()]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+")
    ap.add_argument("--host", required=True)
    ap.add_argument("--port", type=int, default=1883)
    ap.add_argument("--client-id", default="lab-replay")
    ap.add_argument("--retained-dir", help="directory with zigbee2mqtt bridge-<name>.json to publish retained first")
    ap.add_argument("--speed", type=float, default=1.0, help="60 = one capture hour per minute")
    ap.add_argument("--collapse-gaps", type=float, default=0, help="cap any silence at N capture seconds (0 = off)")
    ap.add_argument("--start", type=float, default=0, help="first capture second to replay")
    ap.add_argument("--end", type=float, default=float("inf"), help="last capture second to replay")
    ap.add_argument("--only", help="only topics starting with one of these comma-separated prefixes, e.g. zigbee2mqtt/light-,cbus/")
    ap.add_argument("--virtual-clock", action="store_true", help="rewrite payload last_seen to start + t")
    ap.add_argument("--clock-base", help="with --virtual-clock: the time that t = 0 stands for, e.g. 2026-12-11T21:00:00Z "
                    "(default: now), for rules that look at the hour of the day")
    a = ap.parse_args()

    rows = sorted((r for p in a.files for r in read_jsonl(p)), key=lambda r: r["t"])
    rows = [r for r in rows if a.start <= r["t"] <= a.end and (not a.only or r["topic"].startswith(tuple(a.only.split(","))))]
    if not rows:
        print("nothing to replay")
        return 1
    c = Client(a.host, a.port, a.client_id)
    t0_wall = time.time()
    t0_capture = rows[0]["t"]
    stats = {}

    def send(topic, payload, qos, retain):
        data = payload.encode() if isinstance(payload, str) else payload
        c.publish(topic, data, qos, retain)
        fam = "/".join(topic.split("/")[:2]) if topic.startswith("cbus/") else topic.split("/")[0]
        n, b = stats.get(fam, (0, 0))
        stats[fam] = (n + 1, b + len(data))

    if a.retained_dir:
        for name in ("state", "info", "devices", "groups"):
            p = os.path.join(a.retained_dir, f"bridge-{name}.json")
            if os.path.exists(p):
                send(f"zigbee2mqtt/bridge/{name}", json.dumps(json.load(open(p))), 1, True)
        print(f"retained bridge documents published from {a.retained_dir}")

    virtual_base = datetime.datetime.now(datetime.timezone.utc)
    if a.clock_base:
        virtual_base = datetime.datetime.fromisoformat(a.clock_base.replace("Z", "+00:00")) + datetime.timedelta(seconds=t0_capture)
    clock = 0.0  # replay seconds (after gap collapse), scaled by speed for sleeping
    prev = t0_capture
    for i, r in enumerate(rows):
        gap = r["t"] - prev
        if a.collapse_gaps and gap > a.collapse_gaps:
            gap = a.collapse_gaps
        prev = r["t"]
        clock += gap
        delay = t0_wall + clock / a.speed - time.time()
        if delay > 0:
            time.sleep(delay)
        payload = r["payload"]
        if a.virtual_clock and payload.startswith("{") and '"last_seen"' in payload:
            try:
                doc = json.loads(payload)
                doc["last_seen"] = (virtual_base + datetime.timedelta(seconds=r["t"] - t0_capture)).isoformat(
                    timespec="milliseconds").replace("+00:00", "Z")
                payload = json.dumps(doc, separators=(",", ":"))
            except ValueError:
                pass
        send(r["topic"], payload, int(r.get("qos", 0)), bool(r.get("retain", False)))
        if i and i % 10000 == 0:
            print(f"{i} sent, capture t={r['t']:.0f}s, wall {time.time() - t0_wall:.0f}s", flush=True)
    time.sleep(2)
    c.close()
    total_n = sum(n for n, _ in stats.values())
    total_b = sum(b for _, b in stats.values())
    print(f"done: {total_n} messages, {total_b} bytes, capture t {t0_capture:.0f}..{rows[-1]['t']:.0f}s, "
          f"wall {time.time() - t0_wall:.0f}s")
    for fam, (n, b) in sorted(stats.items()):
        print(f"  {fam:<14} {n:>7} messages {b:>11} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
