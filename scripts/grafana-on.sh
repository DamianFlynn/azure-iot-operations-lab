#!/usr/bin/env bash
# Managed Grafana ON for a screenshot session (Standard, about EUR 0.90/day while it exists).
#  1. monitoring layer with deployManagedGrafana=true: Grafana (IVS module), Grafana Admin for the
#     operator, Monitoring Data Reader on the Azure Monitor workspace and Monitoring Reader on the RG
#     for Grafana's system identity;
#  2. the Azure Monitor workspace link (grafanaIntegrations), a PATCH, because the IVS 0.2.0 module does
#     not expose that property (docs/module-sources.md, gaps). Run this script again after any
#     monitoring deploy with Grafana on: a PUT without the property drops the link.
# Dashboards are NOT restored: Grafana's own database goes with the resource. Keep dashboards as JSON
# in the repo and import them, or rebuild them from the Prometheus data, which lives in the workspace.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
SECONDS=0
LAB_GRAFANA=true "$(dirname "$0")/deploy.sh" monitoring
gid=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Dashboard/grafana --query "[0].id" -o tsv)
amw=$("$AZ" resource show -g "$LAB_RG" -n amw-iot-lab-ne --resource-type Microsoft.Monitor/accounts --query id -o tsv)
[ -n "$gid" ] && [ -n "$amw" ] || { echo "Grafana or workspace not found" >&2; exit 1; }
"$AZ" rest --method patch --url "https://management.azure.com${gid}?api-version=2023-09-01" \
  --body "{\"properties\":{\"grafanaIntegrations\":{\"azureMonitorWorkspaceIntegrations\":[{\"azureMonitorWorkspaceResourceId\":\"$amw\"}]}}}" \
  --query "{state:properties.provisioningState, endpoint:properties.endpoint, linked:length(properties.grafanaIntegrations.azureMonitorWorkspaceIntegrations)}" -o json
echo "grafana-on took ${SECONDS}s"
