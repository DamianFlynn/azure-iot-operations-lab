#!/usr/bin/env bash
# The SIMULATED camera (docs/akri-cameras.md): image built in the lab registry, then k8s/camera-sim.
# Needs kubectl through the Arc tunnel and the registry-pull set-up (scripts/registry-pull.sh).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
export CAMERA_SIM_TAG="${CAMERA_SIM_TAG:-0.1.2}"
"$root/scripts/acr-build.sh" "$root/containers/camera-sim" lab/camera-sim "$CAMERA_SIM_TAG"
export ACR_SERVER=$("$AZ" acr list -g "$LAB_RG" --query "[?starts_with(name,'acriotlab')].loginServer | [0]" -o tsv)
envsubst '${ACR_SERVER} ${CAMERA_SIM_TAG}' < "$root/k8s/camera-sim/camera-sim.yaml" | "$KUBECTL" apply -f -
# The pod must start after the binding has put its pull secret on the service account.
for _ in $(seq 1 30); do
  case "$("$KUBECTL" -n lab-apps get sa acr-pull -o jsonpath='{.imagePullSecrets[*].name}')" in *camera-sim*) break ;; esac; sleep 2
done
"$KUBECTL" -n lab-apps rollout restart deploy/camera-sim >/dev/null
"$KUBECTL" -n lab-apps rollout status deploy/camera-sim --timeout=240s
