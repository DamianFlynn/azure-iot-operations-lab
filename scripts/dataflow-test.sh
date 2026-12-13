#!/usr/bin/env bash
# Part 5/8: prove the data flows end to end with a plain MQTT client (tools/mqtt5_probe.py; mosquitto_pub /
# mosquitto_sub equivalents in docs/dataflows.md), from the operator host, no port opened:
#  edge -> cloud : sensor-01 (X.509) publishes JSON on lab/edge01/sensor-01/telemetry (AIO listener via Arc tunnel)
#                  -> Event Grid MQTT  (an X.509 subscriber on the Event Grid broker sees it, transformed)
#                  -> Event Hubs       (the eventhubs-to-edge flow echoes it back onto lab/edge01/cloud/eventhubs)
#                  -> ADLS Gen2 Delta  (checked separately, after the 15 s batch: scripts/house-delta-count.sh telemetry)
#  cloud -> edge : the Event Grid client publishes cmd/edge01/esp32-sim/relay -> eventgrid-to-edge flow ->
#                  lab/edge01/home/esp32-sim/switch/relay/command -> Mosquitto bridge -> the simulated device,
#                  whose new state comes back up through the bridge.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18883}"; PY="${PY:-python3}"; VALUE="${VALUE:-ON}"; N="${N:-3}"
EG_NS=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.EventGrid/namespaces --query "[0].name" -o tsv)
EG_HOST=""
[ -n "$EG_NS" ] && EG_HOST=$("$AZ" resource show -g "$LAB_RG" -n "$EG_NS" --resource-type Microsoft.EventGrid/namespaces \
  --query properties.topicSpacesConfiguration.hostname -o tsv)
[ -n "$EG_HOST" ] || { echo "no Event Grid namespace (LAB_EVENTGRID=true scripts/deploy.sh cloud-sinks)" >&2; exit 1; }
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" &
tunnel=$!; trap 'kill $tunnel 2>/dev/null || true; rm -f "$PKI/reader.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
edge() { "$PY" -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost --cafile "$PKI/aio-ca.pem" "$@"; }
cloud() { "$PY" -I "$root/tools/mqtt5_probe.py" --host "$EG_HOST" --port 8883 --cafile /etc/ssl/cert.pem \
            --cert "$PKI/eg-operator-probe.pem" --key "$PKI/eg-operator-probe.key" --username operator-probe "$@"; }

cloud --client-id eg-watch subscribe 'lab/#' --wait 60 > "$PKI/eg.out" 2>&1 &
w1=$!
edge --sat-token-file "$PKI/reader.jwt" --client-id reader-cloud subscribe 'lab/edge01/#' --wait 70 > "$PKI/edge.out" 2>&1 &
w2=$!
sleep 6
echo "== edge -> cloud: sensor-01 publishes $N readings"
for i in $(seq 1 "$N"); do
  t=$(awk -v i=$i 'BEGIN{printf "%.1f", 20 + i/2}')
  edge --cert "$PKI/sensor-01.pem" --key "$PKI/sensor-01.key" --client-id sensor-01 \
    publish lab/edge01/sensor-01/telemetry "{\"deviceId\":\"sensor-01\",\"temperatureC\":$t,\"humidity\":4$i}"
done
sleep 10
echo "== cloud -> edge: Event Grid client sends relay $VALUE"
cloud --client-id eg-cmd publish cmd/edge01/esp32-sim/relay "$VALUE"
wait $w1 $w2 || true
echo "== seen on Event Grid (cloud)";  grep -E "^(SUBSCRIBE|MESSAGE|received)" "$PKI/eg.out"
echo "== seen on the edge broker";     grep -E "^(SUBSCRIBE|MESSAGE|received)" "$PKI/edge.out" | grep -E "SUBSCRIBE|cloud/eventhubs|relay|received"
echo "== device log";                  "$KUBECTL" -n lab-home logs deploy/esp32-sim --tail=40 | grep -E "^command" | tail -2
fail=0
grep -q 'MESSAGE lab/edge01/sensor-01/telemetry .*"temperatureC":.*"temperatureF":' "$PKI/eg.out" || { echo "FAIL: Event Grid did not get the transformed message"; fail=1; }
grep -q 'MESSAGE lab/edge01/cloud/eventhubs .*"temperatureC":.*"temperatureF":' "$PKI/edge.out" || { echo "FAIL: nothing came back from Event Hubs"; fail=1; }
grep -q "MESSAGE lab/edge01/home/esp32-sim/switch/relay/state $VALUE" "$PKI/edge.out" || { echo "FAIL: command did not reach the device"; fail=1; }
[ "$fail" = 0 ] && echo "ALL HOPS PASSED" || exit 1
