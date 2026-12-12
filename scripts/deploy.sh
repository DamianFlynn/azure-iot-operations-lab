#!/usr/bin/env bash
# what-if, then deploy, one layer at a time:  deploy.sh <layer> [--what-if-only]  (layers: see usage below)
# Secrets and personal values come from the environment at run time, never from the repo:
#   LAB_SSH_SOURCE_IP   public IP allowed to SSH (empty = no inbound rule)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
layer="$1"; mode="${2:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
case "$layer" in
  landing-zone)
    args=(deployment sub --location "$LAB_LOCATION" --name "lz-$stamp"
          --template-file "$root/infra/landing-zone/main.bicep") ;;
  lab)
    oid=$("$AZ" ad signed-in-user show --query id -o tsv)
    args=(deployment group --resource-group "$LAB_RG" --name "lab-$stamp"
          --template-file "$root/infra/lab/main.bicep"
          --parameters vaultAdminPrincipalId="$oid"
                       sshPublicKey="$(cat "$LAB_SSH_KEY.pub")"
                       sshAllowedSourceIp="${LAB_SSH_SOURCE_IP:-}"
                       vmSize="${LAB_VM_SIZE:-Standard_D8s_v5}"
                       attachPublicIp="${LAB_ATTACH_PUBLIC_IP:-true}") ;;
  arc-ssh)
    args=(deployment group --resource-group "$LAB_RG" --name "arc-ssh-$stamp"
          --template-file "$root/infra/lab/arc-ssh.bicep"
          --parameters arcMachineName="$LAB_ARC_MACHINE"
                       entraSshAdminPrincipalId="$("$AZ" ad signed-in-user show --query id -o tsv)") ;;
  monitoring)
    args=(deployment group --resource-group "$LAB_RG" --name "mon-$stamp"
          --template-file "$root/infra/monitoring/main.bicep"
          --parameters arcMachineName="$LAB_ARC_MACHINE" deployManagedGrafana="${LAB_GRAFANA:-false}"
                       operatorPrincipalId="$("$AZ" ad signed-in-user show --query id -o tsv)") ;;
  aio-deps)
    args=(deployment group --resource-group "$LAB_RG" --name "aio-deps-$stamp"
          --template-file "$root/infra/aio/main.bicep") ;;
  broker-external)
    # Needs the ConfigMap from scripts/broker-pki.sh first, and the edge online (custom-location writes).
    args=(deployment group --resource-group "$LAB_RG" --name "broker-ext-$stamp"
          --template-file "$root/infra/aio/broker-external.bicep") ;;
  cloud-sinks)
    # Paid parts only when asked: LAB_EVENTHUBS=true / LAB_EVENTGRID=true (then scripts/sinks-off.sh after).
    # LAB_EG_PROBE_THUMB: SHA-256 thumbprint of the Event Grid test client certificate (scripts/eventgrid-probe-cert.sh).
    args=(deployment group --resource-group "$LAB_RG" --name "sinks-$stamp"
          --template-file "$root/infra/cloud-sinks/main.bicep"
          --parameters operatorPrincipalId="$("$AZ" ad signed-in-user show --query id -o tsv)"
                       deployEventHubs="${LAB_EVENTHUBS:-false}" deployEventGrid="${LAB_EVENTGRID:-false}"
                       eventGridProbeThumbprint="${LAB_EG_PROBE_THUMB:-}") ;;
  dataflows)
    # Needs the edge online; the switches must match the cloud-sinks layer.
    args=(deployment group --resource-group "$LAB_RG" --name "dataflows-$stamp"
          --template-file "$root/infra/aio/dataflows.bicep"
          --parameters enableEventHubs="${LAB_EVENTHUBS:-false}" enableEventGrid="${LAB_EVENTGRID:-false}") ;;
  cameras)
    # Akri connector templates, the simulated camera and its assets. Edge online, `az iot ops enable-rsync` once,
    # and the claim in k8s/camera-sim/media-pvc.yaml applied.
    args=(deployment group --resource-group "$LAB_RG" --name "cameras-$stamp"
          --template-file "$root/infra/aio/cameras.bicep") ;;
  rules)
    # The house rules as data flow graphs (docs/automations.md). Edge online. Off again: scripts/rules-off.sh.
    ext=$("$AZ" k8s-extension list -g "$LAB_RG" --cluster-name "$LAB_CLUSTER" --cluster-type connectedClusters \
      --query "[?extensionType=='microsoft.iotoperations'].name | [0]" -o tsv)
    [ -n "$ext" ] || { echo "no Azure IoT Operations extension on $LAB_CLUSTER (scripts/aio-deploy.sh)" >&2; exit 1; }
    args=(deployment group --resource-group "$LAB_RG" --name "rules-$stamp"
          --template-file "$root/infra/aio/rules.bicep"
          --parameters aioExtensionName="$ext" enableGraph="${RULES_GRAPH:-true}" enableWasm="${RULES_WASM:-false}"
                       enableCloudUp="${RULES_CLOUD:-false}" wasmTag="${RULES_WASM_TAG:-0.1.1}") ;;
  cloud-rules)
    # The house rules in an Azure Function. Event Hubs and Event Grid on first; the code goes up with scripts/rules-cloud-on.sh.
    args=(deployment group --resource-group "$LAB_RG" --name "cloud-rules-$stamp"
          --template-file "$root/infra/cloud-rules/main.bicep" --parameters logAnalyticsName="${LAB_LAW:-law-iot-lab-ne}"
                       maxAgeSeconds="${MAX_AGE:-30}") ;;
  registry)
    issuer=$("$AZ" connectedk8s show -g "$LAB_RG" -n "$LAB_CLUSTER" --query oidcIssuerProfile.issuerUrl -o tsv)
    args=(deployment group --resource-group "$LAB_RG" --name "reg-$stamp"
          --template-file "$root/infra/registry/main.bicep"
          --parameters clusterOidcIssuerUrl="$issuer") ;;
  ci)
    args=(deployment sub --location "$LAB_LOCATION" --name "ci-$stamp"
          --template-file "$root/infra/ci/main.bicep"
          --parameters githubRepository="${GITHUB_REPOSITORY:?set GITHUB_REPOSITORY=owner/repo}"
                       githubOwnerId="${GITHUB_OWNER_ID:-}" githubRepositoryId="${GITHUB_REPOSITORY_ID:-}") ;;
  *) echo "usage: $0 landing-zone|lab|arc-ssh|monitoring|aio-deps|broker-external|dataflows|cameras|rules|cloud-rules|cloud-sinks|registry|ci [--what-if-only]" >&2; exit 2 ;;
esac
echo "== what-if $layer ($stamp)"
"$AZ" "${args[0]}" "${args[1]}" what-if "${args[@]:2}" 2>&1 | sed -e "s/\x1b\[[0-9;]*m//g" || true
[ "$mode" = "--what-if-only" ] && exit 0
echo "== create $layer ($stamp)"
"$AZ" "${args[0]}" "${args[1]}" create "${args[@]:2}" --query "{state:properties.provisioningState, outputs:properties.outputs, duration:properties.duration}" -o json
