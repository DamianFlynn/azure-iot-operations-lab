#!/usr/bin/env bash
# Part 10 (house step 5): what happens to a message that does not fit its schema? Three climate messages, built in the
# replay pod from a real one in the capture (same device block, so the dataset lookup matches), published on the
# house-broker stand-in:
#   wrong-type   "temperature": "warm"      (schema: double)
#   missing      no "humidity"               (schema: nullable double)
#   extra        an unknown key "pressure"  (not in the schema, not mapped)
# Then: rows in the climate table before/after (v2, where the flow writes since schema version 2), and what the data flow
# logged. The flow reads the change-only stream, so Node-RED must be running. At the commit of an earlier step:
# TABLE=house-zigbee-climate.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
DEVICE="${DEVICE:-temperature-humidity-01}"; TABLE="${TABLE:-house-zigbee-climate-v2}"
before=$("$root/scripts/house-delta-count.sh" "$TABLE" | awk '{print $2}')
echo "climate rows before: $before"
"$KUBECTL" -n lab-home exec house-sim -- python3 -I -c '
import gzip, json, sys
dev = sys.argv[1]
last = None
for line in gzip.open("/work/replay-24h.jsonl.gz", "rt"):
    r = json.loads(line)
    if r["topic"] == "zigbee2mqtt/" + dev:
        last = json.loads(r["payload"])
cases = []
a = dict(last); a["temperature"] = "warm"; a["humidity"] = 11.1; cases.append(a)            # wrong type
b = dict(last); b.pop("humidity", None); b["temperature"] = 33.3; cases.append(b)            # missing field
c = dict(last); c["pressure"] = 1013; c["temperature"] = 34.4; c["humidity"] = 12.2; cases.append(c)  # extra key
with open("/work/nonconforming.jsonl", "w") as f:
    for i, d in enumerate(cases):
        f.write(json.dumps({"t": float(i * 2), "topic": "zigbee2mqtt/" + dev, "payload": json.dumps(d), "qos": 0, "retain": False}) + "\n")
print("wrote", len(cases), "messages for", dev)
' "$DEVICE"
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
"$KUBECTL" -n lab-home exec house-sim -- python3 -u -I /tools/mqtt_replay.py --host mosquitto.lab-home.svc.cluster.local \
  --virtual-clock --speed 1 /work/nonconforming.jsonl | tail -2
sleep 45
after=$("$root/scripts/house-delta-count.sh" "$TABLE" | awk '{print $2}')
echo "climate rows after: $after (+$((after - before)) of 3 sent)"
echo "== data flow log (house-zigbee-climate) since $since"
"$KUBECTL" -n azure-iot-operations logs aio-dataflow-lab-cloud-0 --since-time="$since" 2>&1 | grep "house-zigbee-climate" |
  grep -vE "Average|CONNACK|Attempting|parameters" | cut -c60-420 | sort | uniq -c | tail -6
