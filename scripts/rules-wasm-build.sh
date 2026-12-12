#!/usr/bin/env bash
# Build, test and push the house rules WASM module and its graph definition to the lab registry, all in ACR Tasks.
#   scripts/rules-wasm-build.sh 0.1.0
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
tag="${1:?tag}"; root="$(cd "$(dirname "$0")/.." && pwd)"
acr=$("$AZ" acr list -g "$LAB_RG" --query "[?starts_with(name,'acriotlab')].name | [0]" -o tsv)
ctx=$(mktemp -d); trap 'rm -rf "$ctx"' EXIT
cp -R "$root/operators/houserules/." "$ctx/"; rm -rf "$ctx/target"
cp "$root/rules/house-rules.json" "$ctx/"          # the unit tests run on the real thresholds
sed "s/__TAG__/$tag/" "$root/operators/houserules/graph-houserules.yaml" > "$ctx/graph-houserules.yaml"
"$AZ" acr run --registry "$acr" --file acr-task.yaml --set "tag=$tag" --platform linux/amd64 "$ctx"
for r in lab/houserules lab/graph-houserules; do echo "$r: $("$AZ" acr repository show-tags -n "$acr" --repository "$r" -o tsv | tr '\n' ' ')"; done
