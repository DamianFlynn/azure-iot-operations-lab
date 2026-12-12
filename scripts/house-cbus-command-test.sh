#!/usr/bin/env bash
# Part 10 (house step 6): a C-Bus group command from the cloud. Needs Event Grid on (LAB_EVENTGRID=true for cloud-sinks
# and dataflows, with LAB_EG_PROBE_THUMB) and the SIMULATED responder (k8s/home-broker/house-sim.yaml).
#   cmd/<site>/cbus/<group>/set ON          -> ... -> cbus/light/cbus2-mqtt/<group>/set on the house broker
#   cmd/<site>/cbus/<group>/brightness/set 40
#   cmd/<site>/cbus/<group>/attributes/set x (a shape the cloud may NOT send: no flow takes it)
# Watched at the edge: what arrives for the house, and the group's state/brightness echo.
# Nothing here can reach the real house: the target is the lab stand-in broker and its simulated responder.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18888}"; SITE="${SITE:-edge01}"; GROUP="${GROUP:-cbus_254_56_1}"
EG_NS=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.EventGrid/namespaces --query "[0].name" -o tsv)
[ -n "$EG_NS" ] || { echo "no Event Grid namespace (LAB_EVENTGRID=true scripts/deploy.sh cloud-sinks)" >&2; exit 1; }
EG_HOST=$("$AZ" resource show -g "$LAB_RG" -n "$EG_NS" --resource-type Microsoft.EventGrid/namespaces \
  --query properties.topicSpacesConfiguration.hostname -o tsv)
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader-cbus.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!
out=$(mktemp -d)
trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$PKI/reader-cbus.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
stamp() { date -u +%H:%M:%S; }
python3 -u -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost \
  --cafile "$PKI/aio-ca.pem" --sat-token-file "$PKI/reader-cbus.jwt" --client-id lab-reader-cbus \
  subscribe "lab/$SITE/house/cbus/light/+/$GROUP/#" --wait 60 |
  while IFS= read -r l; do echo "$(stamp) $l"; done > "$out/edge.log" 2>&1 & w=$!
sleep 8
cloud() { python3 -I "$root/tools/mqtt5_probe.py" --host "$EG_HOST" --port 8883 --cafile /etc/ssl/cert.pem \
  --cert "$PKI/eg-operator-probe.pem" --key "$PKI/eg-operator-probe.key" --username operator-probe --client-id eg-cbus "$@" | grep -v '^TLS'; }
echo "$(stamp) cloud -> cmd/$SITE/cbus/$GROUP/set ON";            cloud publish "cmd/$SITE/cbus/$GROUP/set" ON
sleep 5
echo "$(stamp) cloud -> cmd/$SITE/cbus/$GROUP/brightness/set 40"; cloud publish "cmd/$SITE/cbus/$GROUP/brightness/set" 40
sleep 5
echo "$(stamp) cloud -> cmd/$SITE/cbus/$GROUP/attributes/set x (not an allowed shape)"
cloud publish "cmd/$SITE/cbus/$GROUP/attributes/set" x
wait $w || true
echo "== at the edge (lab/$SITE/house/cbus/light/+/$GROUP/#)"
grep MESSAGE "$out/edge.log" | sed 's/^/  /' || true
echo "== responder"
"$KUBECTL" -n lab-home logs house-sim --since=90s | grep -i cbus | sed 's/^/  /' || true
rm -rf "$out"
