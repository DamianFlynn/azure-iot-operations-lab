#!/usr/bin/env bash
# Run ON THE LAB VM (sudo). LAB-ONLY: a real edge server has no Azure IMDS, so this step exists only
# because the lab "edge server" is an Azure VM in Arc evaluation mode.
# Why: ufw's `deny out` (arc-eval-prep.sh) covers the host's OUTPUT chain only. Pod traffic is
# FORWARDed, so pods still reached the Azure VM's IMDS (HTTP 200, session 1). Pods could then pick up
# the Azure VM's identity instead of the Arc/workload identity.
# How: the same idea as AKS "Block pod access to the IMDS endpoint" (Learn, updated 2026-06-11):
# iptables rules on the node for NON-host-network pods. The rule sits in the mangle table's FORWARD
# chain, which runs before filter FORWARD. So the ACCEPT rules that kube-router, flannel and
# kube-proxy insert at boot can't jump ahead of it, and traffic to a node-local 169.254.x address
# (INPUT, not FORWARD) is untouched. Host-network pods are already blocked by the ufw OUTPUT rule.
set -euo pipefail
POD_CIDR="${POD_CIDR:-10.42.0.0/16}"   # K3s default cluster-cidr
sudo tee /etc/systemd/system/iot-lab-block-pod-imds.service >/dev/null <<UNIT
[Unit]
Description=LAB ONLY: block pod (non-host-network) access to the Azure IMDS endpoints
After=network-pre.target
Before=k3s.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c 'for ip in 169.254.169.254 169.254.169.253; do iptables -t mangle -C FORWARD -s $POD_CIDR -d \$ip/32 -j DROP 2>/dev/null || iptables -t mangle -I FORWARD 1 -s $POD_CIDR -d \$ip/32 -j DROP; done'
ExecStop=/bin/sh -c 'for ip in 169.254.169.254 169.254.169.253; do iptables -t mangle -D FORWARD -s $POD_CIDR -d \$ip/32 -j DROP 2>/dev/null || true; done'

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable --now iot-lab-block-pod-imds.service
sudo iptables -t mangle -S FORWARD
