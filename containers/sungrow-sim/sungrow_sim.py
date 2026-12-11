#!/usr/bin/env python3
"""A SIMULATED Sungrow data logger: Modbus TCP server, Python standard library only.

There is no inverter in the lab. This answers like the plant-level registers of a Sungrow logger (unit id 247,
function code 4, "input registers" 8000+), with the register addresses, word orders and scale factors taken from
the vendor's public Modbus protocol as used in Damian's earlier delivery. The values are invented: a clear-sky
day curve with passing clouds, scaled like a ~150 kW commercial rooftop plant, and energy counters that integrate
the simulated power. Nothing here comes from a real site.

Register map (1-based register numbers, as in the vendor's protocol):
  8000      U16      device type code                      (simulated value 0x0705)
  8003-8004 U32 BEW  protocol version                      (high word first)
  8070-8073 U64 BE   current power, W
  8074-8075 U32 LEW  daily generation, 0.1 kWh             (LOW word first)
  8078-8081 U64 BE   lifetime generation, 0.1 kWh
  8090-8091 U32 LEW  daily export, 0.1 kWh
  8094-8095 U32 BEW  total export, 0.1 kWh
  8098-8101 U64 BE   monthly generation, 0.1 kWh
  8102-8105 U64 BE   annual generation, 0.1 kWh
  8106-8109 U64 BE   apparent power, VA
On the wire, Modbus addresses are 0-based: register N is address N-1. Unmapped registers in 8000-8109 read as 0;
anything else, a wrong unit id or another function code answers a Modbus exception.

Environment: SIM_PORT (5020), SIM_UNIT_ID (247), SIM_PEAK_W (150000), SIM_SUNRISE_UTC (8.0), SIM_SUNSET_UTC (16.0),
SIM_SEED (unset = random clouds).
"""
import math
import os
import random
import socketserver
import struct
import threading
import time
from datetime import datetime, timezone

PORT = int(os.environ.get("SIM_PORT", "5020"))
UNIT_ID = int(os.environ.get("SIM_UNIT_ID", "247"))
PEAK_W = float(os.environ.get("SIM_PEAK_W", "150000"))
SUNRISE = float(os.environ.get("SIM_SUNRISE_UTC", "8.0"))
SUNSET = float(os.environ.get("SIM_SUNSET_UTC", "16.0"))
if os.environ.get("SIM_SEED"):
    random.seed(int(os.environ["SIM_SEED"]))

FIRST, LAST = 8000, 8109  # 1-based register window served
regs = [0] * (LAST - FIRST + 1)
lock = threading.Lock()

# Counters in 0.1 kWh, starting from plausible plant totals.
state = {
    "daily": 0.0, "export_daily": 0.0,
    "monthly": 20_000 * 10.0, "annual": 330_000 * 10.0,
    "lifetime": 1_450_000 * 10.0, "export_total": 380_000 * 10.0,
    "day": None, "cloud": 1.0,
}


def put(reg, words):
    for i, w in enumerate(words):
        regs[reg - FIRST + i] = w & 0xFFFF


def u64_be(v):
    v = int(v)
    return [(v >> 48) & 0xFFFF, (v >> 32) & 0xFFFF, (v >> 16) & 0xFFFF, v & 0xFFFF]


def u32_bew(v):
    v = int(v)
    return [(v >> 16) & 0xFFFF, v & 0xFFFF]


def u32_lew(v):
    v = int(v)
    return [v & 0xFFFF, (v >> 16) & 0xFFFF]


def power_now(now):
    h = now.hour + now.minute / 60 + now.second / 3600
    if not SUNRISE < h < SUNSET:
        return 0.0
    sun = math.sin(math.pi * (h - SUNRISE) / (SUNSET - SUNRISE)) ** 1.5
    # clouds drift slowly between 0.35 and 1.0
    state["cloud"] = min(1.0, max(0.35, state["cloud"] + random.uniform(-0.04, 0.04)))
    return round(PEAK_W * sun * state["cloud"], 0)


def tick():
    last = time.time()
    while True:
        now = datetime.now(timezone.utc)
        t = time.time()
        dt = t - last
        last = t
        if state["day"] != now.date():
            if state["day"] is not None and now.day == 1:
                state["monthly"] = 0.0
            state["day"] = now.date()
            state["daily"] = 0.0
            state["export_daily"] = 0.0
        p = power_now(now)
        e = p * dt / 3600 / 1000 * 10  # 0.1 kWh produced in dt
        state["daily"] += e
        state["export_daily"] += e * 0.24  # a quarter of it is exported
        state["monthly"] += e
        state["annual"] += e
        state["lifetime"] += e
        state["export_total"] += e * 0.24
        with lock:
            put(8000, [0x0705])
            put(8003, u32_bew(0x00010002))
            put(8070, u64_be(p))
            put(8074, u32_lew(state["daily"]))
            put(8078, u64_be(state["lifetime"]))
            put(8090, u32_lew(state["export_daily"]))
            put(8094, u32_bew(state["export_total"]))
            put(8098, u64_be(state["monthly"]))
            put(8102, u64_be(state["annual"]))
            put(8106, u64_be(p * 1.02))
        time.sleep(1)


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        sock = self.request
        while True:
            head = self._read(7)
            if not head:
                return
            tid, proto, length, unit = struct.unpack(">HHHB", head)
            pdu = self._read(length - 1)
            if pdu is None:
                return
            fc = pdu[0]

            def reply(body):
                sock.sendall(struct.pack(">HHHB", tid, 0, len(body) + 1, unit) + body)

            if unit != UNIT_ID:
                reply(bytes([fc | 0x80, 0x0B]))  # gateway target device failed to respond
                continue
            if fc not in (3, 4) or len(pdu) < 5:
                reply(bytes([fc | 0x80, 0x01]))  # illegal function
                continue
            addr, qty = struct.unpack(">HH", pdu[1:5])
            first = addr + 1  # 0-based wire address -> 1-based register
            if fc != 4 or qty < 1 or qty > 125 or first < FIRST or first + qty - 1 > LAST:
                reply(bytes([fc | 0x80, 0x02]))  # illegal data address
                continue
            with lock:
                words = regs[first - FIRST:first - FIRST + qty]
            reply(bytes([fc, 2 * qty]) + struct.pack(">%dH" % qty, *words))

    def _read(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.request.recv(n - len(buf))
            if not chunk:
                return None
            buf += chunk
        return buf


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    threading.Thread(target=tick, daemon=True).start()
    print(f"SIMULATED Sungrow logger: Modbus TCP :{PORT}, unit {UNIT_ID}, FC4 registers {FIRST}-{LAST}, peak {PEAK_W:.0f} W", flush=True)
    Server(("0.0.0.0", PORT), Handler).serve_forever()
