#!/usr/bin/env bash
# Parts 9 and 10 (session 7): replay a house capture into the LAB house-broker stand-in (never a broker with a real bridge).
#   HOUSE_SAMPLES=<dir with zigbee2mqtt/ and cbus/> scripts/house-replay.sh setup        pod + tools + files
#   scripts/house-replay.sh setup --synthetic            the same, with an invented house (tools/house_synthetic.py): no capture needed
#   scripts/house-replay.sh run [--speed 60 --collapse-gaps 60 | --start S --end E --speed 1] [--only cbus/]
#   scripts/house-replay.sh log | stop
# The capture files stay private (copied into the pod's emptyDir, not into git). The synthetic set is written on this host first,
# to $HOUSE_SYNTHETIC (default ~/iot-lab-work/house-synthetic), so the tools in tools/ can read it there too.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
k() { "$KUBECTL" -n lab-home "$@"; }
case "${1:-}" in
  setup)
    case "${2:-}" in
      --synthetic)
        HOUSE_SAMPLES="${HOUSE_SYNTHETIC:-$HOME/iot-lab-work/house-synthetic}"
        python3 -I "$root/tools/house_synthetic.py" "$HOUSE_SAMPLES" ;;
      "") ;;
      *) echo "usage: $0 setup [--synthetic]" >&2; exit 2 ;;
    esac
    : "${HOUSE_SAMPLES:?set HOUSE_SAMPLES to the capture directory (zigbee2mqtt/, cbus/), or use: setup --synthetic}"
    k create configmap house-sim-tools --from-file="$root/tools/mqtt_replay.py" --from-file="$root/tools/z2m_responder.py" \
      --from-file="$root/tools/rules_bench.py" --from-file="$root/rules/house-rules.json" \
      --dry-run=client -o yaml | k apply -f - >/dev/null
    k delete pod house-sim --ignore-not-found --wait=true >/dev/null
    k apply -f "$root/k8s/home-broker/house-sim.yaml" >/dev/null
    k wait --for=condition=Ready pod/house-sim --timeout=180s >/dev/null
    for f in zigbee2mqtt/replay-24h.jsonl.gz cbus/replay-24h.jsonl zigbee2mqtt/bridge-state.json zigbee2mqtt/bridge-info.json \
             zigbee2mqtt/bridge-devices.json zigbee2mqtt/bridge-groups.json; do
      k cp "$HOUSE_SAMPLES/$f" "house-sim:/work/$(basename "$f")" -c sim
    done
    k exec house-sim -- ls -la /work | tail -n +2
    ;;
  run)
    shift
    # The bridge documents go first, retained; then the merged, time-ordered stream with last_seen on a virtual clock.
    k exec house-sim -- sh -c "nohup python3 -u -I /tools/mqtt_replay.py --host mosquitto.lab-home.svc.cluster.local \
      --retained-dir /work --virtual-clock $* /work/replay-24h.jsonl.gz /work/replay-24h.jsonl > /work/replay.log 2>&1 &"
    echo "replay started: scripts/house-replay.sh log"
    ;;
  log)  k exec house-sim -- tail -n "${2:-12}" /work/replay.log ;;
  stop) k exec house-sim -- pkill -f mqtt_replay.py || true ;;
  *) echo "usage: $0 setup [--synthetic]|run [args]|log|stop" >&2; exit 2 ;;
esac
