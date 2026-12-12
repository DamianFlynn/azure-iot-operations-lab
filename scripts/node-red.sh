#!/usr/bin/env bash
# Part 7/8: Node-RED + the SIMULATED Sungrow logger on the cluster, from the operator host.
#  1. client certificates CN=nodered and CN=telegraf from the lab device CA (scripts/broker-pki.sh);
#  2. both images built in the lab registry with ACR Tasks (no local Docker);
#  3. secrets: Node-RED admin login (random, kept in $PKI/nodered-admin.txt on the operator host only), the X.509
#     client certificates for Node-RED (lab-apps) and Telegraf (lab-home);
#  4. the flows (nodered/flows.json) as ConfigMap nodered-flows, then k8s/node-red and k8s/device-metrics.
# Needs the broker-external layer deployed first (roles gateway and metrics) and kubectl through the Arc tunnel.
# Editor: kubectl -n lab-apps port-forward svc/node-red 1880:1880, then http://localhost:1880 (user/password above).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
export NODE_RED_TAG="${NODE_RED_TAG:-4.1.18-lab3}" RULE_STORE="${RULE_STORE:-disk}" SIM_TAG="${SIM_TAG:-0.1.0}"

"$root/scripts/broker-pki.sh"
"$root/scripts/acr-build.sh" "$root/containers/node-red" lab/node-red "$NODE_RED_TAG"
"$root/scripts/acr-build.sh" "$root/containers/sungrow-sim" lab/sungrow-sim "$SIM_TAG"
export ACR_SERVER=$("$AZ" acr list -g "$LAB_RG" --query "[?starts_with(name,'acriotlab')].loginServer | [0]" -o tsv)

apply_secret() { "$KUBECTL" "$@" --dry-run=client -o yaml | "$KUBECTL" apply -f - >/dev/null; }
if [ ! -f "$PKI/nodered-admin.txt" ]; then
  (umask 077; printf 'user=admin\npassword=%s\ncredentialSecret=%s\n' "$(openssl rand -base64 18)" "$(openssl rand -hex 32)" > "$PKI/nodered-admin.txt")
fi
pw=$(sed -n 's/^password=//p' "$PKI/nodered-admin.txt"); cs=$(sed -n 's/^credentialSecret=//p' "$PKI/nodered-admin.txt")
apply_secret -n lab-apps create secret generic nodered-admin --from-literal=user=admin \
  --from-literal=password="$pw" --from-literal=credentialSecret="$cs"
unset pw cs
apply_secret -n lab-apps create secret generic nodered-x509 --from-file=ca.pem="$PKI/aio-ca.pem" \
  --from-file=tls.crt="$PKI/nodered.pem" --from-file=tls.key="$PKI/nodered.key"
apply_secret -n lab-home create secret generic telegraf-x509 --from-file=ca.pem="$PKI/aio-ca.pem" \
  --from-file=tls.crt="$PKI/telegraf.pem" --from-file=tls.key="$PKI/telegraf.key"
apply_secret -n lab-apps create configmap nodered-flows --from-file=flows.json="$root/nodered/flows.json"

envsubst '${ACR_SERVER} ${NODE_RED_TAG} ${SIM_TAG} ${RULE_STORE}' < "$root/k8s/node-red/node-red.yaml" | "$KUBECTL" apply -f -
# The pods must start after both bindings have put their pull secrets on the service account.
for _ in $(seq 1 30); do
  s=$("$KUBECTL" -n lab-apps get sa acr-pull -o jsonpath='{.imagePullSecrets[*].name}')
  case "$s" in *node-red*sungrow-sim*|*sungrow-sim*node-red*) break ;; esac; sleep 2
done
"$KUBECTL" -n lab-apps rollout restart deploy/sungrow-sim deploy/node-red >/dev/null
"$KUBECTL" -n lab-apps rollout status deploy/sungrow-sim --timeout=180s
"$KUBECTL" -n lab-apps rollout status deploy/node-red --timeout=300s
"$KUBECTL" apply -f "$root/k8s/device-metrics/telegraf.yaml"
"$KUBECTL" -n lab-home rollout restart deploy/telegraf-exporter >/dev/null
"$KUBECTL" -n lab-home rollout status deploy/telegraf-exporter --timeout=120s
echo "Node-RED editor: kubectl -n lab-apps port-forward svc/node-red 1880:1880 (login in $PKI/nodered-admin.txt)"
