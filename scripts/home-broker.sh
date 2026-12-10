#!/usr/bin/env bash
# Part 5: the house broker stand-in (Mosquitto) and its two bridges, from the operator host.
#  1. PKI: home-bridge client certificate from the lab device CA (scripts/broker-pki.sh) for the AIO bridge,
#     and a separate self-signed certificate for the IoT Hub device identity (X.509 thumbprint auth).
#  2. IoT Hub device identity `home-bridge` (data plane, Entra auth: the hub has local auth disabled).
#  3. Kubernetes secrets for both bridge identities, then the manifests in k8s/home-broker (envsubst).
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

HUB=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.Devices/IotHubs --query "[0].name" -o tsv)
[ -n "$HUB" ] || { echo "no IoT Hub in $LAB_RG (scripts/deploy.sh iot-hub)" >&2; exit 1; }
export IOT_HUB_HOST="$HUB.azure-devices.net"
export NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"

(cd "$PKI"; umask 077
 if [ ! -f iothub-home-bridge.pem ]; then
   "$OPENSSL" ecparam -name prime256v1 -genkey -noout -out iothub-home-bridge.key
   "$OPENSSL" req -x509 -new -key iothub-home-bridge.key -sha256 -days 30 -subj "/CN=home-bridge" \
     -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=clientAuth" -out iothub-home-bridge.pem
 fi)
thumb=$("$OPENSSL" x509 -in "$PKI/iothub-home-bridge.pem" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d :)

"$AZ" extension show -n azure-iot >/dev/null 2>&1 || "$AZ" extension add -n azure-iot --only-show-errors
if "$AZ" iot hub device-identity show -n "$HUB" -d home-bridge --auth-type login >/dev/null 2>&1; then
  "$AZ" iot hub device-identity update -n "$HUB" -d home-bridge --auth-type login \
    --set authentication.x509Thumbprint.primaryThumbprint="$thumb" -o none
else
  "$AZ" iot hub device-identity create -n "$HUB" -d home-bridge --auth-type login --am x509_thumbprint \
    --ptp "$thumb" --stp "$thumb" -o none
fi
"$AZ" iot hub device-identity show -n "$HUB" -d home-bridge --auth-type login \
  --query "{device:deviceId, auth:authentication.type, status:status}" -o json

"$KUBECTL" get ns lab-home >/dev/null 2>&1 || "$KUBECTL" create ns lab-home
"$KUBECTL" -n lab-home create secret generic home-bridge-aio --from-file=ca.pem="$PKI/aio-ca.pem" \
  --from-file=tls.crt="$PKI/home-bridge.pem" --from-file=tls.key="$PKI/home-bridge.key" \
  --dry-run=client -o yaml | "$KUBECTL" apply -f -
"$KUBECTL" -n lab-home create secret generic home-bridge-iothub \
  --from-file=tls.crt="$PKI/iothub-home-bridge.pem" --from-file=tls.key="$PKI/iothub-home-bridge.key" \
  --dry-run=client -o yaml | "$KUBECTL" apply -f -
envsubst '${NODE_IP} ${IOT_HUB_HOST}' < "$root/k8s/home-broker/mosquitto.yaml" | "$KUBECTL" apply -f -
"$KUBECTL" -n lab-home rollout restart deploy/mosquitto >/dev/null 2>&1 || true
"$KUBECTL" -n lab-home rollout status deploy/mosquitto --timeout=180s
"$KUBECTL" apply -f "$root/k8s/home-broker/esp32-sim.yaml"
"$KUBECTL" -n lab-home rollout status deploy/esp32-sim --timeout=180s
