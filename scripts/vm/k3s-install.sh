#!/usr/bin/env bash
# Run ON THE LAB VM as the admin user (sudo). Installs K3s on the pinned 1.36 line and applies the
# host settings from Learn "Prepare a cluster for Azure IoT Operations" (updated 2026-11-11, read 2026-12-10).
set -euo pipefail
K3S_CHANNEL="${K3S_CHANNEL:-v1.36}"

# 1. K3s, pinned to a minor line (never `stable` on an AIO node).
curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL="$K3S_CHANNEL" sh -

# 2. kubectl came with K3s.
kubectl version --client

# 4. Kubeconfig for the admin user (Learn's exact steps).
mkdir -p ~/.kube
sudo KUBECONFIG=~/.kube/config:/etc/rancher/k3s/k3s.yaml kubectl config view --flatten > ~/.kube/merged
mv ~/.kube/merged ~/.kube/config
chmod 0600 ~/.kube/config
export KUBECONFIG=~/.kube/config
kubectl config use-context default
sudo chmod 644 /etc/rancher/k3s/k3s.yaml   # NB: K3s rewrites the file 0600 on every restart

# 5. inotify limits (Learn's values, appended to /etc/sysctl.conf).
echo fs.inotify.max_user_instances=8192 | sudo tee -a /etc/sysctl.conf
echo fs.inotify.max_user_watches=524288 | sudo tee -a /etc/sysctl.conf
# 6. Learn: "increase the file descriptor limit": echo fs.file-max = 100000 | sudo tee -a /etc/sysctl.conf
#    NOT applied: on Ubuntu 24.04 with the 7.0 azure kernel fs.file-max already defaults to
#    9223372036854775807, so 100000 would LOWER it. Only raise it if the current value is lower.
if [ "$(cat /proc/sys/fs/file-max)" -lt 100000 ]; then echo fs.file-max = 100000 | sudo tee -a /etc/sysctl.conf; fi
sudo sysctl -p

kubectl wait --for=condition=Ready node --all --timeout=300s
kubectl get nodes -o wide
sysctl fs.inotify.max_user_instances fs.inotify.max_user_watches fs.file-max
