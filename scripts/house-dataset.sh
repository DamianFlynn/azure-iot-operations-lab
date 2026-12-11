#!/usr/bin/env bash
# Part 6 (session 7): Zigbee2MQTT's retained bridge/devices document -> the enrichment dataset lab_z2m_devices.
# Reads the document as the edge sees it (retained on the AIO broker under lab/<site>/house/zigbee2mqtt/bridge/devices,
# bridged in from the house broker), converts it to JSON lines (tools/z2m_devices_dataset.py: ieee, label, model,
# vendor, deviceClass from `exposes`), and writes it to the state store (role operator: keys lab_* only).
# Run it again when the house adds, removes or renames a device (bridge/devices is republished then).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18883}"; SITE="${SITE:-edge01}"
umask 077
"$KUBECTL" -n lab-apps annotate sa mqtt-operator aio-broker-auth/role=operator --overwrite >/dev/null
"$KUBECTL" -n lab-apps create token mqtt-operator --audience lab-external-mqtt --duration 1h > "$PKI/operator.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!
work=$(mktemp -d)
trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -rf "$work" "$PKI/operator.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
probe() { python3 -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost \
            --cafile "$PKI/aio-ca.pem" --sat-token-file "$PKI/operator.jwt" "$@"; }
probe --client-id lab-operator-dataset subscribe "lab/$SITE/house/zigbee2mqtt/bridge/devices" --count 1 --wait 20 \
  --payload-only > "$work/devices.json" 2> "$work/sub.log"
grep -E "SUBACK|received" "$work/sub.log"
echo "bridge/devices: $(wc -c < "$work/devices.json") bytes retained"
python3 -I "$root/tools/z2m_devices_dataset.py" --summary "$work/devices.json"
python3 -I "$root/tools/z2m_devices_dataset.py" "$work/devices.json" > "$work/devices.jsonl"
echo "dataset: $(wc -l < "$work/devices.jsonl") devices, $(wc -c < "$work/devices.jsonl") bytes"
probe --client-id lab-operator-dataset statestore-set lab_z2m_devices "$work/devices.jsonl" | grep -v '^TLS'
