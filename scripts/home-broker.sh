#!/usr/bin/env bash
# Part 5: the house broker stand-in (Mosquitto), bridged to the AIO broker, from the operator host.
#  1. PKI: home-bridge client certificate from the lab device CA (scripts/broker-pki.sh).
#  2. The bridge secret, then the manifests in k8s/home-broker (envsubst).
# Private keys stay in $PKI on the operator host and in the two secrets; nothing goes to the repository.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
OPENSSL="${OPENSSL:-openssl}"
"$root/scripts/broker-pki.sh"

export NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"

"$KUBECTL" get ns lab-home >/dev/null 2>&1 || "$KUBECTL" create ns lab-home
"$KUBECTL" -n lab-home create secret generic home-bridge-aio --from-file=ca.pem="$PKI/aio-ca.pem" \
  --from-file=tls.crt="$PKI/home-bridge.pem" --from-file=tls.key="$PKI/home-bridge.key" \
  --dry-run=client -o yaml | "$KUBECTL" apply -f -
envsubst '${NODE_IP}' < "$root/k8s/home-broker/mosquitto.yaml" | "$KUBECTL" apply -f -
"$KUBECTL" -n lab-home rollout restart deploy/mosquitto >/dev/null 2>&1 || true
"$KUBECTL" -n lab-home rollout status deploy/mosquitto --timeout=180s
"$KUBECTL" apply -f "$root/k8s/home-broker/esp32-sim.yaml"
"$KUBECTL" -n lab-home rollout status deploy/esp32-sim --timeout=180s
