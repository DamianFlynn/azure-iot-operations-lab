#!/usr/bin/env bash
# What the rules do when the link to Azure is down, and when it returns (docs/automations.md).
#   scripts/rules-outage-test.sh both     telemetry up AND commands down are cut (an internet outage)
#   scripts/rules-outage-test.sh down     only the command path is cut: the rule fires in Azure, the command can't arrive
# The cut: the VM drops packets from pods to public addresses on 9093 (Event Hubs) and/or 8883 (Event Grid). Arc's own
# connection (443) stays, so the test can be ended. A timer on the VM removes the cut after 15 minutes whatever happens.
#   DOWN_S=120   how long the link stays down
set -euo pipefail
mode="${1:?both|down}"; root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
case "$mode" in both) ports=8883,9093 ;; down) ports=8883 ;; esac
OUT="FORWARD -p tcp -m multiport --dports $ports ! -d 10.0.0.0/8 -j DROP"
IN="FORWARD -p tcp -m multiport --sports $ports ! -s 10.0.0.0/8 -j DROP"   # without this one, commands still arrive
UNDO="/usr/sbin/iptables -D $OUT; /usr/sbin/iptables -D $IN"
vm() { "$root/scripts/arcssh.sh" "$1" < /dev/null 2>/dev/null; }
step() { "$root/scripts/rules-bench.sh" --engines "${ENGINES:-nodered,flow,graph,wasm,cloud}" --only-step "$1" --quiet 4 --timeout "${2:-8}" | grep "r1 " || true; }
commands() { "$KUBECTL" -n lab-home logs house-sim --since-time="$1" | grep -E "command zig" | sed -E 's/ -> echo.*//' | grep -E "light-04|trv-04" || echo "   (none for the cloud engine)"; }
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
vm "sudo systemctl stop lab-link-undo.timer 2>/dev/null; sudo sh -c '$UNDO' 2>/dev/null; true"
step "somebody switches it off"; step "bright: re-arm" ; step "warm room"
t0=$(stamp)
vm "sudo systemd-run --unit lab-link-undo --on-active=15min /bin/sh -c '$UNDO'; sudo iptables -I $OUT; sudo iptables -I $IN" && echo "== $(stamp) link cut ($ports)"
sleep 3
step "dark after dusk"; step "cold room"
sleep "${DOWN_S:-120}"
t1=$(stamp); vm "sudo sh -c '$UNDO'; sudo systemctl stop lab-link-undo.timer"; echo "== $(stamp) link back"
sleep "${AFTER_S:-100}"
echo "== commands to the cloud engine's devices while down"; commands "$t0" | awk -v t="$t1" '$1 < t || /none/'
echo "== and after the link came back ($t1), without any new reading"; commands "$t1"
echo "== the next fresh readings"; step "still dark" 20; step "colder" 20; commands "$t1"
