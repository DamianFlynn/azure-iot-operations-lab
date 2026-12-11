#!/usr/bin/env python3
"""Zigbee2MQTT bridge/devices (the retained JSON array) -> a data flow enrichment dataset (JSON lines).

One line per device: {"ieee", "label", "model", "vendor", "deviceClass"}. The class comes from what the device
EXPOSES (the same rule as the Node-RED change-only filter), not from its model, so a new plug model needs no change:
  local_temperature -> trv, power -> plug, humidity -> climate, brightness -> light, else null.
The coordinator (type Coordinator) is skipped.

  z2m_devices_dataset.py bridge-devices.json > devices.jsonl     (or read the document on stdin: -)
  z2m_devices_dataset.py --summary bridge-devices.json            (counts per class only)
"""
import argparse
import collections
import json
import sys


def props(e, acc):
    if isinstance(e, dict):
        if e.get("property"):
            acc.add(e["property"])
        for f in e.get("features") or []:
            props(f, acc)
    return acc


def device_class(d):
    p = set()
    for e in (d.get("definition") or {}).get("exposes") or []:
        props(e, p)
    for prop, cls in (("local_temperature", "trv"), ("power", "plug"), ("humidity", "climate"), ("brightness", "light")):
        if prop in p:
            return cls
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file", help="bridge/devices JSON document, or - for stdin")
    ap.add_argument("--summary", action="store_true")
    a = ap.parse_args()
    doc = json.load(sys.stdin if a.file == "-" else open(a.file))
    rows = []
    for d in doc:
        if d.get("type") == "Coordinator":
            continue
        defn = d.get("definition") or {}
        rows.append({"ieee": d.get("ieee_address"), "label": d.get("friendly_name"), "model": defn.get("model"),
                     "vendor": defn.get("vendor"), "deviceClass": device_class(d)})
    if a.summary:
        for cls, n in sorted(collections.Counter(r["deviceClass"] or "none" for r in rows).items()):
            print(f"{cls:<8} {n}")
        return 0
    for r in rows:
        print(json.dumps(r, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
