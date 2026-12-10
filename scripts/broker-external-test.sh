#!/usr/bin/env bash
# Part 4: prove the external listener from OUTSIDE the cluster, without opening a port to the internet.
# The operator host reaches the node's ServiceLB address (lab subnet) through an Azure Arc SSH tunnel:
#   127.0.0.1:18883 (operator host) -> Arc relay -> edge01 sshd -> <node ip>:8883
# The client is tools/mqtt5_probe.py (Python standard library only). Every case prints the broker's own
# MQTT 5 reason code; the script fails if any case does not end the way it should.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
LPORT="${LPORT:-18883}"
PY="${PY:-python3}"
SITE=edge01

# Reader identity: a service account annotated with the authorization attribute, token with the
# listener's own audience (not aio-internal), one hour.
"$KUBECTL" get ns lab-apps >/dev/null 2>&1 || "$KUBECTL" create ns lab-apps
"$KUBECTL" -n lab-apps get sa mqtt-reader >/dev/null 2>&1 || "$KUBECTL" -n lab-apps create sa mqtt-reader
"$KUBECTL" -n lab-apps annotate sa mqtt-reader aio-broker-auth/role=reader --overwrite >/dev/null
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader.jwt"
"$KUBECTL" -n lab-apps create token mqtt-reader --audience aio-internal --duration 1h > "$PKI/reader-internal-aud.jwt"

"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" &
tunnel=$!
trap 'kill $tunnel 2>/dev/null || true' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done

probe() { "$PY" -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost \
            --cafile "$PKI/aio-ca.pem" "$@"; }
dev() { local n=$1; shift; probe --cert "$PKI/$n.pem" --key "$PKI/$n.key" "$@"; }
fail=0
expect() { # expected-exit description -- command...
  local want=$1 what=$2; shift 3
  echo; echo "== $what (expect exit $want)"
  set +e; "$@"; local got=$?; set -e
  if [ "$got" = "$want" ]; then echo "-- PASS"; else echo "-- FAIL (exit $got)"; fail=1; fi
}

# Reader listens in the background while the devices publish.
probe --sat-token-file "$PKI/reader.jwt" --client-id reader-1 subscribe "lab/#" --wait 25 \
  > "$PKI/reader.out" 2>&1 &
reader=$!
sleep 5

expect 0 "sensor-01 publishes its own telemetry" -- \
  dev sensor-01 --client-id sensor-01 publish "lab/$SITE/sensor-01/telemetry" '{"temperature":21.5}'
expect 0 "sensor-02 publishes its own telemetry" -- \
  dev sensor-02 --client-id sensor-02 publish "lab/$SITE/sensor-02/telemetry" '{"temperature":19.0}'
expect 1 "sensor-01 publishes as sensor-02 (topic of another device)" -- \
  dev sensor-01 --client-id sensor-01 publish "lab/$SITE/sensor-02/telemetry" '{"spoof":true}'
expect 1 "sensor-01 connects with client id sensor-02 (session takeover)" -- \
  dev sensor-01 --client-id sensor-02 connect
expect 0 "sensor-01 subscribes to its own commands" -- \
  dev sensor-01 --client-id sensor-01 subscribe "lab/$SITE/sensor-01/commands" --wait 1
expect 1 "sensor-01 subscribes to everything" -- \
  dev sensor-01 --client-id sensor-01 subscribe "lab/#" --wait 1
expect 1 "reader publishes (read-only role)" -- \
  probe --sat-token-file "$PKI/reader.jwt" --client-id reader-2 publish "lab/$SITE/sensor-01/telemetry" x
expect 1 "token minted for aio-internal (wrong audience)" -- \
  probe --sat-token-file "$PKI/reader-internal-aud.jwt" --client-id reader-3 connect
expect_rogue() { dev rogue-01 --client-id rogue-01 connect; }
echo; echo "== rogue CA with the same subject as the device CA (expect refusal: exit 1 or 2)"
set +e; expect_rogue; rc=$?; set -e
if [ "$rc" != 0 ]; then echo "-- PASS (exit $rc)"; else echo "-- FAIL"; fail=1; fi
echo; echo "== no client certificate, no token (expect refusal: exit 1 or 2)"
set +e; probe --client-id anon connect; rc=$?; set -e
if [ "$rc" != 0 ]; then echo "-- PASS (exit $rc)"; else echo "-- FAIL"; fail=1; fi

wait $reader || true
echo; echo "== reader (SAT, role=reader) saw:"; cat "$PKI/reader.out"
grep -q "MESSAGE lab/$SITE/sensor-01/telemetry" "$PKI/reader.out" && grep -q "MESSAGE lab/$SITE/sensor-02/telemetry" "$PKI/reader.out" \
  && ! grep -q spoof "$PKI/reader.out" && echo "-- PASS" || { echo "-- FAIL"; fail=1; }
rm -f "$PKI/reader.jwt" "$PKI/reader-internal-aud.jwt"
echo; [ "$fail" = 0 ] && echo "ALL CASES PASSED" || { echo "SOME CASES FAILED"; exit 1; }
