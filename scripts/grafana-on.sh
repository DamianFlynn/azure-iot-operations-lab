#!/usr/bin/env bash
# Managed Grafana ON for a screenshot session (Standard, about EUR 0.90/day while it exists).
#  1. monitoring layer with deployManagedGrafana=true: Grafana (IVS module), Grafana Admin for the
#     operator, Monitoring Data Reader on the Azure Monitor workspace and Monitoring Reader on the RG
#     for Grafana's system identity;
#  2. the Azure Monitor workspace link (grafanaIntegrations), a PATCH, because the IVS 0.2.0 module does
#     not expose that property (docs/module-sources.md, gaps). Run this script again after any
#     monitoring deploy with Grafana on: a PUT without the property drops the link.
# Measured 2026-12-10: about 6 minutes on, about 10 minutes off (grafana-off.sh). The endpoint URL is the
# same after a recreate (same name, resource group and subscription). The built-in dashboards (73: Azure
# Monitor, Azure Managed Prometheus, ...) come back by themselves; the Managed_Prometheus data source comes
# back with the link. Anything made INSIDE Grafana (own dashboards, folders, alert rules, service accounts)
# is lost with the resource: keep dashboards as JSON in the repo and import them after this script.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
SECONDS=0
LAB_GRAFANA=true "$(dirname "$0")/deploy.sh" monitoring
gid=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Dashboard/grafana --query "[0].id" -o tsv)
amw=$("$AZ" resource show -g "$LAB_RG" -n amw-iot-lab-ne --resource-type Microsoft.Monitor/accounts --query id -o tsv)
[ -n "$gid" ] && [ -n "$amw" ] || { echo "Grafana or workspace not found" >&2; exit 1; }
url="https://management.azure.com${gid}?api-version=2023-09-01"
# The PATCH is asynchronous and returns no body: poll until the link is visible.
"$AZ" rest --method patch --url "$url" -o none \
  --body "{\"properties\":{\"grafanaIntegrations\":{\"azureMonitorWorkspaceIntegrations\":[{\"azureMonitorWorkspaceResourceId\":\"$amw\"}]}}}"
q="{state:properties.provisioningState, endpoint:properties.endpoint, linked:properties.grafanaIntegrations.azureMonitorWorkspaceIntegrations[0].azureMonitorWorkspaceResourceId}"
for _ in $(seq 1 60); do
  out=$("$AZ" rest --method get --url "$url" --query "$q" -o json)
  echo "$out" | grep -q '"state": "Succeeded"' && echo "$out" | grep -q "amw-iot-lab-ne" && break; sleep 10
done
echo "$out" | sed -E 's#/subscriptions/[^/]+/#/subscriptions/<sub>/#'
echo "$out" | grep -q "amw-iot-lab-ne" || { echo "workspace link not visible after 10 minutes" >&2; exit 1; }
echo "grafana-on took ${SECONDS}s"
