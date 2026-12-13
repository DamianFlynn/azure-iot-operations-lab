# Data flows: the edge broker to the cloud and back (lab session 5)

```text
ESPHome-style device ──► house Mosquitto ──bridge (X.509)──► AIO broker (edge) ──data flows──► Event Hubs (Kafka)
                                                                 ▲   │                       ├► ADLS Gen2, Delta table
Event Grid MQTT client ── cmd/<site>/<node>/<switch> ──► Event Grid ─┘   └───────────────────► └► Event Grid MQTT
```

| Layer | What | Cost while on |
|---|---|---|
| `infra/cloud-sinks` (always) | Container `telemetry` in the ADLS Gen2 account, Delta schema `lab-telemetry-delta:1` in the schema registry, roles | pennies |
| `infra/cloud-sinks` (`LAB_EVENTHUBS=true`) | Event Hubs Standard, 1 TU, hub `telemetry`, local auth off | EUR 0.0273/h + EUR 0.0255 per million events |
| `infra/cloud-sinks` (`LAB_EVENTGRID=true`) | Event Grid namespace with MQTT, topic space `lab` (`lab/#`, `cmd/#`), optional X.509 test client | EUR 0.0365/h + EUR 0.91 per million MQTT operations |
| `infra/aio/dataflows.bicep` | Endpoints `adls-delta`, `eventhubs`, `eventgrid`; profile `lab-cloud` (1 instance); five flows | (AIO node meter) |

Every endpoint authenticates as the AIO cloud-connection identity (`id-iot-lab-aio-cloud`, federated to the `aio-dataflow` service account). There are no keys or connection strings anywhere.

**The transform** (all three cloud flows):
- keep every field;
- add `temperatureF = temperatureC * 9/5 + 32`;
- add `sourceTopic` from `$metadata.topic`.

**Trap: a map entry *moves* its input.** Even with the `*` pass-through, `temperatureC → temperatureF` removed `temperatureC`. The first Delta commit shows it null in all three records. Map it to itself as well to keep it.

## Try it with a plain MQTT client

`scripts/dataflow-test.sh` does all of this with `tools/mqtt5_probe.py` through an Arc SSH tunnel. With mosquitto clients and the same certificates, a reader would type:

```bash
# edge -> cloud: a device publishes JSON on the AIO listener (X.509, client id = certificate CN)
mosquitto_pub -h <listener> -p 8883 --cafile aio-ca.pem --cert sensor-01.pem --key sensor-01.key -i sensor-01 -V mqttv5 \
  -t lab/edge01/sensor-01/telemetry -m '{"deviceId":"sensor-01","temperatureC":21.5,"humidity":43}'

# ...arrives transformed on Event Grid (the test client authenticates by thumbprint; username = its authentication name)
mosquitto_sub -h <namespace>.<region>-1.ts.eventgrid.azure.net -p 8883 --cafile /etc/ssl/cert.pem \
  --cert eg-operator-probe.pem --key eg-operator-probe.key -u operator-probe -i eg-watch -V mqttv5 -t 'lab/#' -v
#   lab/edge01/sensor-01/telemetry {"deviceId":"sensor-01","humidity":43,"sourceTopic":"lab/edge01/sensor-01/telemetry","temperatureC":21.5,"temperatureF":70.7}

# ...and is echoed back from Event Hubs onto the edge (reader: SAT, MQTT 5 enhanced auth)
mosquitto_sub -h <listener> -p 8883 --cafile aio-ca.pem -V mqttv5 -i reader -t 'lab/edge01/cloud/#' -v \
  -D CONNECT authentication-method K8S-SAT -D CONNECT authentication-data "$(cat reader.jwt)"

# cloud -> edge -> device: an Event Grid client sends a command; the device on the house broker switches
mosquitto_pub -h <namespace>.<region>-1.ts.eventgrid.azure.net -p 8883 --cafile /etc/ssl/cert.pem \
  --cert eg-operator-probe.pem --key eg-operator-probe.key -u operator-probe -i eg-cmd -V mqttv5 \
  -t cmd/edge01/esp32-sim/relay -m ON
mosquitto_sub -h mosquitto.lab-home -t 'esp32-sim/switch/relay/#' -v      # on the house broker
#   esp32-sim/switch/relay/command ON
#   esp32-sim/switch/relay/state ON
```

**The Delta table:** `az storage fs file list -f telemetry --account-name <account> --auth-mode login --recursive true` shows `telemetry/_delta_log/*.json` and `part-*.snappy.parquet`. Each commit's `add.stats` carries the record count and min/max per column.

