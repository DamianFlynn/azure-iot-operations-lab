#!/usr/bin/env python3
"""Runs T-SQL on the SQL analytics endpoint of the lab's lakehouse, signed in as the Azure CLI user. No ODBC install needed.

  uv run --no-project --with mssql-python python tools/fabric_sql.py --file analytics/sql/solar-views.sql
  uv run --no-project --with mssql-python python tools/fabric_sql.py --query "SELECT * FROM dbo.vw_daily_energy_summary"

It first asks Fabric to sync the endpoint's metadata, so new tables and columns are there. --file is split at GO.
"""
import argparse
import importlib.util
import pathlib
import re
import struct
import time

import mssql_python

spec = importlib.util.spec_from_file_location("deploy", pathlib.Path(__file__).resolve().parent.parent / "scripts/analytics-deploy.py")
d = importlib.util.module_from_spec(spec)
spec.loader.exec_module(d)


def endpoint(workspace, lakehouse="lab"):
    ws = d.need_workspace(workspace)["id"]
    lake = d.find(d.call("GET", f"/v1/workspaces/{ws}/lakehouses")["value"], lakehouse)
    return ws, d.call("GET", f"/v1/workspaces/{ws}/lakehouses/{lake['id']}")["properties"]["sqlEndpointProperties"]


def connect(server, database="lab"):
    raw = d.az("account", "get-access-token", "--resource", "https://database.windows.net", "--query", "accessToken", "-o", "tsv").encode("utf-16-le")
    return mssql_python.connect(f"Server={server};Database={database};Encrypt=yes", autocommit=True,
                                attrs_before={1256: struct.pack("<I", len(raw)) + raw})  # 1256: SQL_COPT_SS_ACCESS_TOKEN


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--workspace", default="iot-lab-analytics")
    ap.add_argument("--file")
    ap.add_argument("--query", action="append", default=[])
    ap.add_argument("--no-sync", action="store_true")
    a = ap.parse_args()
    ws, end = endpoint(a.workspace)
    if not a.no_sync:
        t = time.time()
        r = d.call("POST", f"/v1/workspaces/{ws}/sqlEndpoints/{end['id']}/refreshMetadata", {})
        bad = [x["tableName"] for x in r.get("value", []) if x.get("status") == "Failure"]
        print(f"metadata sync: {time.time() - t:.0f} s, {len(r.get('value', []))} tables, failed: {bad or 'none'}")
    cur = connect(end["connectionString"]).cursor()
    for batch in re.split(r"(?m)^GO\s*$", pathlib.Path(a.file).read_text()) if a.file else []:
        if re.sub(r"(?m)^--.*$", "", batch).strip():
            cur.execute(batch)
            print("ran:", re.search(r"(?mi)^(CREATE[^\n]*)", batch).group(1))
    for q in a.query:
        t = time.time()
        cur.execute(q)
        rows = cur.fetchall()
        print(f"\n{q}\n  {' | '.join(c[0] for c in cur.description)}")
        for r in rows:
            print("  " + " | ".join(str(v) for v in r))
        print(f"  ({len(rows)} rows, {time.time() - t:.1f} s)")


if __name__ == "__main__":
    main()
