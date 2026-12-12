#!/usr/bin/env python3
"""Inventory of the lab's Delta tables, from their _delta_log only (no Parquet reader, no Spark).

For every container that holds a Delta table: active files, rows, size, commits, protocol, schema, nesting depth,
and the time range of the commits. Both storage endpoints (blob and dfs) are tried first, with the same sign-in.

  python3 tools/delta_inventory.py --account <storage account> [--container <name> ...] [--json out.json]

Sign-in: the Azure CLI context in AZURE_CONFIG_DIR (role needed: Storage Blob Data Reader). The token stays in memory.
"""
import argparse
import collections
import datetime as dt
import json
import os
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

API = "2025-07-05"
AZ = os.environ.get("AZ") or shutil.which("az") or os.path.expanduser("~/.local/bin/az")


def token():
    return subprocess.run([AZ, "account", "get-access-token", "--resource", "https://storage.azure.com",
                           "--query", "accessToken", "-o", "tsv"], check=True, capture_output=True, text=True).stdout.strip()


def get(url, tok):
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + tok, "x-ms-version": API})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.status, r.read()


def blobs(account, container, tok, prefix=""):
    marker, out = "", []
    while True:
        q = urllib.parse.urlencode({"restype": "container", "comp": "list", "prefix": prefix, "marker": marker})
        _, body = get(f"https://{account}.blob.core.windows.net/{container}?{q}", tok)
        root = ET.fromstring(body)
        for b in root.iter("Blob"):
            out.append((b.findtext("Name"), int(b.find("Properties").findtext("Content-Length") or 0)))
        marker = root.findtext("NextMarker") or ""
        if not marker:
            return out


def depth(t):
    if isinstance(t, dict):
        if t.get("type") == "struct":
            return 1 + max([depth(f["type"]) for f in t["fields"]] or [0])
        if t.get("type") == "array":
            return 1 + depth(t["elementType"])
        if t.get("type") == "map":
            return 1 + depth(t["valueType"])
    return 0


def short(t):
    if isinstance(t, str):
        return t
    if t.get("type") == "struct":
        return "struct<" + ", ".join(f"{f['name']}:{short(f['type'])}" for f in t["fields"]) + ">"
    return t.get("type", "?")


def table(account, container, tok):
    names = blobs(account, container, tok)
    logs = sorted(n for n, _ in names if "/_delta_log/" in "/" + n and n.endswith(".json"))
    if not logs:
        return None
    root = logs[0].split("_delta_log/")[0]
    size = dict(names)
    active, schema, proto, times, removed = {}, None, None, [], 0
    schema_changes = 0
    ranges = collections.defaultdict(lambda: [None, None])
    for log in logs:
        _, body = get(f"https://{account}.blob.core.windows.net/{container}/{urllib.parse.quote(log)}", tok)
        for line in body.decode().splitlines():
            a = json.loads(line)
            if "add" in a:
                active[a["add"]["path"]] = a["add"]
            elif "remove" in a:
                active.pop(a["remove"]["path"], None)
                removed += 1
            elif "metaData" in a:
                schema = json.loads(a["metaData"]["schemaString"])
                schema_changes += 1
            elif "protocol" in a:
                proto = a["protocol"]
            elif "commitInfo" in a and a["commitInfo"].get("timestamp"):
                times.append(a["commitInfo"]["timestamp"])
    for a in active.values():
        times.append(a.get("modificationTime", 0))
        st = json.loads(a.get("stats") or "{}")
        for side, i, pick in (("minValues", 0, min), ("maxValues", 1, max)):
            for k, v in (st.get(side) or {}).items():
                if isinstance(v, (int, float, str)):
                    ranges[k][i] = v if ranges[k][i] is None else pick(ranges[k][i], v)
    parquet = [n for n, _ in names if n.endswith(".parquet")]
    rows = sum(json.loads(a.get("stats") or "{}").get("numRecords", 0) for a in active.values())
    iso = lambda ms: dt.datetime.fromtimestamp(ms / 1000, dt.timezone.utc).strftime("%Y-%m-%d %H:%M")
    times = [t for t in times if t]
    return {
        "container": container, "table_path": root.rstrip("/"), "rows": rows, "commits": len(logs),
        "active_files": len(active), "parquet_files_in_folder": len(parquet), "removed": removed,
        "bytes": sum(size.get(root + urllib.parse.unquote(p), 0) for p in active), "checkpoints":
            sum(1 for n, _ in names if ".checkpoint" in n), "metadata_actions": schema_changes, "protocol": proto,
        "columns": [(f["name"], short(f["type"])) for f in schema["fields"]],
        "depth": max(depth(f["type"]) for f in schema["fields"]),
        "first_commit": iso(min(times)) if times else "", "last_commit": iso(max(times)) if times else "",
        "ranges": {k: v for k, v in ranges.items()},
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--account", required=True)
    ap.add_argument("--container", action="append")
    ap.add_argument("--json")
    a = ap.parse_args()
    tok = token()
    print("Endpoints, same identity and role:")
    for name, url in (("blob", f"https://{a.account}.blob.core.windows.net/?comp=list"),
                      ("dfs", f"https://{a.account}.dfs.core.windows.net/?resource=account")):
        try:
            print(f"  {name:5} HTTP {get(url, tok)[0]}")
        except urllib.error.HTTPError as e:
            print(f"  {name:5} HTTP {e.code} {e.headers.get('x-ms-error-code')}")
    cs = a.container
    if not cs:
        _, body = get(f"https://{a.account}.blob.core.windows.net/?comp=list", tok)
        cs = [c.findtext("Name") for c in ET.fromstring(body).iter("Container")]
    out = []
    for c in cs:
        for name, url in (("dfs", f"https://{a.account}.dfs.core.windows.net/{c}?resource=filesystem&recursive=false"),):
            try:
                st = get(url, tok)[0]
            except urllib.error.HTTPError as e:
                st = f"{e.code} {e.headers.get('x-ms-error-code')}"
        try:
            t = table(a.account, c, tok)
        except urllib.error.HTTPError as e:
            print(f"{c}: HTTP {e.code} {e.headers.get('x-ms-error-code')} (dfs listing: {st})")
            continue
        if not t:
            print(f"{c}: no Delta table (dfs listing: {st})")
            continue
        t["dfs_listing"] = st
        out.append(t)
        print(f"{c}: {t['rows']} rows, {len(t['columns'])} columns, depth {t['depth']}, {t['commits']} commits, "
              f"{t['active_files']} active of {t['parquet_files_in_folder']} files, {t['bytes']} bytes, "
              f"{t['first_commit']}..{t['last_commit']}, path '{t['table_path']}', dfs {st}, "
              f"checkpoints {t['checkpoints']}, removed {t['removed']}, protocol {t['protocol']}")
        print("   " + ", ".join(f"{n}:{ty}" for n, ty in t["columns"]))
    if a.json:
        with open(a.json, "w") as f:
            json.dump(out, f, indent=1)


if __name__ == "__main__":
    sys.exit(main())