## Fabric: documented, not tested

Learn (*Configure data flow endpoints for Microsoft Fabric OneLake*, updated 2026-09-17) needs:
- a Fabric **workspace other than "My workspace"** with a lakehouse (schemas off), which means a Fabric capacity;
- the AIO identity as workspace **Contributor**;
- the tenant setting allowing service principals to use Fabric APIs.

The endpoint is `endpointType: 'FabricOneLake'`, host `https://onelake.dfs.fabric.microsoft.com`, `oneLakePathType: 'Tables'`, Delta with a schema, exactly like the ADLS flow. Untested here: it needs paid (or trial) capacity.

## Enrichment from a state store dataset (session 7a)

Flow `solar-enriched`: every solar reading is matched with a record from a reference dataset in the broker's state
store (`site_id == site`) and republished on the edge broker with the site's name, time zone and installed capacity,
plus `capacity_factor = kW / kWp`:

```
lab/edge01/solar/sungrow-sim/telemetry   {"site_id":"edge01","current_power_w":47903, ...}
lab/edge01/solar/sungrow-sim/enriched    {..., "site_name":"Lab edge 01 (simulated inverter)","site_timezone":"UTC",
                                          "capacity_kwp":150,"capacity_factor":0.3193}
```

- The dataset is JSON lines (`datasets/sites.jsonl`) under the key `lab_sites`, loaded with the state store protocol
  (`tools/mqtt5_probe.py statestore-set`: RESP3 payload, response topic, correlation data, `__ts` clock). No CLI to
  install.
- Authorization: the `operator` role may publish to the state store request topic, subscribe to its own response
  topic, and read/write keys `lab_*` only. A read of another key returns `-ERR not authorized`.
- **Trap: Learn's alias form `key: '<state store key> as <alias>'` did not work on 1.5.45.** The data flow registered
  the alias as the key (`Context-Dataset 'sites' with key 'sites'`, then `State store client duplicate observe`), read
  6 messages a minute and wrote none. A plain key that is also a valid reference (`lab_sites`) works.
- The data flow reads the dataset once and then follows changes through state store notifications.

Run: `scripts/dataflow-enrich.sh`.

## When the data flow is down (session 7a)

`scripts/dataflow-buffer-test.sh` deletes the data flow pod while Node-RED keeps publishing every 10 s and a client
listens to the enriched output. Twice, nothing was lost: the three readings published while the pod was gone
arrived together as soon as the new pod connected, 3–23 s late, then the stream went on as before. The broker holds
the data flow's queue while it is away.

This lab's broker has **no disk-backed message buffer**: Learn ("Disk-backed message buffer", 2026-06-04) says it
"can't be changed after deployment", only set with `az iot ops create --broker-config-file`. So the queue above was
in memory. The disk spill (a queue larger than memory, or a long cloud outage) is not tested: it needs a new
instance.

## Devices in Grafana (not AIO health)

House devices → Mosquitto → **Telegraf** (`k8s/device-metrics/telegraf.yaml`, official image by digest) → Prometheus metrics, e.g. `esphome_sensor_value{node="esp32-sim",sensor="temperature"}`. The cluster's managed Prometheus agent scrapes them (`ama-metrics-prometheus-config`) into the Azure Monitor workspace, and Managed Grafana graphs them (`grafana/dashboards/edge-devices.json`). Deploy with `scripts/device-metrics.sh`, which also makes Telegraf's client certificate: the pod doesn't start without that secret, and Node-RED isn't needed for it. Import and render with `scripts/grafana-dashboard.sh` while Grafana is on.

| Route to a device graph | Monthly cost for a few devices | Why not (or why) |
|---|---|---|
| **Telegraf → managed Prometheus → Azure Monitor workspace → Grafana** (chosen) | cents (ingestion EUR ~0.15 per 10 M samples) + Grafana only while on | Reuses what the lab already has; works offline-tolerant at the edge |
| Event Hubs → Azure Data Explorer (free cluster) → Grafana ADX plugin | free cluster, + Event Hubs EUR ~20/month always on | The free cluster is personal (not an ARM resource, no Bicep) |
| Event Hubs → Fabric Eventhouse → Grafana / Real-Time dashboards | Fabric capacity (F2 is about EUR 0.36/h while on) | Paid capacity |
| Logs ingestion API / DCR → Log Analytics → Grafana | ~EUR 2.3/GB | Needs a custom pusher: data flows don't write to Log Analytics |
