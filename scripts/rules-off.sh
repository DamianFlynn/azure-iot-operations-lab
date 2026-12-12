#!/usr/bin/env bash
# Every rule OFF (docs/automations.md): the graphs, the Function and its storage, the way up and down, and the Node-RED tab.
# Edge online. Flows and graphs go before the endpoints they use (see the trap in sinks-off.sh).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
I="/subscriptions/$LAB_SUBSCRIPTION_ID/resourceGroups/$LAB_RG/providers/Microsoft.IoTOperations/instances/${AIO_INSTANCE_NAME:-aio-iot-lab-ne}"
del() { "$AZ" resource delete --ids "$1" --api-version "$2" 2>/dev/null && echo "deleted ${1##*/}" || true; }
for g in rule-dusk rule-cold rule-wasm rule-cloud-up-dusk; do del "$I/dataflowProfiles/lab-rules/dataflowGraphs/$g" 2026-10-01; done
for f in rule-cold-flow rule-cloud-up-cold; do del "$I/dataflowProfiles/lab-rules/dataflows/$f" 2026-10-01; done
del "$I/dataflowProfiles/lab-rules" 2026-10-01
del "$I/registryEndpoints/lab-acr" 2026-10-01
# Role assignments of identities that disappear don't disappear with them: take them first.
acr=$("$AZ" acr list -g "$LAB_RG" --query "[?starts_with(name,'acriotlab')].id | [0]" -o tsv)
ext=$("$AZ" k8s-extension list -g "$LAB_RG" --cluster-name "$LAB_CLUSTER" --cluster-type connectedClusters \
  --query "[?extensionType=='microsoft.iotoperations'].identity.principalId | [0]" -o tsv)
[ -n "$ext" ] && "$AZ" role assignment delete --assignee "$ext" --role AcrPull --scope "$acr" && echo "deleted AcrPull of the AIO extension" || true
fn=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Web/sites --query "[?starts_with(name,'func-iotlab-rules')].name | [0]" -o tsv)
if [ -n "$fn" ]; then
  pid=$("$AZ" functionapp identity show -g "$LAB_RG" -n "$fn" --query principalId -o tsv)
  ids=$("$AZ" role assignment list --all --assignee "$pid" --query "[].id" -o tsv)
  [ -n "$ids" ] && "$AZ" role assignment delete --ids $ids && echo "deleted the function's role assignments"
  "$AZ" functionapp delete -g "$LAB_RG" -n "$fn" && echo "deleted $fn"
fi
for t in Microsoft.Web/serverfarms Microsoft.Insights/components Microsoft.Storage/storageAccounts; do
  for id in $("$AZ" resource list -g "$LAB_RG" --resource-type "$t" --query "[?contains(name,'iotlab-rules') || starts_with(name,'stiotlabfn')].id" -o tsv); do
    "$AZ" resource delete --ids "$id" >/dev/null && echo "deleted ${id##*/}"
  done
done
# Application Insights adds these two by itself, outside any template.
for id in $("$AZ" resource list -g "$LAB_RG" --query "[?contains(name,'Failure Anomalies - appi-iotlab-rules') || name=='Application Insights Smart Detection'].id" -o tsv | tr ' ' '?'); do
  "$AZ" resource delete --ids "$(echo "$id" | tr '?' ' ')" >/dev/null && echo "deleted ${id##*/}" || true
done
"$root/scripts/sinks-off.sh"
# Node-RED: run without the rules tab (the flows in the repo keep it).
if [ "${KEEP_NODERED_RULES:-}" != 1 ]; then
  python3 -I -c '
import json, sys
flows = json.load(open(sys.argv[1]))
for n in flows:
    if n["type"] == "tab" and n["label"] == "House: rules":
        n["disabled"] = True
print(json.dumps(flows))' "$root/nodered/flows.json" > /tmp/flows-rules-off.json
  "$KUBECTL" -n lab-apps create configmap nodered-flows --from-file=flows.json=/tmp/flows-rules-off.json --dry-run=client -o yaml |
    "$KUBECTL" apply -f - >/dev/null
  rm -f /tmp/flows-rules-off.json
  "$KUBECTL" -n lab-apps rollout restart deploy/node-red >/dev/null
  "$KUBECTL" -n lab-apps rollout status deploy/node-red --timeout=180s | tail -1
  echo "Node-RED: tab 'House: rules' disabled"
fi
