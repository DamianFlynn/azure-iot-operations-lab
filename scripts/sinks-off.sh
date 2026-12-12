#!/usr/bin/env bash
# Paid cloud sinks OFF (Event Hubs, Event Grid) and the data flows that use them. Incremental Bicep never deletes.
# The Delta container, schema and the edge-to-delta flow stay (pennies). Bring everything back with:
#   LAB_EVENTHUBS=true LAB_EVENTGRID=true LAB_EG_PROBE_THUMB=<sha256> scripts/deploy.sh cloud-sinks
#   LAB_EVENTHUBS=true LAB_EVENTGRID=true scripts/deploy.sh dataflows        (edge online)
# Role assignments on the namespaces go with them. Flows first, so nothing on the edge points at a deleted endpoint.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
SECONDS=0
I="/subscriptions/$LAB_SUBSCRIPTION_ID/resourceGroups/$LAB_RG/providers/Microsoft.IoTOperations/instances/${AIO_INSTANCE_NAME:-aio-iot-lab-ne}"
# Every flow that names an endpoint deleted below MUST be in this list: a flow left pointing at a missing endpoint makes
# the operator fail to reconcile the whole profile, and NEW flows in it are then never loaded (no error on the flow).
for f in edge-to-eventhubs eventhubs-to-edge edge-to-eventgrid eventgrid-to-edge \
         eventgrid-to-zigbee eventgrid-to-cbus eventgrid-to-cbus-level; do
  "$AZ" resource delete --ids "$I/dataflowProfiles/lab-cloud/dataflows/$f" --api-version 2026-10-01 2>/dev/null && echo "deleted flow $f" || true
done
for e in eventhubs eventgrid; do
  "$AZ" resource delete --ids "$I/dataflowEndpoints/$e" --api-version 2026-10-01 2>/dev/null && echo "deleted endpoint $e" || true
done
for t in Microsoft.EventHub/namespaces Microsoft.EventGrid/namespaces; do
  for id in $("$AZ" resource list -g "$LAB_RG" --resource-type "$t" --query "[].id" -o tsv); do
    "$AZ" resource delete --ids "$id" && echo "deleted ${id##*/}"
  done
done
echo "sinks-off took ${SECONDS}s"
