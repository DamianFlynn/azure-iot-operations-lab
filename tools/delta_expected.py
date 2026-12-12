#!/usr/bin/env python3
"""Expected values for the Power BI measures and SQL views, from the same Delta table, read two ways.

1. as a Delta table (the transaction log decides which files count);
2. as "every file ending in .parquet", the way the older Power Query did it.

  uv run --no-project --with 'deltalake==1.2.1' --with pyarrow python tools/delta_expected.py --account <storage account>
"""
import argparse
import collections
import os
import shutil
import subprocess

import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.dataset as ds
import pyarrow.parquet as pq
from deltalake import DeltaTable

AZ = os.environ.get("AZ") or shutil.which("az") or os.path.expanduser("~/.local/bin/az")
ap = argparse.ArgumentParser()
ap.add_argument("--account", required=True)
ap.add_argument("--table", default="solar")
a = ap.parse_args()
tok = subprocess.run([AZ, "account", "get-access-token", "--resource", "https://storage.azure.com", "--query",
                      "accessToken", "-o", "tsv"], check=True, capture_output=True, text=True).stdout.strip()
opts = {"account_name": a.account, "bearer_token": tok}
dt = DeltaTable(f"abfss://{a.table}@{a.account}.dfs.core.windows.net/{a.table}", storage_options=opts)
t = dt.to_pyarrow_table()
print(f"As Delta: version {dt.version()}, {t.num_rows} rows, {len(dt.file_uris())} files")

from deltalake.fs import DeltaStorageHandler  # noqa: E402
import pyarrow.fs as pafs  # noqa: E402

fs = pafs.PyFileSystem(DeltaStorageHandler(f"abfss://{a.table}@{a.account}.dfs.core.windows.net/{a.table}", opts))
files = [f.path for f in fs.get_file_info(pafs.FileSelector("", recursive=True)) if f.path.endswith(".parquet")]
ck = [f for f in files if "_delta_log" in f]
extra = 0
for f in ck:
    n = pq.ParquetFile(fs.open_input_file(f))
    extra += n.metadata.num_rows
    print(f"  checkpoint {f.split('/')[-1]}: {n.metadata.num_rows} rows, columns {n.schema_arrow.names}")
print(f"As '*.parquet': {len(files)} files, {t.num_rows + extra} rows, of which {extra} are log actions, not telemetry")

if a.table != "solar":
    raise SystemExit
df = t.to_pylist()
df.sort(key=lambda r: r["timestamp"])
last = df[-1]
print("last reading:", {k: last[k] for k in ("timestamp", "current_power_kw", "daily_generation_kwh", "daily_export_kwh",
                                             "monthly_generation_kwh", "lifetime_generation_kwh", "source", "site_id")})
day = collections.defaultdict(list)
hour = collections.defaultdict(list)
for r in df:
    day[r["timestamp"][:10]].append(r)
    hour[r["timestamp"][:13]].append(r["current_power_kw"])
for d, rs in sorted(day.items()):
    g = [r["daily_generation_kwh"] for r in rs if r["daily_generation_kwh"] is not None]
    print(f"{d}: {len(rs)} rows, daily counter min {min(g):.1f} max {max(g):.1f} last {g[-1]:.1f} SUM {sum(g):.1f}, "
          f"export max {max(r['daily_export_kwh'] for r in rs):.1f}")
for h, v in sorted(hour.items()):
    v = [x for x in v if x is not None]
    print(f"  {h}h n={len(v)} avg={sum(v)/len(v):.3f} max={max(v):.3f}")
dup = len(df) - len({(r["timestamp"], r["inverter_id"]) for r in df})
print("duplicate (timestamp, inverter) rows:", dup)
print("nulls:", {c: t[c].null_count for c in t.column_names if t[c].null_count})
print("sample timestamps:", df[0]["timestamp"], df[-1]["timestamp"], "distinct sources", {r["source"] for r in df})
