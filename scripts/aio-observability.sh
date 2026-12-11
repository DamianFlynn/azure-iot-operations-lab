#!/usr/bin/env bash
# Azure IoT Operations health metrics into the existing Azure Monitor workspace (part 3), the manual path of Learn
# "Deploy observability resources" (updated 2026-09-14) for an EXISTING deployment. The workspace, managed
# Prometheus and Container insights already exist (infra/monitoring + session 2), so only:
#  1. the OpenTelemetry Collector (helm, pinned chart, Learn's values: k8s/observability/otel-collector-values.yaml);
#  2. the scrape jobs (k8s/device-metrics/ama-metrics-prometheus-config.yaml: otel + aio-annotated-pod-metrics);
#  3. az iot ops upgrade --ops-config pointing AIO at the collector (exportIntervalSeconds 60).
# The curated dashboard (aio-observability.json, Azure-Samples/explore-iot-operations) is imported by
# scripts/grafana-dashboard.sh while Grafana is on.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
root="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
HELM="${HELM:-$(ls $HOME/iot-lab-work/home/.azure/helm/*/*/helm 2>/dev/null | head -1)}"
CHART_VERSION="${OTEL_CHART_VERSION:-0.143.1}"   # appVersion 0.143.0 = the image in Learn's values; newer charts write config 0.143 cannot parse
export HOME_HELM="$HOME/iot-lab-work/home"   # keep helm's repo cache in the lab dir
HELM_REPOSITORY_CONFIG="$HOME_HELM/.config/helm/repositories.yaml" HELM_REPOSITORY_CACHE="$HOME_HELM/.cache/helm/repository" \
  "$HELM" repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts --force-update >/dev/null
HELM_REPOSITORY_CONFIG="$HOME_HELM/.config/helm/repositories.yaml" HELM_REPOSITORY_CACHE="$HOME_HELM/.cache/helm/repository" \
  "$HELM" upgrade --install aio-observability open-telemetry/opentelemetry-collector --version "$CHART_VERSION" \
  -f "$root/k8s/observability/otel-collector-values.yaml" --namespace azure-iot-operations --wait --timeout 5m
"$KUBECTL" apply -f "$root/k8s/device-metrics/ama-metrics-prometheus-config.yaml"
"$AZ" iot ops upgrade --resource-group "$LAB_RG" --name "${AIO_INSTANCE_NAME:-aio-iot-lab-ne}" -y \
  --ops-config observability.metrics.openTelemetryCollectorAddress=aio-otel-collector.azure-iot-operations.svc.cluster.local:4317 \
  observability.metrics.exportIntervalSeconds=60
