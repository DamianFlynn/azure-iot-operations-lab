#!/usr/bin/env bash
# The safety case for rules at the edge: what may command what (docs/automations.md), and what the state store holds.
#  1. the gateway's certificate (CN=nodered) may command the two devices its rules drive, and no other;
#  2. the state store: the WASM rule's memory, and the device dataset loaded in an earlier session.
# The test takes over Node-RED's session for a moment (same client id); Node-RED reconnects by itself.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18887}"; H=lab/edge01/house/zigbee2mqtt
umask 077
"$KUBECTL" -n lab-apps create token mqtt-operator --audience lab-external-mqtt --duration 1h > "$PKI/operator-rules.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 < /dev/null &
tunnel=$!; trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$PKI/operator-rules.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
probe() { python3 -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost --cafile "$PKI/aio-ca.pem" "$@" | grep -vE '^(TLS|CONNECT)' || true; }
gw() { probe --cert "$PKI/nodered.pem" --key "$PKI/nodered.key" --client-id nodered publish "$@"; }
echo "== gateway"
gw "$H/light-01/set" '{"state":"OFF"}'
gw "$H/light-05/set" '{"state":"ON"}'
gw "$H/thermostat-trv-02/set" '{"occupied_heating_setpoint":30}'
echo "== state store"
probe --sat-token-file "$PKI/operator-rules.jwt" --client-id lab-operator statestore-get lab_rules/wasm/dusk
probe --sat-token-file "$PKI/operator-rules.jwt" --client-id lab-operator statestore-get lab_rules/wasm/cold
probe --sat-token-file "$PKI/operator-rules.jwt" --client-id lab-operator statestore-get lab_z2m_devices | head -2 | cut -c1-90
