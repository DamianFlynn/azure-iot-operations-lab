#!/usr/bin/env bash
# Part 3: deploy Azure IoT Operations (Standard) with secure settings, from the operator host.
# Learn "Deploy Azure IoT Operations by using Azure CLI" and "Deploy to a production cluster" (both updated
# 2026-11-17) + "Enable secure settings" (updated 2026-11-11), read 2026-12-10.
# Dependencies (storage, schema registry, ADR namespace, identities) come from infra/aio/main.bicep.
# kubectl access (needed by `check` and the restart) goes through an Arc SSH tunnel: no inbound port.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
WORK="$HOME/iot-lab-work"; export KUBECONFIG="$WORK/kube/k3s-edge01.yaml"
AIO_INSTANCE_NAME="${AIO_INSTANCE_NAME:-aio-iot-lab-ne}"
CUSTOM_LOCATION_NAME="${CUSTOM_LOCATION_NAME:-cl-iot-lab-edge01}"
SR_ID=$("$AZ" iot ops schema registry show --name sr-iot-lab-ne --resource-group "$LAB_RG" --query id -o tsv)
NS_ID=$("$AZ" iot ops ns show --name adr-iot-lab-ne --resource-group "$LAB_RG" --query id -o tsv)
KV_ID=$("$AZ" keyvault list --resource-group "$LAB_RG" --query "[?starts_with(name,'kv-iotlab-')].id | [0]" -o tsv)
MI_SECRETS=$("$AZ" identity show --name id-iot-lab-aio-secrets --resource-group "$LAB_RG" --query id -o tsv)
MI_CLOUD=$("$AZ" identity show --name id-iot-lab-aio-cloud --resource-group "$LAB_RG" --query id -o tsv)
[ -n "$SR_ID" ] && [ -n "$NS_ID" ] || { echo "dependency lookup empty" >&2; exit 1; }

step() { echo; echo "== $1 ($(date -u +%T))"; SECONDS=0; }
done_() { echo "-- took ${SECONDS}s"; }

step init
"$AZ" iot ops init --subscription "$LAB_SUBSCRIPTION_ID" --resource-group "$LAB_RG" --cluster "$LAB_CLUSTER" --no-progress
done_

step "create (sku Standard)"
"$AZ" iot ops create --subscription "$LAB_SUBSCRIPTION_ID" --resource-group "$LAB_RG" --cluster "$LAB_CLUSTER" \
  --name "$AIO_INSTANCE_NAME" --custom-location "$CUSTOM_LOCATION_NAME" \
  --sr-resource-id "$SR_ID" --ns-resource-id "$NS_ID" \
  --sku Standard --description "Blog lab: Azure IoT Operations series" \
  --tags purpose=blog-lab series=azure-iot-operations expires=2027-03-05 --no-progress
done_

step "secretsync enable"
"$AZ" iot ops secretsync enable --instance "$AIO_INSTANCE_NAME" --resource-group "$LAB_RG" \
  --mi-user-assigned "$MI_SECRETS" --kv-resource-id "$KV_ID"
done_

step "identity assign (cloud connections)"
"$AZ" iot ops identity assign --name "$AIO_INSTANCE_NAME" --resource-group "$LAB_RG" --mi-user-assigned "$MI_CLOUD"
done_

step "restart schema registry"
KUBECTL="$WORK/home/.azure/kubectl-client/kubectl"
"$KUBECTL" rollout restart statefulset adr-schema-registry -n azure-iot-operations
"$KUBECTL" rollout status statefulset adr-schema-registry -n azure-iot-operations --timeout=300s
done_

step show
"$AZ" iot ops show --name "$AIO_INSTANCE_NAME" --resource-group "$LAB_RG" -o json
done_
