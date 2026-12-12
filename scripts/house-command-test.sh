#!/usr/bin/env bash
# Part 10 (house step 4): cloud to device, proven end to end. Needs Event Grid on (LAB_EVENTGRID=true for cloud-sinks
# and dataflows, with LAB_EG_PROBE_THUMB) and the SIMULATED responder running (k8s/home-broker/house-sim.yaml).
#  1. correlation: a command in Event Grid -> AIO -> bridge -> responder; the state echo comes back up; latency.
#  2. the edge's gate: an out-of-range value is dropped by the data flow; an unknown key is stripped.
#  3. house broker offline (bridge down): what happens to a command sent meanwhile.
#  4. command data flow offline (pod deleted): a command without expiry, and one with a 10 s MQTT message expiry.
# Nothing here can reach the real house: the target is the lab stand-in broker and its simulated responder.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18886}"; SITE="${SITE:-edge01}"; LIGHT="${LIGHT:-light-01}"; TRV="${TRV:-thermostat-trv-01}"
EG_NS=$("$AZ" resource list -g "$LAB_RG" --resource-type Microsoft.EventGrid/namespaces --query "[0].name" -o tsv)
[ -n "$EG_NS" ] || { echo "no Event Grid namespace (LAB_EVENTGRID=true scripts/deploy.sh cloud-sinks)" >&2; exit 1; }
EG_HOST=$("$AZ" resource show -g "$LAB_RG" -n "$EG_NS" --resource-type Microsoft.EventGrid/namespaces \
  --query properties.topicSpacesConfiguration.hostname -o tsv)
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader-cmd.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!
out=$(mktemp -d)
trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$PKI/reader-cmd.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
edge_watch() { python3 -u -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost \
  --cafile "$PKI/aio-ca.pem" --sat-token-file "$PKI/reader-cmd.jwt" --client-id "lab-reader-cmd-$1" subscribe "$2" --wait "$3" |
  while IFS= read -r l; do echo "$(date -u +%H:%M:%S.%3N 2>/dev/null || date -u +%H:%M:%S) $l"; done; }
cloud() { python3 -I "$root/tools/mqtt5_probe.py" --host "$EG_HOST" --port 8883 --cafile /etc/ssl/cert.pem \
  --cert "$PKI/eg-operator-probe.pem" --key "$PKI/eg-operator-probe.key" --username operator-probe --client-id eg-cmd "$@" | grep -v '^TLS'; }
stamp() { date -u +%H:%M:%S; }
responder() { "$KUBECTL" -n lab-home logs house-sim --since="${1:-60s}" | grep -E "command|REJECTED" | sed 's/^/  responder: /' || true; }

# Watch the edge for the whole test: commands arriving for the house, and the two devices' state echoes.
edge_watch set "lab/$SITE/house/zigbee2mqtt/+/set" 420 > "$out/set.log" 2>&1 & w1=$!
edge_watch state "lab/$SITE/house/zigbee2mqtt/$LIGHT" 420 > "$out/light.log" 2>&1 & w2=$!
edge_watch trv "lab/$SITE/house/zigbee2mqtt/$TRV" 420 > "$out/trv.log" 2>&1 & w3=$!
sleep 8

echo "== 1. correlation"
echo "$(stamp) cloud -> cmd/$SITE/zigbee2mqtt/$LIGHT/set {\"state\":\"ON\",\"brightness\":77}"
cloud publish "cmd/$SITE/zigbee2mqtt/$LIGHT/set" '{"state":"ON","brightness":77}'
echo "$(stamp) cloud -> cmd/$SITE/zigbee2mqtt/$TRV/set {\"occupied_heating_setpoint\":21.5}"
cloud publish "cmd/$SITE/zigbee2mqtt/$TRV/set" '{"occupied_heating_setpoint":21.5}'
sleep 15; responder 40s

echo "== 2. the edge's gate"
echo "$(stamp) cloud -> brightness 999 (outside the command schema: passes the edge, the device side must reject it)"
cloud publish "cmd/$SITE/zigbee2mqtt/$LIGHT/set" '{"brightness":999}'
echo "$(stamp) cloud -> {\"state\":\"OFF\",\"color\":\"red\"} (an unknown key)"
cloud publish "cmd/$SITE/zigbee2mqtt/$LIGHT/set" '{"state":"OFF","color":"red"}'
sleep 15; responder 30s

echo "== 3. house broker offline (bridge down)"
"$KUBECTL" -n lab-home scale deploy/mosquitto --replicas=0 >/dev/null
"$KUBECTL" -n lab-home wait --for=delete pod -l app=mosquitto --timeout=60s >/dev/null 2>&1 || true
echo "$(stamp) house broker down; cloud -> brightness 33"
cloud publish "cmd/$SITE/zigbee2mqtt/$LIGHT/set" '{"state":"ON","brightness":33}'
sleep 30
"$KUBECTL" -n lab-home scale deploy/mosquitto --replicas=1 >/dev/null
"$KUBECTL" -n lab-home rollout status deploy/mosquitto --timeout=120s >/dev/null
echo "$(stamp) house broker back"; sleep 30; responder 90s

echo "== 4. command data flow offline (pod deleted)"
old=$("$KUBECTL" -n azure-iot-operations get pod aio-dataflow-lab-cloud-0 -o jsonpath="{.metadata.uid}")
"$KUBECTL" -n azure-iot-operations delete pod aio-dataflow-lab-cloud-0 --wait=false >/dev/null
echo "$(stamp) data flow pod gone; cloud -> brightness 44 (no expiry), brightness 55 (expiry 3 s, shorter than the outage)"
cloud publish "cmd/$SITE/zigbee2mqtt/$LIGHT/set" '{"state":"ON","brightness":44}'
cloud publish --expiry 3 "cmd/$SITE/zigbee2mqtt/$LIGHT/set" '{"state":"ON","brightness":55}'
for _ in $(seq 1 90); do
  p=$("$KUBECTL" -n azure-iot-operations get pod aio-dataflow-lab-cloud-0 -o jsonpath='{.metadata.uid} {.status.containerStatuses[0].ready}' 2>/dev/null || true)
  [ "${p%% *}" != "$old" ] && [ "${p##* }" = true ] && break   # the NEW pod (same name), ready
  sleep 2
done
echo "$(stamp) data flow pod ready"; sleep 45; responder 150s

wait $w1 $w2 $w3 || true   # only the watchers: a bare wait would also wait for the tunnel
echo "== what reached the house side (lab/$SITE/house/zigbee2mqtt/+/set on the AIO broker)"
grep "MESSAGE" "$out/set.log" | sed 's/^/  /'
echo "== state echoes ($LIGHT, $TRV)"
cat "$out/light.log" "$out/trv.log" | python3 -I -c '
import json, re, sys
for line in sys.stdin:
    m = re.match(r"(\S+) MESSAGE (\S+) (\{.*\})", line.strip())
    if m:
        d = json.loads(m.group(3))
        keep = {k: d[k] for k in ("state", "brightness", "occupied_heating_setpoint", "last_seen") if k in d}
        print("  ", m.group(1), m.group(2).split("/")[-1], json.dumps(keep))
'
rm -rf "$out"
