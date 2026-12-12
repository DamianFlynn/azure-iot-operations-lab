#!/usr/bin/env bash
# One day through every engine in 24 minutes, for the Grafana panels (docs/automations.md): a REPLAYED room temperature and
# a SYNTHETIC light level (tools/rules_day.py). The day starts at 21:00 with every light already switched on by its rule.
#   HOUSE_SAMPLES=<capture dir> scripts/house-replay.sh setup && scripts/rules-day.sh [speed]
# The cloud engine refuses old readings, and a compressed day is nothing but old readings: raise its limit for the run
# (az functionapp config appsettings set ... MAX_READING_AGE_S=10000000) and put it back afterwards.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"; speed="${1:-60}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
pod() { "$KUBECTL" -n lab-home exec -i house-sim -- "$@"; }
"$root/scripts/rules-bench.sh" push
for f in tools/rules_day.py tools/mqtt_replay.py; do pod sh -c "cat > /work/$(basename "$f")" < "$root/$f"; done
pod python3 -I /work/rules_day.py --rules /work/house-rules.json --capture /work/replay-24h.jsonl.gz --out /work/rules-day.jsonl < /dev/null
E="${ENGINES:-nodered,flow,graph,wasm,cloud}"
for s in "somebody switches it off" "bright: re-arm" "dark after dusk" "warm room"; do
  "$root/scripts/rules-bench.sh" --engines "$E" --only-step "$s" --quiet 4 --timeout 8 | grep "r1 " || true
done
yesterday=$(date -u -v-1d +%Y-%m-%d 2>/dev/null || date -u -d yesterday +%Y-%m-%d)
pod sh -c "nohup python3 -u -I /work/mqtt_replay.py --host mosquitto.lab-home.svc.cluster.local --client-id lab-rules-day \
  --virtual-clock --clock-base ${yesterday}T21:00:00Z --speed $speed /work/rules-day.jsonl > /work/rules-day.log 2>&1 &" < /dev/null
echo "started $(date -u +%H:%M:%S); follow: kubectl -n lab-home logs house-sim --since=1m"
