#!/usr/bin/env bash
# Parts 9 and 10: count what arrives on the AIO broker under a topic filter for a while (SAT reader, role reader), grouped by
# device type (the friendly-name prefix) or topic family. Used at every step to show what flows.
#   scripts/house-watch.sh [filter] [seconds]      default: lab/edge01/house/# for 60 s
set -euo pipefail
. "$(dirname "$0")/lib.sh"
root="$(cd "$(dirname "$0")/.." && pwd)"; PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
NODE_IP="${NODE_IP:-$("$KUBECTL" -n azure-iot-operations get svc lab-external -o jsonpath='{.status.loadBalancer.ingress[0].ip}')}"
FILTER="${1:-lab/edge01/house/#}"; WAIT="${2:-60}"; LPORT="${LPORT:-18884}"
umask 077
"$KUBECTL" -n lab-apps create token mqtt-reader --audience lab-external-mqtt --duration 1h > "$PKI/reader-watch.jwt"
"$root/scripts/arcssh.sh" -N -o ExitOnForwardFailure=yes -L "$LPORT:$NODE_IP:8883" >/dev/null 2>&1 &
tunnel=$!
trap 'kill $tunnel 2>/dev/null || true; pkill -f "L $LPORT:$NODE_IP:8883" 2>/dev/null || true; rm -f "$PKI/reader-watch.jwt"' EXIT
for _ in $(seq 1 60); do nc -z 127.0.0.1 "$LPORT" 2>/dev/null && break; sleep 2; done
python3 -I "$root/tools/mqtt5_probe.py" --host 127.0.0.1 --port "$LPORT" --server-name localhost --cafile "$PKI/aio-ca.pem" \
  --sat-token-file "$PKI/reader-watch.jwt" --client-id "lab-reader-watch-$$" subscribe "$FILTER" --wait "$WAIT" |
  python3 -I -c '
import collections, re, sys
c, b = collections.Counter(), collections.Counter()
for line in sys.stdin:
    m = re.match(r"MESSAGE (\S+) (.*)", line)
    if not m:
        if line.startswith(("SUBSCRIBE", "received")):
            print(line.rstrip())
        continue
    p = m.group(1).split("/")
    if len(p) > 4 and p[3] == "zigbee2mqtt":
        key = "/".join(p[2:4]) + "/" + (p[4] if p[4] == "bridge" else re.sub(r"-\d+$", "-NN", p[4])) + ("/" + "/".join(p[5:]) if len(p) > 5 else "")
    else:
        key = "/".join(p[2:5])
    c[key] += 1
    b[key] += len(m.group(2))
for k, n in sorted(c.items()):
    print(f"  {k:<58} {n:>6} msgs {b[k]:>9} bytes")
'
