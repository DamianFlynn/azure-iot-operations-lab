#!/usr/bin/env bash
# What a camera sends to the AIO broker, read as the lab's read-only service account (SAT, role reader).
#   scripts/camera-watch.sh [camera] [seconds]            events, with their MQTT 5 properties (default camera-sim 70)
#   scripts/camera-watch.sh [camera] [seconds] shot.jpg   save one snapshot instead
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
CAMERA="${1:-camera-sim}"; WAIT="${2:-70}"; SHOT="${3:-}"; LPORT="${LPORT:-18885}"
umask 077
jwt="$PKI/reader-camera-$$.jwt"
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!
trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
if [ -n "$SHOT" ]; then what=(subscribe "lab/edge01/cameras/$CAMERA/snapshot" --count 1 --save "$SHOT")
else what=(subscribe "lab/edge01/cameras/$CAMERA/events/#" --props); fi
python3 -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost --cafile "$PKI/aio-ca.pem" \
  --sat-token-file "$jwt" --client-id "lab-reader-camera-$$" "${what[@]}" --wait "$WAIT"
