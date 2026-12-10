#!/usr/bin/env bash
# Install msi-acrpull (MCR image, chart from the GitHub tag) and prove a pod pulls from the lab ACR.
# Needs kubectl access: scripts/arcssh.sh -N -L 16443:127.0.0.1:6443 &
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
ACRPULL_VERSION="${ACRPULL_VERSION:-v1.31.4}"
WORK="$HOME/iot-lab-work"; export KUBECONFIG="${KUBECONFIG:-$WORK/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$WORK/home/.azure/kubectl-client/kubectl}"
HELM="${HELM:-$(ls $WORK/home/.azure/helm/*/*/helm 2>/dev/null | head -1)}"
SRC="$WORK/src/msi-acrpull-$ACRPULL_VERSION"
[ -d "$SRC" ] || git -c advice.detachedHead=false clone -q --depth 1 --branch "$ACRPULL_VERSION" https://github.com/Azure/msi-acrpull "$SRC"
# The chart ships an unconditional PodMonitor (Prometheus Operator CRD), which K3s doesn't have:
# "no matches for kind PodMonitor". Drop that one template from the local copy.
rm -f "$SRC/config/helm/templates/podmonitor.yaml"
"$HELM" upgrade --install acrpull "$SRC/config/helm" --set image="mcr.microsoft.com/aks/msi-acrpull:$ACRPULL_VERSION" --wait --timeout 5m
"$KUBECTL" get pods -n acrpull
export ACR_SERVER=$("$AZ" acr list -g "$LAB_RG" --query "[?starts_with(name,'acriotlab')].loginServer | [0]" -o tsv)
export PULL_CLIENT_ID=$("$AZ" identity show -g "$LAB_RG" -n id-iot-lab-acrpull --query clientId -o tsv)
export TENANT_ID="$LAB_TENANT_ID"
envsubst < "$(dirname "$0")/../k8s/registry-pull/pull-binding.yaml" | "$KUBECTL" apply -f -
# The pod must be admitted AFTER the binding has put its pull secret on the service account.
for _ in $(seq 1 30); do
  "$KUBECTL" -n lab-apps get sa acr-pull -o jsonpath='{.imagePullSecrets[*].name}' | grep -q . && break; sleep 2
done
envsubst < "$(dirname "$0")/../k8s/registry-pull/test-pod.yaml" | "$KUBECTL" apply -f -
"$KUBECTL" -n lab-apps wait --for=condition=Ready pod/hello-edge --timeout=120s
