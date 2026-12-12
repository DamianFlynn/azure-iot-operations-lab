#!/usr/bin/env bash
# Run tools/rules_bench.py inside the house-sim pod (so every time is on one clock, next to the house broker stand-in).
#   scripts/rules-bench.sh push                                  copy the current bench and rules into the pod
#   scripts/rules-bench.sh --engines nodered,graph --rounds 5    run it (arguments go to rules_bench.py)
# Synthetic sensor messages only; the commands reach the SIMULATED responder only. Pod: scripts/house-replay.sh setup.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
push() {
  for f in tools/rules_bench.py tools/z2m_responder.py rules/house-rules.json; do
    "$KUBECTL" -n lab-home exec -i house-sim -- sh -c "cat > /work/.$(basename "$f").$$ && mv /work/.$(basename "$f").$$ /work/$(basename "$f")" < "$root/$f"
  done
}
push
[ "${1:-}" = push ] && exit 0
"$KUBECTL" -n lab-home exec house-sim -- python3 -u -B /work/rules_bench.py --rules /work/house-rules.json "$@" < /dev/null
