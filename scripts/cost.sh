#!/usr/bin/env bash
# Read-only cost check for the IoT lab subscription: MTD actual (by RG) and month forecast.
. "$(dirname "$0")/lib.sh"
S=$LAB_SUBSCRIPTION_ID
U="https://management.azure.com/subscriptions/$S/providers/Microsoft.CostManagement"
FROM=$(date -u +%Y-%m-01); TO=$(date -u -v+1m -v1d -v-1d +%Y-%m-%d)
try() { for i in 1 2 3 4 5; do out=$("$@" 2>&1) && { echo "$out"; return 0; }; echo "$out" | grep -q 429 || { echo "$out"; return 1; }; sleep $((i*20)); done; echo "$out"; return 1; }
echo "== actual month-to-date by resource group ($FROM..today)"
try $AZ rest --method post --url "$U/query?api-version=2023-11-01" --body "{\"type\":\"ActualCost\",\"timeframe\":\"MonthToDate\",\"dataset\":{\"granularity\":\"None\",\"aggregation\":{\"c\":{\"name\":\"Cost\",\"function\":\"Sum\"}},\"grouping\":[{\"type\":\"Dimension\",\"name\":\"ResourceGroupName\"}]}}" --query "properties.rows" -o json
echo "== forecast incl. actual ($FROM..$TO)"
try $AZ rest --method post --url "$U/forecast?api-version=2023-11-01" --body "{\"type\":\"ActualCost\",\"timeframe\":\"Custom\",\"timePeriod\":{\"from\":\"${FROM}T00:00:00Z\",\"to\":\"${TO}T23:59:59Z\"},\"dataset\":{\"granularity\":\"Monthly\",\"aggregation\":{\"c\":{\"name\":\"Cost\",\"function\":\"Sum\"}}},\"includeActualCost\":true,\"includeFreshPartialCost\":false}" --query "properties.rows" -o json
