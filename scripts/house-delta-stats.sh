#!/usr/bin/env bash
# Part 10: what the newest commits of one house Delta table hold, column by column, from the _delta_log stats only
# (rows, nulls, min, max per data file). Answers "did the new column arrive?" without Spark or a parquet reader.
#   scripts/house-delta-stats.sh <table> [last-N-commits, default 1] [column ...]
set -euo pipefail
. "$(dirname "$0")/lib.sh"
assert_lab_subscription
t="${1:?table, e.g. house-zigbee-climate}"; last="${2:-1}"; shift $(( $# > 1 ? 2 : 1 ))
SA=$("$AZ" storage account list -g "$LAB_RG" --query "[?isHnsEnabled].name | [0]" -o tsv)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
logs=$("$AZ" storage fs file list -f "$t" --account-name "$SA" --auth-mode login --recursive true \
         --query "[?contains(name,'_delta_log/') && ends_with(name,'.json')].name" -o tsv | sort | tail -n "$last")
for p in $logs; do
  "$AZ" storage fs file download -f "$t" -p "$p" -d "$work/l.json" --overwrite --account-name "$SA" --auth-mode login >/dev/null 2>&1
  echo "== ${p##*/}"
  python3 -I -c '
import json, sys
cols = sys.argv[2:]
for line in open(sys.argv[1]):
    r = json.loads(line)
    if "metaData" in r:
        names = [f["name"] for f in json.loads(r["metaData"]["schemaString"])["fields"]]
        print("  schema:", ", ".join(names))
    if "add" in r:
        s = json.loads(r["add"]["stats"])
        print("  file rows", s["numRecords"])
        for c in cols or sorted(s.get("nullCount", {})):
            print("   %-22s nulls %-4s min %-26s max %s" % (c, s.get("nullCount", {}).get(c), s.get("minValues", {}).get(c), s.get("maxValues", {}).get(c)))
' "$work/l.json" "$@"
done
