#!/usr/bin/env bash
# Session 7a: does a data flow lose messages while it is down? Node-RED publishes a solar reading every 10 s; the
# data flow `solar-enriched` republishes each one. We listen to its output, delete the data flow pod mid-stream
# (the operator recreates it), and compare: readings published during the outage either arrive late (buffered
# by the broker for the data flow's session) or never (lost). Output: one line per message with its publish
# timestamp (from Node-RED) and its arrival time here.
# This broker has NO disk-backed message buffer (create-time only setting, not set at deployment): any buffering
# seen here is the broker's in-memory subscriber queue.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18883}"; LISTEN="${LISTEN:-200}"; OUTAGE_AT="${OUTAGE_AT:-30}"
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!; trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$PKI/reader.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
out=$(mktemp)
python3 -u -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost --cafile "$PKI/aio-ca.pem" \
  --sat-token-file "$PKI/reader.jwt" --client-id lab-reader-buffer subscribe 'lab/edge01/solar/+/enriched' --wait "$LISTEN" |
  while IFS= read -r line; do echo "$(date -u +%H:%M:%S) $line"; done > "$out" &
reader=$!
sleep "$OUTAGE_AT"
echo "$(date -u +%H:%M:%S) deleting the data flow pod"
"$KUBECTL" -n azure-iot-operations delete pod aio-dataflow-lab-cloud-0 --wait=true >/dev/null   # gone, not just terminating
for _ in $(seq 1 90); do   # then the recreated pod (same name: a plain `kubectl wait` right away sees the old one)
  [ "$("$KUBECTL" -n azure-iot-operations get pod aio-dataflow-lab-cloud-0 -o jsonpath='{.status.containerStatuses[0].ready}' 2>/dev/null)" = true ] && break
  sleep 2
done
echo "$(date -u +%H:%M:%S) data flow pod Ready again"
wait "$reader" || true
python3 -I -c '
import json, re, sys
for line in open(sys.argv[1]):
    m = re.match(r"(\S+) MESSAGE \S+ (\{.*\})", line)
    if m:
        print("arrived", m.group(1), "published", json.loads(m.group(2)).get("timestamp", "?")[11:19])
    elif "MESSAGE" not in line:
        print(line.rstrip())
' "$out"
rm -f "$out"
