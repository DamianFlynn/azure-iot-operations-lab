#!/usr/bin/env bash
# Part 2: Arc-enable the K3s cluster FROM THE OPERATOR HOST through an Arc SSH tunnel, so the VM
# never needs an Azure sign-in. Prereq: scripts/vm/k3s-install.sh ran on the VM.
# helm/kubectl that connectedk8s downloads land in $WORK/home/.azure (HOME is overridden for az).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
WORK="$HOME/iot-lab-work"; KC="$WORK/kube/k3s-edge01.yaml"; mkdir -p "$WORK/kube" "$WORK/home"; chmod 700 "$WORK/kube"
ARCSSH="$(dirname "$0")/arcssh.sh"

# Cluster-admin kubeconfig, pointed at the local end of the tunnel (127.0.0.1 is in the K3s cert).
"$ARCSSH" "cat ~/.kube/config" 2>/dev/null | sed 's#https://127.0.0.1:6443#https://127.0.0.1:16443#' > "$KC"; chmod 600 "$KC"
"$ARCSSH" -N -L 16443:127.0.0.1:6443 & TUNNEL=$!; trap 'kill $TUNNEL' EXIT; sleep 15

HOME="$WORK/home" "$AZ" connectedk8s connect --name "$LAB_CLUSTER" -l "$LAB_LOCATION" --resource-group "$LAB_RG" \
  --subscription "$LAB_SUBSCRIPTION_ID" --enable-oidc-issuer --enable-workload-identity --disable-auto-upgrade \
  --kube-config "$KC" --kube-context default --tags purpose=blog-lab series=azure-iot-operations expires=2027-03-05

ISSUER=$("$AZ" connectedk8s show --resource-group "$LAB_RG" --name "$LAB_CLUSTER" --query oidcIssuerProfile.issuerUrl -o tsv)
printf 'kube-apiserver-arg:\n - service-account-issuer=%s\n - service-account-max-token-expiration=24h\n' "$ISSUER" \
  | "$ARCSSH" "sudo install -m 644 /dev/stdin /etc/rancher/k3s/config.yaml"

# Custom Locations RP object id: different in every tenant; must be looked up as a USER, not an SP.
OBJECT_ID=$("$AZ" ad sp show --id bc313c14-388c-4e7d-a58e-70017303ee3b --query id -o tsv)
HOME="$WORK/home" "$AZ" connectedk8s enable-features -n "$LAB_CLUSTER" -g "$LAB_RG" \
  --custom-locations-oid "$OBJECT_ID" --features cluster-connect custom-locations --kube-config "$KC" --kube-context default

"$ARCSSH" "sudo systemctl restart k3s"

# Read-only access for the operator through cluster connect (a single user is bound by UPN).
UPN=$("$AZ" ad signed-in-user show --query userPrincipalName -o tsv)
"$ARCSSH" "export KUBECONFIG=~/.kube/config; kubectl create clusterrole lab-node-reader --verb=get,list,watch --resource=nodes; \
  kubectl create clusterrolebinding lab-operator-view --clusterrole view --user=$UPN; \
  kubectl create clusterrolebinding lab-operator-nodes --clusterrole lab-node-reader --user=$UPN"
