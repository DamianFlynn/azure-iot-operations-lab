# From the Delta tables to Power BI and Fabric (lab session 9, 2026-12-12)

```text
edge broker ── data flow ──► ADLS Gen2, one Delta table per device type
                                 │
                                 ├─► Power BI import model + report          works today, Power BI Pro, no Fabric
                                 └─► OneLake shortcut ─► lakehouse ─┬─► SQL analytics endpoint ─► views
                                                                    └─► Direct Lake model        prepared, not tested
```

| | State |
|---|---|
| Power BI import model over the `solar` table, refreshed in the service | **Built and queried** |
| Power BI report (PBIP project, one page) | **Published. Nobody has seen it rendered yet**: export by API needs a dedicated capacity |
| Fabric lakehouse, shortcuts, SQL views, Direct Lake model | **Prepared, not tested**: needs a trial or paid capacity |

All solar readings here are from the SIMULATED inverter (`docs/node-red-sungrow.md`).

## Power BI without Fabric, without Windows, without a stored secret

```bash
export LAB_SUBSCRIPTION_ID=<subscription>
scripts/analytics-deploy.py check
scripts/analytics-deploy.py powerbi --account <storage account> --yes
scripts/analytics-deploy.py query
```

It creates, through the Fabric and Power BI REST APIs:

1. A workspace, `iot-lab-analytics`. A Power BI Pro licence is enough (many Microsoft 365 plans, Office 365 E5 among them, include it).
2. The **workspace identity**: an Entra service principal that Fabric manages. Learn: "You can create and use a workspace
   identity regardless of the capacity SKU assigned to the workspace" ([Workspace identity](https://learn.microsoft.com/fabric/security/workspace-identity), 2026-11-24).
3. *Storage Blob Data Reader* for that identity on the storage account. Learn asks for it at account level.
4. A connection to the container that signs in as the workspace identity.
5. The semantic model (TMDL) and the report (PBIR) from `analytics/powerbi`, bound to that connection, and a refresh.

The first refresh took 32 seconds for about 1,500 rows in more than 800 files. The model's answers, next to the same
figures computed straight from the Delta table with another tool (`tools/delta_expected.py`):

| Figure | Power BI (DAX) | From the table |
|---|---|---|
| Energy, 11 December | 171.8 kWh | 171.8 kWh |
| Export, 11 December | 41.2 kWh | 41.2 kWh |
| Average power, 11 December, 10:00 | 71.534 kW | 71.534 kW |
| Average power, 11 December, 11:00 | 104.056 kW | 104.056 kW |
| Average power, 11 December, 12:00 | 103.341 kW | 103.294 kW (three repeated readings, which the model drops) |

**Trap: binding the connection.** `bindConnection` compares paths exactly. The connection reports
`https://<account>.dfs.core.windows.net/solar`; the model reports `.../solar/`. Send the path the *model* reports.

### What still needs a person, and which machine

| Step | Where |
|---|---|
| Publish, refresh, query | Any machine with the Azure CLI (done from a Mac) |
| Look at the report, edit it, set a refresh schedule | A browser |
| Open `analytics/powerbi/Solar.pbip` | Power BI Desktop, so Windows. Set the `StorageAccount` parameter first, then sign in with an organizational account that has Storage Blob Data Reader. Not opened in Desktop yet |

