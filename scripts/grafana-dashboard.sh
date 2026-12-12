#!/usr/bin/env bash
# Import grafana/dashboards/*.json and the AIO health dashboard into Managed Grafana and render panels to PNG, with an Entra token for the
# operator (Grafana Admin from the Bicep). No API key, no service account. The token is never printed.
#   scripts/grafana-dashboard.sh [out-dir]     (needs Grafana on: scripts/grafana-on.sh)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"; out="${1:-$HOME/iot-lab-work/grafana-render}"; mkdir -p "$out"
gid=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Dashboard/grafana --query "[0].id" -o tsv)
[ -n "$gid" ] || { echo "Grafana is off (scripts/grafana-on.sh)" >&2; exit 1; }
ep=$("$AZ" resource show --ids "$gid" --query properties.endpoint -o tsv)
T=$("$AZ" account get-access-token --resource ce34e7e5-485f-4d76-964f-b3d2b16d1e4f --query accessToken -o tsv)
H=(-H "Authorization: Bearer $T" -H "Content-Type: application/json")
ds=$(curl -fsS "${H[@]}" "$ep/api/datasources" | python3 -I -c "import json,sys; print(next(d['uid'] for d in json.load(sys.stdin) if d['type']=='prometheus' and d['name'].startswith('Managed_Prometheus')))")
for f in "$root"/grafana/dashboards/*.json; do
  python3 -I -c "import json,sys; print(json.dumps({'dashboard': json.load(open(sys.argv[1])), 'overwrite': True}))" "$f" |
    curl -fsS "${H[@]}" -X POST --data-binary @- "$ep/api/dashboards/db" | python3 -I -c "import json,sys; d=json.load(sys.stdin); print('imported', d.get('uid'), d.get('status'))"
done
# Learn's curated AIO health dashboard (Azure-Samples/explore-iot-operations, MIT), pinned to a commit and fetched at
# import time rather than copied into this repo. Its two datasource inputs are bound to the workspace's datasources.
AIO_DASH_SHA="${AIO_DASH_SHA:-fd714f05097a3d49ea3036f6c63383778fa35faf}"
am=$(curl -fsS "${H[@]}" "$ep/api/datasources" | python3 -I -c "import json,sys; print(next((d['uid'] for d in json.load(sys.stdin) if d['type']=='grafana-azure-monitor-datasource'), ''))")
tmp=$(mktemp -d); curl -fsSL -o "$tmp/aio.json" \
  "https://raw.githubusercontent.com/Azure-Samples/explore-iot-operations/$AIO_DASH_SHA/samples/observability/grafana-dashboard/aio-observability.json"
python3 -I -c "
import json,sys
d=json.load(open(sys.argv[1]))
print(json.dumps({'dashboard': d, 'overwrite': True, 'inputs': [
  {'name': 'DS_PROMETHEUS', 'type': 'datasource', 'pluginId': 'prometheus', 'value': sys.argv[2]},
  {'name': 'DS_AZURE_MONITOR', 'type': 'datasource', 'pluginId': 'grafana-azure-monitor-datasource', 'value': sys.argv[3]}]}))
" "$tmp/aio.json" "$ds" "$am" | curl -fsS "${H[@]}" -X POST --data-binary @- "$ep/api/dashboards/import" |
  python3 -I -c "import json,sys; d=json.load(sys.stdin); print('imported', d.get('uid'), 'aio', d.get('imported'))"
rm -rf "$tmp"
render() { # dashboard-uid panel-id file-name [extra query]; the renderer returns an occasional 500, so retry
  case "$3" in *${ONLY:-}*) ;; *) return 0 ;; esac   # ONLY=automations renders just those panels (about 30 s each)
  for _ in 1 2 3; do
    code=$(curl -sS -o "$out/$3.png" -w "%{http_code}" "${H[@]}" \
      "$ep/render/d-solo/$1?orgId=1&panelId=$2&width=1000&height=400&from=${FROM:-now-${RANGE:-30m}}&to=${TO:-now}&tz=UTC&var-datasource=$ds${4:-}")
    [ "$code" = 200 ] && break; sleep 5
  done
  echo "render $3: HTTP $code, $(wc -c < "$out/$3.png") bytes, $(file -b "$out/$3.png" | cut -c1-40)"
}
render iotlab-edge-devices 1 edge-devices-temperature "&var-node=All"
render iotlab-edge-devices 2 edge-devices-humidity "&var-node=All"
RANGE=1h render iotlab-solar 1 solar-power "&var-inverter=All"
RANGE=1h render iotlab-solar 2 solar-today "&var-inverter=All"
for p in 103 110 207; do
  RANGE=1h render aio-unified-observability $p aio-panel-$p "&var-DS_PROMETHEUS=$ds&var-cluster=$LAB_CLUSTER&var-namespace=azure-iot-operations"
done
# Parts 9 and 10: the replayed house, every panel in grafana/dashboards/house.json (one per device type, added step by step).
for p in $(python3 -I -c "import json,sys; print(' '.join(str(x['id']) for x in json.load(open(sys.argv[1]))['panels']))" \
             "$root/grafana/dashboards/house.json"); do
  RANGE="${HOUSE_RANGE:-45m}" render iotlab-house "$p" "house-panel-$p"
done
# Akri cameras: CAMERA picks one (default: the simulated camera).
for p in 1 2; do
  RANGE="${CAMERA_RANGE:-45m}" render iotlab-cameras "$p" "${CAMERA:-camera-sim}-panel-$p" "&var-camera=${CAMERA:-camera-sim}"
done
# Automations: what each engine did, against the sensor that made it do so.
for p in 1 2 3 4; do
  RANGE="${RULES_RANGE:-30m}" render iotlab-automations "$p" "automations-panel-$p"
done
# The log panels (Azure Monitor datasource, Container insights tables) query at subscription scope through the
# dashboard's `subscriptionId` textbox. Off by default: their content is raw pod logs, for a private check only.
if [ "${AIO_LOG_PANELS:-}" = 1 ]; then
  sub=$("$AZ" account show --query id -o tsv)   # into Grafana's query string only, never printed
  for p in 111 210 609; do
    RANGE=1h render aio-unified-observability $p aio-log-panel-$p \
      "&var-DS_PROMETHEUS=$ds&var-DS_AZURE_MONITOR=$am&var-cluster=$LAB_CLUSTER&var-namespace=azure-iot-operations&var-subscriptionId=$sub"
  done
fi
unset T
