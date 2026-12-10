#!/usr/bin/env bash
# Managed Grafana OFF: the Bicep cannot do this (incremental deployments never delete).
# Grafana's two role assignments go first. Their names are deterministic (guid of scope, Grafana name and
# role), and the next Grafana gets a NEW system identity: an orphaned assignment left behind under the
# same name would make the next grafana-on fail with RoleAssignmentUpdateNotPermitted.
# The Grafana Admin assignment for the operator sits on the Grafana resource and goes with it.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
SECONDS=0
gid=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Dashboard/grafana --query "[0].id" -o tsv)
[ -n "$gid" ] || { echo "no Managed Grafana in $LAB_RG: nothing to do"; exit 0; }
pid=$("$AZ" resource show --ids "$gid" --query identity.principalId -o tsv)
if [ -n "$pid" ]; then
  for id in $("$AZ" role assignment list --all --assignee "$pid" --query "[].id" -o tsv); do
    echo "delete role assignment ${id##*/}"; "$AZ" role assignment delete --ids "$id"
  done
fi
echo "delete ${gid##*/} (about 10 minutes)"
"$AZ" resource delete --ids "$gid"
echo "grafana-off took ${SECONDS}s"
