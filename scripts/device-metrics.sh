#!/usr/bin/env bash
# Device telemetry -> Prometheus -> Grafana: the Telegraf exporter, its client certificate and the scrape job
# (k8s/device-metrics/). Needs the house broker (scripts/home-broker.sh: namespace lab-home) and the broker-external layer
# (role metrics). It doesn't need Node-RED; scripts/node-red.sh runs it too, because it adds the solar topics.
# Run it again after a change to telegraf.yaml or a certificate renewal: it restarts Telegraf, which a plain
# `kubectl apply` doesn't when only the ConfigMap or the secret changed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
PKI="${PKI:-$HOME/iot-lab-work/pki}"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
"$root/scripts/broker-pki.sh"
"$KUBECTL" -n lab-home create secret generic telegraf-x509 --from-file=ca.pem="$PKI/aio-ca.pem" \
  --from-file=tls.crt="$PKI/telegraf.pem" --from-file=tls.key="$PKI/telegraf.key" \
  --dry-run=client -o yaml | "$KUBECTL" apply -f - >/dev/null
"$KUBECTL" apply -f "$root/k8s/device-metrics/"
"$KUBECTL" -n lab-home rollout restart deploy/telegraf-exporter >/dev/null
"$KUBECTL" -n lab-home rollout status deploy/telegraf-exporter --timeout=120s
