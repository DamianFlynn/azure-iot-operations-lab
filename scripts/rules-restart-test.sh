#!/usr/bin/env bash
# What a restart does to a rule's memory, per engine (docs/automations.md).
#   scripts/rules-restart-test.sh nodered|graph|wasm|cloud
# It is dark and the light has been switched on by the rule; somebody switches it off; the engine restarts; the next dark
# reading arrives. A rule that remembers stays quiet. One that forgot switches the light on again.
# QUIET (4 s): how long each step waits. Below 2 s the reading may still be inside the graph, which holds a message until
# the next one comes or 2 s pass: a restart then loses it (seen with QUIET=1.5).
# Also the control: with the engine stopped, no command may arrive (so the bench really measures the engine).
set -euo pipefail
engine="$1"; root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
step() { "$root/scripts/rules-bench.sh" --engines "$engine" --only-step "$1" --quiet "${QUIET:-4}" "${@:2}" 2>&1 | grep -E "r1 " || true; }
case "$engine" in
  nodered) stop() { "$KUBECTL" -n lab-apps scale deploy/node-red --replicas=0 >/dev/null
                    "$KUBECTL" -n lab-apps wait --for=delete pod -l app=node-red --timeout=90s >/dev/null 2>&1 || true; }
           start() { "$KUBECTL" -n lab-apps scale deploy/node-red --replicas=1 >/dev/null
                     "$KUBECTL" -n lab-apps rollout status deploy/node-red --timeout=180s >/dev/null; sleep 8; } ;;
  graph|wasm)
           # The graphs run in their own data flow profile: one pod. Deleting it is a restart.
           pod=aio-dataflow-lab-rules-0
           stop() { "$KUBECTL" -n azure-iot-operations scale statefulset/aio-dataflow-lab-rules --replicas=0 >/dev/null
                    "$KUBECTL" -n azure-iot-operations wait --for=delete "pod/$pod" --timeout=90s >/dev/null 2>&1 || true; }
           start() { "$KUBECTL" -n azure-iot-operations scale statefulset/aio-dataflow-lab-rules --replicas=1 >/dev/null
                     "$KUBECTL" -n azure-iot-operations rollout status statefulset/aio-dataflow-lab-rules --timeout=240s >/dev/null
                     # Ready is not loaded: the pod then fetches and starts every graph. Wait until each one says so.
                     want=$("$KUBECTL" -n azure-iot-operations get dataflowgraph -o jsonpath='{.items[*].spec.nodes[*].nodeType}' | tr ' ' '\n' | grep -c Graph)
                     for _ in $(seq 1 120); do
                       got=$("$KUBECTL" -n azure-iot-operations logs "$pod" 2>/dev/null | grep -c "Downloaded graph '" || true)
                       [ "$got" -ge "$want" ] && break; sleep 2
                     done; echo "   $got of $want transforms loaded"; sleep 8; } ;;
  *) echo "usage: $0 nodered|graph|wasm" >&2; exit 2 ;;
esac
# The readings published while the engine is down may still be waiting for it: watch for a late command.
late() { "$root/scripts/rules-bench.sh" --engines "$engine" --only-step "somebody switches it off" --quiet "${1:-5}" | grep "r1 " || true; }
alive() { step "bright: re-arm"; step "dark after dusk"; step "somebody switches it off"; }
echo "== A. fired, switched off by hand, restart, still dark: a rule that remembers stays quiet"
step "somebody switches it off"; alive; stop; date -u +%H:%M:%S\ stopped; start; date -u +%H:%M:%S\ started
step "still dark after that"
echo "   is it alive?"; alive
echo "== B. bright, restart, dark: a rule that remembers fires"
step "bright: re-arm"; stop; start
step "dark after dusk" --timeout 8
echo "== C. bright, stop, dark while it is down: no command now (the control). Does one come when it is back?"
step "bright: re-arm"; stop
step "dark after dusk" --timeout 5
start; late 8
step "bright: re-arm"
