#!/usr/bin/env bash
# The cloud engine ON (docs/automations.md): Event Hubs + Event Grid, the flows up and down, the Function and its code.
# Billed by the hour while on (about EUR 0.06/h for the two namespaces): scripts/rules-off.sh when the test is done.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"; S="$root/scripts"
export LAB_EVENTHUBS=true LAB_EVENTGRID=true
show() { grep -E '"(state|duration)"|ERROR|error' | head -6; }
echo "== sinks";       "$S/deploy.sh" cloud-sinks 2>&1 | show
echo "== flows";       "$S/deploy.sh" dataflows 2>&1 | show     # the command path down (step 4 of docs/house.md) and the endpoints
echo "== way up";      RULES_CLOUD=true RULES_WASM="${RULES_WASM:-true}" "$S/deploy.sh" rules 2>&1 | show
echo "== function";    "$S/deploy.sh" cloud-rules 2>&1 | show
fn=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Web/sites --query "[?starts_with(name,'func-iotlab-rules')].name | [0]" -o tsv)
zip=$(mktemp -d)/app.zip
(cd "$root/functions/house-rules" && python3 -B -m unittest 2>&1 | tail -1 &&
  python3 -m zipfile -c "$zip" function_app.py rules.py host.json ../../rules/house-rules.json)
echo "== code";        "$AZ" functionapp deployment source config-zip -g "$LAB_RG" -n "$fn" --src "$zip" --query "{status:status, complete:complete}" -o json
"$AZ" functionapp function list -g "$LAB_RG" -n "$fn" --query "[].name" -o tsv | sed 's#.*/#function: #'
