#!/usr/bin/env python3
"""Learn a Zigbee2MQTT device type's schema from two sources, and show where they disagree.

  1. What the devices DECLARE: the `exposes` definitions in the retained bridge/devices document (property, type,
     unit, range, access). This is what Zigbee2MQTT itself uses to build Home Assistant entities.
  2. What the devices SEND: the keys and JSON types seen in captured messages.

  z2m_schema_learn.py bridge-devices.json replay.jsonl.gz --cls climate
  z2m_schema_learn.py bridge-devices.json replay.jsonl.gz --cls light --max-messages 50000

Device type as in tools/z2m_devices_dataset.py (from exposes: local_temperature -> trv, power -> plug, humidity ->
climate, brightness -> light). Output: one line per property: declared type/unit/access, seen count and JSON type,
and a flag: "declared, never sent", "sent, not declared", or a type mismatch. Keys every message carries
(device, last_seen, linkquality...) are listed as Zigbee2MQTT's envelope.
"""
import argparse
import collections
import gzip
import json
import sys

sys.path.insert(0, __import__("os").path.dirname(__file__))
from z2m_devices_dataset import device_class  # noqa: E402

JSON_OF = {"numeric": "number", "binary": "string|bool", "enum": "string", "text": "string", "composite": "object",
           "list": "array"}


def walk(e, out):
    if not isinstance(e, dict):
        return
    if e.get("property"):
        out.setdefault(e["property"], e)
    for f in e.get("features") or []:
        walk(f, out)


def jtype(v):
    return ("number" if isinstance(v, (int, float)) and not isinstance(v, bool) else "bool" if isinstance(v, bool)
            else "string" if isinstance(v, str) else "object" if isinstance(v, dict) else "array"
            if isinstance(v, list) else "null")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("devices")
    ap.add_argument("replay")
    ap.add_argument("--cls", required=True)
    ap.add_argument("--max-messages", type=int, default=0)
    a = ap.parse_args()

    devices = [d for d in json.load(open(a.devices)) if device_class(d) == a.cls]
    names = {d["friendly_name"] for d in devices}
    declared = {}
    for d in devices:
        for e in (d.get("definition") or {}).get("exposes") or []:
            walk(e, declared)
    models = collections.Counter((d.get("definition") or {}).get("model") for d in devices)

    seen, types, n = collections.Counter(), collections.defaultdict(collections.Counter), 0
    op = gzip.open if a.replay.endswith(".gz") else open
    with op(a.replay, "rt") as f:
        for line in f:
            r = json.loads(line)
            p = r["topic"].split("/")
            if len(p) != 2 or p[1] not in names:
                continue
            try:
                doc = json.loads(r["payload"])
            except ValueError:
                continue
            n += 1
            for k, v in doc.items():
                seen[k] += 1
                types[k][jtype(v)] += 1
            if a.max_messages and n >= a.max_messages:
                break

    print(f"type {a.cls}: {len(devices)} devices, models {dict(models)}; {n} messages read")
    print(f"{'property':<32} {'declared':<22} {'unit':<6} {'access':<6} {'sent in':>8}  {'sent as':<14} note")
    envelope = {"device", "last_seen", "linkquality", "update", "update_available"}
    for k in sorted(set(declared) | set(seen)):
        e = declared.get(k)
        dt = f"{e['type']}" + (f" {e.get('value_min')}..{e.get('value_max')}" if e and 'value_min' in e else "") if e else "-"
        unit = (e or {}).get("unit", "") or ""
        acc = str((e or {}).get("access", "")) if e else ""
        sent = types.get(k)
        sent_as = "/".join(sorted(sent)) if sent else "-"
        note = ""
        if k in envelope and not e:
            note = "envelope (every message)"
        elif e and not seen[k]:
            note = "declared, never sent"
        elif seen[k] and not e:
            note = "sent, not declared"
        elif e and sent and JSON_OF.get(e["type"], "?").split("|")[0] not in sent and not (
                e["type"] == "binary" and ("bool" in sent or "string" in sent)):
            note = f"type mismatch: declared {e['type']}"
        print(f"{k:<32} {dt:<22} {unit:<6} {acc:<6} {seen[k]:>8}  {sent_as:<14} {note}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
