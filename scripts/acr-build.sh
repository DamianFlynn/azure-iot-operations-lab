#!/usr/bin/env bash
# Build an image in the lab registry with ACR Tasks (runs in Azure; no Docker on the operator host).
#   scripts/acr-build.sh <context-dir> <repository> <tag>
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
ctx=$1; repo=$2; tag=$3
acr=$("$AZ" acr list -g "$LAB_RG" --query "[?starts_with(name,'acriotlab')].name | [0]" -o tsv)
"$AZ" acr build --registry "$acr" --image "$repo:$tag" --platform linux/amd64 "$ctx"
"$AZ" acr repository show-tags -n "$acr" --repository "$repo" -o tsv
