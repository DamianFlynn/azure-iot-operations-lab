#!/usr/bin/env bash
# Parts 9 and 10: rows per house Delta table, from each table's _delta_log (sum of numRecords over the commits), signed in as
# the operator (Storage Blob Data Reader on the containers). No Spark, no parquet reader needed.
#   scripts/house-delta-count.sh [table ...]      default: every house-* container; any other Delta container
#                                                 works too, e.g. telemetry or solar
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
SA=$("$AZ" storage account list -g "$LAB_RG" --query "[?isHnsEnabled].name | [0]" -o tsv)
tables=("$@")
[ ${#tables[@]} -gt 0 ] || tables=($("$AZ" storage container list --account-name "$SA" --auth-mode login --query "[?starts_with(name,'house-')].name" -o tsv))
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
for t in "${tables[@]}"; do
  logs=$("$AZ" storage fs file list -f "$t" --account-name "$SA" --auth-mode login --recursive true \
           --query "[?contains(name,'_delta_log/') && ends_with(name,'.json')].name" -o tsv 2>/dev/null || true)
  n=0; c=0
  for p in $logs; do
    "$AZ" storage fs file download -f "$t" -p "$p" -d "$work/l.json" --overwrite --account-name "$SA" --auth-mode login >/dev/null 2>&1
    n=$((n + $(python3 -I -c 'import json,sys; print(sum(json.loads(json.loads(l)["add"]["stats"])["numRecords"] for l in open(sys.argv[1]) if "\"add\"" in l))' "$work/l.json")))
    c=$((c + 1))
  done
  printf "%-28s %8s rows in %4s commits\n" "$t" "$n" "$c"
done
