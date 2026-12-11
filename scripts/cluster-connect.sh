#!/usr/bin/env bash
# Part 2: cluster connect. kubectl reaches the K3s API through Azure Arc (az connectedk8s proxy), with no inbound
# port, no VPN and no SSH tunnel, as the signed-in Entra user. The cluster does not use Azure RBAC, so the user is
# bound to a Kubernetes role: the built-in read-only `view` ClusterRole, not cluster-admin.
# Trap: through the proxy Kubernetes sees the user as the USER PRINCIPAL NAME, not the Entra object id. A binding to
# the object id (as some guides show) matches nothing: "User "<upn>" cannot list resource "pods"". The UPN is read
# from az and never printed.
#   scripts/cluster-connect.sh            bind (once, through the existing admin kubeconfig), proxy, prove, stop
# Learn: "Use cluster connect to securely connect to Azure Arc-enabled Kubernetes clusters" (Option: Microsoft Entra).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
KUBECTL="${KUBECTL:-$HOME/iot-lab-work/home/.azure/kubectl-client/kubectl}"
ADMIN_KUBECONFIG="${ADMIN_KUBECONFIG:-$HOME/iot-lab-work/kube/k3s-edge01.yaml}"   # via the Arc SSH tunnel, for the binding only
PROXY_KUBECONFIG="$HOME/iot-lab-work/kube/cluster-connect.yaml"
upn=$("$AZ" ad signed-in-user show --query userPrincipalName -o tsv)
# 1. RBAC on the cluster for the Entra identity (idempotent).
KUBECONFIG="$ADMIN_KUBECONFIG" "$KUBECTL" create clusterrolebinding lab-operator-view --clusterrole view --user "$upn" \
  --dry-run=client -o yaml | KUBECONFIG="$ADMIN_KUBECONFIG" "$KUBECTL" apply -f - >/dev/null
# 2. The proxy: a local listener that carries the API traffic over the Arc agent's outbound connection.
rm -f "$PROXY_KUBECONFIG"
"$AZ" connectedk8s proxy -g "$LAB_RG" -n "$LAB_CLUSTER" --file "$PROXY_KUBECONFIG" --port "${PROXY_PORT:-47011}" >/dev/null 2>&1 &
p=$!
# az starts a helper (arcProxy, downloaded to ~/.clientproxy) that outlives az itself: stop both.
cleanup() {
  kill "$p" 2>/dev/null || true   # az may be a wrapper script: its python child survives this
  pkill -f "connectedk8s proxy -g $LAB_RG" 2>/dev/null || true; sleep 3
  for _ in $(seq 1 10); do   # az restarts the helper while it shuts down: repeat until it stays gone
    pkill -f "clientproxy/arcProxy" 2>/dev/null || true; sleep 2
    pgrep -f "clientproxy/arcProxy" >/dev/null || break
  done
  rm -f "$PROXY_KUBECONFIG"
}
trap cleanup EXIT
for _ in $(seq 1 60); do [ -s "$PROXY_KUBECONFIG" ] && KUBECONFIG="$PROXY_KUBECONFIG" "$KUBECTL" get --raw /readyz >/dev/null 2>&1 && break; sleep 3; done
# 3. Proof, printed without ids: server address, identity's rights, a read, a refused write.
k() { KUBECONFIG="$PROXY_KUBECONFIG" "$KUBECTL" "$@"; }
echo "server: $(k config view --minify -o jsonpath='{.clusters[0].cluster.server}' | sed 's#/proxies/.*#/proxies/<id>#')"
k get nodes -o wide | awk '{print $1, $2, $5, $6}'
k -n azure-iot-operations get pods --no-headers | awk '{print $3}' | sort | uniq -c
echo "can list pods: $(k auth can-i list pods -A)"
echo "can delete pods: $(k auth can-i delete pods -n azure-iot-operations)"
k -n lab-apps delete pod --all --dry-run=server 2>&1 | head -1 | sed "s/$upn/<upn>/g" || true   # expected: Forbidden
