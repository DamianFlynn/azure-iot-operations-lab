#!/usr/bin/env bash
# Part 5, AIO side: prove the house bridge both ways from OUTSIDE the cluster (operator host, Arc SSH tunnel,
# tools/mqtt5_probe.py), like scripts/broker-external-test.sh.
#  - a reader (SAT, role=reader) sees the simulated ESP32's state and availability under lab/edge01/home/;
#  - an operator (SAT, role=operator) sends esp32-sim/switch/relay/command through AIO -> bridge -> house,
#    and the device's echoed state comes back the same way;
#  - the operator can't spoof a sensor state (0x87).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18883}"; PY="${PY:-python3}"; VALUE="${VALUE:-ON}"
for sa in mqtt-reader:reader mqtt-operator:operator; do
  n=${sa%%:*}; r=${sa##*:}
  "$KUBECTL" -n lab-apps get sa "$n" >/dev/null 2>&1 || "$KUBECTL" -n lab-apps create sa "$n"
  "$KUBECTL" -n lab-apps annotate sa "$n" aio-broker-auth/role="$r" --overwrite >/dev/null
done
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader.jwt"
"$KUBECTL" -n lab-apps create token mqtt-operator --audience lab-external-mqtt --duration 1h > "$PKI/operator.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" &
tunnel=$!; trap 'kill $tunnel 2>/dev/null || true; rm -f "$PKI/reader.jwt" "$PKI/operator.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
probe() { "$PY" -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost \
            --cafile "$PKI/aio-ca.pem" "$@"; }

probe --sat-token-file "$PKI/reader.jwt" --client-id reader-home subscribe "lab/edge01/home/#" --wait 70 > "$PKI/home-reader.out" 2>&1 &
reader=$!; sleep 8
echo "== operator sends relay $VALUE"
probe --sat-token-file "$PKI/operator.jwt" --client-id operator-1 publish lab/edge01/home/esp32-sim/switch/relay/command "$VALUE"
echo "== operator tries to spoof a sensor state (expect 0x87)"
set +e; probe --sat-token-file "$PKI/operator.jwt" --client-id operator-1 publish lab/edge01/home/esp32-sim/sensor/temperature/state 99; spoof=$?; set -e
wait $reader || true
echo "== reader saw"; cat "$PKI/home-reader.out"
echo "== device log"; "$KUBECTL" -n lab-home logs deploy/esp32-sim --tail=50 | grep -E "^command" | tail -3
fail=0
grep -q "MESSAGE lab/edge01/home/esp32-sim/sensor/temperature/state" "$PKI/home-reader.out" || { echo "FAIL: no state out"; fail=1; }
grep -q "MESSAGE lab/edge01/home/esp32-sim/switch/relay/state $VALUE" "$PKI/home-reader.out" || { echo "FAIL: no command round trip"; fail=1; }
[ "$spoof" = 1 ] || { echo "FAIL: spoof not refused"; fail=1; }
grep -q "MESSAGE lab/edge01/home/esp32-sim/sensor/temperature/state 99" "$PKI/home-reader.out" && { echo "FAIL: spoof arrived"; fail=1; }
[ "$fail" = 0 ] && echo "ALL CASES PASSED" || exit 1
