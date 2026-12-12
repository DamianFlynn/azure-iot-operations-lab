#!/usr/bin/env bash
# A device being controlled: eight synthetic hours in 24 minutes with a SIMULATED room that warms up when its valve opens
# (tools/rules_room.py), for panels 3 and 4 of grafana/dashboards/automations.json (docs/automations.md).
#   scripts/house-replay.sh setup && scripts/node-red.sh && scripts/rules-room.sh
# Only Node-RED is needed. Another engine: ENGINE=graph scripts/rules-room.sh (the panels show light-01 and valve 01).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
pod() { "$KUBECTL" -n lab-home exec -i house-sim -- "$@"; }
"$root/scripts/rules-bench.sh" push
for f in tools/rules_day.py tools/rules_room.py; do pod sh -c "cat > /work/$(basename "$f")" < "$root/$f"; done
# Every command once before it starts: a Prometheus counter can't show the step from "not there" to 1.
for s in "somebody switches it off" "bright: re-arm" "warm room" "dark after dusk" "somebody switches it off" "bright: re-arm" \
         "cold room" "warm: back to low"; do
  "$root/scripts/rules-bench.sh" --engines "${ENGINE:-nodered}" --only-step "$s" --quiet 2 --timeout 8 | grep "r1 " || true
done
sleep 75   # two scrapes, so the counters are in the workspace
pod sh -c "nohup python3 -u -B /work/rules_room.py --rules /work/house-rules.json --engine ${ENGINE:-nodered} ${ROOM_ARGS:-} \
  > /work/rules-room.log 2>&1 &" < /dev/null
echo "started $(date -u +%H:%M:%S); follow: kubectl -n lab-home exec house-sim -- cat /work/rules-room.log"
