#!/usr/bin/env bash
# Session 7a: data flow enrichment from a state store dataset, proven end to end from the operator host.
#  1. load datasets/sites.jsonl into the state store key lab_sites (SAT, role operator, which may
#     read and write lab_* only: infra/aio/broker-external.bicep);
#  2. read it back;
#  3. listen on lab/edge01/solar/+/enriched (SAT, role reader) for the data flow `solar-enriched` output.
# Needs: scripts/deploy.sh broker-external && scripts/deploy.sh dataflows, Node-RED publishing (scripts/node-red.sh).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18883}"; WAIT="${WAIT:-40}"
for sa in mqtt-reader:reader mqtt-operator:operator; do
  n=${sa%%:*}; r=${sa##*:}
  "$KUBECTL" -n lab-apps get sa "$n" >/dev/null 2>&1 || "$KUBECTL" -n lab-apps create sa "$n"
  "$KUBECTL" -n lab-apps annotate sa "$n" aio-broker-auth/role="$r" --overwrite >/dev/null
done
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader.jwt"
"$KUBECTL" -n lab-apps create token mqtt-operator --audience lab-external-mqtt --duration 1h > "$PKI/operator.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!; trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$PKI/reader.jwt" "$PKI/operator.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
probe() { python3 -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost \
            --cafile "$PKI/aio-ca.pem" "$@" | grep -v '^TLS'; }
echo "== 1. dataset into the state store"
probe --sat-token-file "$PKI/operator.jwt" --client-id lab-operator statestore-set lab_sites "$root/datasets/sites.jsonl"
echo "== 2. read back"
probe --sat-token-file "$PKI/operator.jwt" --client-id lab-operator statestore-get lab_sites
echo "== 3. a key outside lab_* (must be refused)"
probe --sat-token-file "$PKI/operator.jwt" --client-id lab-operator statestore-get other/key || true
echo "== 4. enriched output of the data flow (${WAIT}s)"
probe --sat-token-file "$PKI/reader.jwt" --client-id lab-reader-enriched subscribe 'lab/edge01/solar/+/enriched' --wait "$WAIT" --count 3
