#!/usr/bin/env bash
# Import grafana/dashboards/*.json into Managed Grafana and render panels to PNG, with an Entra token for the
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
for p in 1 2; do
  code=$(curl -sS -o "$out/edge-devices-panel-$p.png" -w "%{http_code}" "${H[@]}" \
    "$ep/render/d-solo/iotlab-edge-devices?orgId=1&panelId=$p&width=1000&height=400&from=now-30m&to=now&tz=UTC&var-datasource=$ds&var-node=All")
  echo "render panel $p: HTTP $code, $(wc -c < "$out/edge-devices-panel-$p.png") bytes, $(file -b "$out/edge-devices-panel-$p.png" | cut -c1-40)"
done
unset T