Refresh is the limit of this route. "Power BI limits semantic models on shared capacity to eight scheduled daily semantic
model refreshes"; Premium Per User, Premium and Fabric capacity allow 48
([Data refresh in Power BI](https://learn.microsoft.com/power-bi/connect-data/refresh-data), 2026-10-01). Keep Grafana for "what is it doing now"
and use Power BI for days, months and people who live in Power BI.

## Five things an older report got wrong

An earlier delivery of the same design had a Power BI report on nested solar telemetry. Its structure is reused here. Five
of its habits are not, and each one was checked on this lab's data:

| Habit | What it does | Instead |
|---|---|---|
| Load every file ending in `.parquet` | Ignores the transaction log. After 100 commits Delta adds checkpoint files, and they are Parquet too. In Power BI: **5,169 rows instead of 1,550**, 3,616 of them blank. After a compaction or a delete it would also load data that is no longer in the table | `DeltaLake.Table(...)`, which reads the log |
| Use the Blob endpoint because the Data Lake one fails | It was "access forbidden" on one account. Here both endpoints answer the same identity with the same role, and the whole model runs on `dfs`. Learn's connector page and OneLake shortcuts both ask for `dfs` | `AzureStorage.DataLake("https://<account>.dfs.core.windows.net/<container>")` |
| Give the reader *Storage Blob Data Contributor* as well | Not needed: the refresh works with *Reader* alone | Reader |
| `SUM` the daily energy (in SQL) | The inverter's daily figure is a running counter. Summed: **68,247 kWh for a day that made 171.8** | `MAX` per inverter and day |
| "Last 24 hours" measure that takes `MAX(timestamp)` inside the chart | Each point becomes its own "latest", so the chart draws a trailing 24-hour **average**: 1,543 of 1,550 points differ from the reading | Anchor with `ALLSELECTED`, keep the axis with `KEEPFILTERS` |

`MAX` per day has its own limit: if the counter restarts during the day, as the simulator does with its pod, the day
shows the best run and not the total. On 12 December the model says 23.1 kWh while a new run had begun from zero.

## What the edge schema means for the report builder

What is in the lake (`tools/delta_inventory.py`): twelve tables, flat, text and `double` only.

| Table | Columns |
|---|---|
| `solar` | 17 (1,527 rows in 809 commits on the morning of 12 December 2026) |
| `telemetry` | 5 |
| `house-zigbee-climate` / `-climate-v2` | 11 / 12 |
| `house-zigbee-light` / `-plug` / `-trv` | 12 / 14 / 15 |
| `house-zigbee-availability` / `-bridge-event` / `-unhandled` | 4 / 5 / 8 |
| `house-cbus` | 13 |
| `camera-events` | 10 |

**Flatten at the edge.** The older delivery passed nested records through and expanded them in Power Query, one step per
record. That works in an import model, and `analytics/powerquery/expand-nested-records.pq` does it for any depth in one
function (tested in the service on a made-up sample). It stops working when the same table goes to Fabric:

- SQL analytics endpoint: the type table has no struct, map or array, and "Types that aren't listed in the table aren't
  represented as the table columns" ([Data types](https://learn.microsoft.com/fabric/data-warehouse/data-types), 2026-12-01). The column isn't an error. It is absent.
- Direct Lake: "tables don't support complex Delta table column types"
  ([Direct Lake overview](https://learn.microsoft.com/fabric/fundamentals/direct-lake-overview), 2026-11-02).

**Types.**

| In the Delta schema | Power BI import | Fabric SQL endpoint (Learn) | Direct Lake |
|---|---|---|---|
| `double` | decimal number | `float` | decimal number |
| `string` | text | `varchar(8000)` | text |
| time written as ISO text | text, converted in Power Query | `varchar`, converted in the view | **stays text**: no Power Query, so no hour or date column unless the edge writes one |

**When the schema changes.** The data flow refuses a record with a field the schema lacks, and it won't add a column to an
existing table, so a new field means a new table (`house-zigbee-climate-v2`, `docs/house.md`). For the report that is a
second source to append: the old table has no such column, so those rows have no value for it. From here it is reasoning, not
a test: a semantic model keeps the columns
it was saved with, so a new column never breaks a report, and never appears by itself either. A *renamed or removed* one
breaks the refresh, because the query names its columns.

**Small files.** The endpoint here commits every 15 seconds (`latencySeconds: 15`), so `solar` has about two rows per file. Direct Lake
allows 1,000 Parquet files per table up to F32, and on OneLake "refresh fails and the model cannot be queried until the Delta tables are
optimized". At one commit every 15 seconds, that limit is a little over four hours away. Before pointing Direct Lake at
such a table, raise the batching time at the edge or compact the table (which needs write access to it).

## Fabric: prepared, not tested

**Starting the trial needs a person in a browser.** Learn documents no API for it
([Fabric trial capacity](https://learn.microsoft.com/fabric/fundamentals/fabric-trial), 2026-12-03):

1. Open <https://app.fabric.microsoft.com> and sign in with the lab's tenant.
2. Select the account picture, top right, then **Start trial**.
3. Choose the region of the storage account (here North Europe), accept the terms, **Activate**.

It is free for 60 days, F4 or F64 in size, without Copilot or trusted workspace access. It is not guaranteed: "the availability of Fabric trial
capacities and the size of Fabric trial capacities are not guaranteed". When it ends, Fabric items stop, and the Power BI model and report stay.

Then:

```bash
scripts/analytics-deploy.py fabric --account <storage account> --container solar --yes
```

It moves the workspace to the trial, creates the lakehouse `lab`, a shortcut `Tables/solar`, and the Direct Lake model
`SolarDirectLake`. It refuses a paid capacity. Run `analytics/sql/solar-views.sql` on the lakehouse's SQL endpoint for the
three reporting views: current status, hourly power, daily energy. So far the views have been parsed with Microsoft's
Fabric T-SQL parser, and their logic, translated to DuckDB, gives the figures above. The Direct Lake model loads in
Microsoft's TMDL library. Neither has run on Fabric.

Without the trial, the smallest paid capacity is F2: 2 × EUR 0.1732 = **EUR 0.346 per hour** while it runs, about EUR 253
for a month left on (North Europe, Azure retail prices, 2026-12-12). It can be paused.

## The other bridges

Every Fabric row needs a Fabric capacity (trial or paid).

| Bridge | What it is for | Lab evidence | Unproven | Learn |
|---|---|---|---|---|
| **Delta on ADLS Gen2** → Power BI | History, reports, anything that reads Delta | Sessions 5 to 9 | Report seen by a person | [ADLS endpoint](https://learn.microsoft.com/azure/iot-operations/connect-to-cloud/howto-configure-adlsv2-endpoint), 2026-09-17 |
| Data flow → **OneLake** (`FabricOneLake`) | The same Delta table written straight into a lakehouse, without your own storage account | None | All of it. The edge identity needs Contributor on the workspace, and the lakehouse must have schemas off | [OneLake endpoint](https://learn.microsoft.com/azure/iot-operations/connect-to-cloud/howto-configure-fabric-endpoint), 2026-09-17 |
| Data flow → **Fabric Real-Time Intelligence** (eventstream custom endpoint, Kafka) → Eventhouse | Seconds instead of hours; KQL over a stream. Activator, the rule engine on top, belongs to the rules and automation part | None | All of it | [RTI endpoint](https://learn.microsoft.com/azure/iot-operations/connect-to-cloud/howto-configure-fabric-real-time-intelligence), 2026-09-17 |
| Data flow → **Event Hubs** | One stream, many readers. Also a source for an eventstream | Both directions work (session 5) | Event Hubs → eventstream | [Event Hubs endpoint](https://learn.microsoft.com/azure/iot-operations/connect-to-cloud/howto-configure-kafka-endpoint), 2026-09-17; [eventstream source](https://learn.microsoft.com/fabric/real-time-intelligence/event-streams/add-source-azure-event-hubs), 2026-12-07 |
| Data flow → **Event Grid** (MQTT) | Commands and events between cloud and edge. Not a store for a report | Both directions work (session 5) | Event Grid → eventstream | [Eventstream source](https://learn.microsoft.com/fabric/real-time-intelligence/event-streams/add-source-azure-event-grid), 2026-12-07 |
| Data flow → **Azure Data Explorer** | KQL time series without Fabric | None | All of it. Needs a paid full cluster: "The *free cluster* option doesn't work for this scenario" | [ADX endpoint](https://learn.microsoft.com/azure/iot-operations/connect-to-cloud/howto-configure-adx-endpoint), 2026-09-17 |

## Files

| Path | What |
|---|---|
| `analytics/powerbi/` | `Solar.pbip`: import model and report. `SolarDirectLake.SemanticModel`: the Fabric variant |
| `analytics/powerquery/expand-nested-records.pq` | Flattens nested records of any depth |
| `analytics/sql/solar-views.sql` | The three reporting views |
| `scripts/analytics-deploy.py` | Publish, refresh, query, remove |
| `tools/gen_solar_report.py` | Writes the report's files from a short layout |
| `tools/delta_inventory.py`, `tools/delta_expected.py` | What is in the Delta tables; the expected figures |

## Remove it

```bash
scripts/analytics-deploy.py down --account <storage account> --yes     # not run yet
```

Run it **before** the resource group is deleted: the workspace, its identity (an Entra app registration) and the
connections live outside the resource group. The role assignment goes too. Cancel a trial in the browser: account picture → **Cancel trial**.
