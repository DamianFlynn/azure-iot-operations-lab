#!/usr/bin/env bash
# Part 10 (house step 5): the two non-device message types, proven with SYNTHETIC messages (the 24 h capture holds no
# bridge/event at all, and its availability messages are only the retained "online" snapshot at t=0):
#   zigbee2mqtt/<device>/availability   {"state":"offline"} then {"state":"online"} 4 s later (retained, as Zigbee2MQTT does)
#   zigbee2mqtt/bridge/event            {"type":"device_announce","data":{...}} for the same device (its address is read
#                                        from the retained bridge/devices document in the pod; nothing is printed)
# Published on the house-broker stand-in; then rows before/after in both tables.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
DEVICE="${DEVICE:-thermostat-trv-01}"
count() { "$root/scripts/house-delta-count.sh" "$1" | awk '{print $2}'; }
a0=$(count house-zigbee-availability); e0=$(count house-zigbee-bridge-event)
echo "before: availability $a0, bridge-event $e0"
"$KUBECTL" -n lab-home exec house-sim -- python3 -I -c '
import json, sys
dev = sys.argv[1]
ieee = next(d["ieee_address"] for d in json.load(open("/work/bridge-devices.json")) if d.get("friendly_name") == dev)
msgs = [
    (0.0, "zigbee2mqtt/" + dev + "/availability", {"state": "offline"}, True),
    (2.0, "zigbee2mqtt/bridge/event", {"type": "device_announce", "data": {"friendly_name": dev, "ieee_address": ieee}}, False),
    (4.0, "zigbee2mqtt/" + dev + "/availability", {"state": "online"}, True),
]
with open("/work/events.jsonl", "w") as f:
    for t, topic, p, retain in msgs:
        f.write(json.dumps({"t": t, "topic": topic, "payload": json.dumps(p), "qos": 0, "retain": retain}) + "\n")
print("wrote", len(msgs), "messages for", dev)
' "$DEVICE"
"$KUBECTL" -n lab-home exec house-sim -- python3 -u -I /tools/mqtt_replay.py --host mosquitto.lab-home.svc.cluster.local \
  --speed 1 /work/events.jsonl | tail -2
sleep 45
a1=$(count house-zigbee-availability); e1=$(count house-zigbee-bridge-event)
echo "after:  availability $a1 (+$((a1 - a0)) of 2 sent), bridge-event $e1 (+$((e1 - e0)) of 1 sent)"
