# The replayed house: Zigbee2MQTT and C-Bus, one device type at a time (series part 6)

The house's own MQTT traffic was captured for a day (Zigbee2MQTT and the C-Bus bridge cbus2-mqtt, read-only) and
is **replayed** into the lab's house-broker stand-in, which is bridged to the Azure IoT Operations broker as in part
5. The capture is private and not in this repo (`tests/fixtures/house-synthetic.jsonl` is a tiny synthetic stand-in
with the same shapes). Nothing is ever sent toward the real house.

This page is built the way the post tells it: **one device type at a time**, each step a separate PR. Each step
records what was added, what did not change, the commands, and a check that the earlier types still flow.

## The design choice that makes this incremental

- **One schema and one data flow per device type**, all reading the same source topic
  (`lab/<site>/house/zigbee2mqtt/+`, Zigbee2MQTT's own layout) and each keeping only its own type. Adding a type
  adds one schema, one table and one flow; nothing that exists is edited.
- **The device type comes from the house itself**: Zigbee2MQTT's retained `bridge/devices` document lists every
  device and what it *exposes*. `scripts/house-dataset.sh` turns it into a state store dataset (`lab_z2m_devices`:
  IEEE address, friendly name, model, vendor, type) that every flow uses for enrichment and routing.
- **Unknown types are not lost silently**: an "unhandled" flow keeps one row per message whose type no flow takes
  yet (step 1 onwards), so a new device type shows up in a table before anyone writes a schema for it.
- **Shared, written once**: the bridge, the dataset, the identity rule (device key = IEEE address, label = friendly
  name) and the common columns (`ts, site, deviceId, label, model, vendor, deviceClass, sourceTopic`).

The alternative, one wide schema for all types, would be one table and one flow, but every new type would change
that schema (a new version for everyone), every column would be null for most rows, and a mistake in one type's
mapping would stop all of them: in a Delta flow a record with a field the schema doesn't declare is dropped.

## Step 0: replay plumbing (no schema yet)

| Added | Why |
|---|---|
| `tools/mqtt_replay.py` | Standard-library replayer: merges capture files by time, publishes the retained bridge documents first, `--speed`, `--collapse-gaps`, `--start/--end`, `--only <topic prefix>`, `--virtual-clock` (rewrites `last_seen` to replay start + capture time, so a 10 s report stays 10 s apart even at 60x) |
| `k8s/home-broker/house-sim.yaml`, `scripts/house-replay.sh` | A pod next to the stand-in broker that holds the capture (copied in at run time) and runs the replay |
| `k8s/home-broker/mosquitto.yaml` | Bridge OUT: `zigbee2mqtt/+`, `+/availability`, `bridge/{devices,info,state,event}` under `lab/edge01/house/` |
| `infra/aio/broker-external.bicep` | The bridge role may publish `lab/<site>/house/zigbee2mqtt/#` |
| `tools/z2m_devices_dataset.py`, `scripts/house-dataset.sh` | `bridge/devices` (retained, read from the AIO broker) -> dataset `lab_z2m_devices` in the state store |
| `tools/mqtt5_probe.py --payload-only` | Read a retained document raw |

Nothing schema-specific: the bridge and the dataset work for any device type.

```bash
scripts/deploy.sh broker-external && scripts/home-broker.sh
HOUSE_SAMPLES=<capture dir> scripts/house-replay.sh setup
scripts/house-replay.sh run --start 0 --end 600 --speed 10   # ten capture minutes, all types
scripts/house-dataset.sh
```

## Step 1: the first device type, temperature and humidity sensors (post A ends here)

**Learn the schema** from the two places the house describes it (`tools/z2m_schema_learn.py <bridge-devices.json>
<capture> --cls climate`): what the devices *declare* in `exposes`, and what they *send*.

| Property | Declared (exposes) | Sent | Decision |
|---|---|---|---|
| `temperature` | numeric, °C, access 5 (read + published) | every message, number | keep |
| `humidity` | numeric, %, access 5 | every message, number | keep |
| `battery` | numeric 0..100, %, access 5 | every message, number | keep |
| `linkquality` | numeric 0..255, lqi, access 1 | every message, number | not yet (it comes in as schema version 2, step 5) |
| `temperature_calibration`, `humidity_calibration` | numeric, access 7 (settable) | every message | drop: settings, not readings |
| `voltage`, `temperature_units` | numeric mV / enum | 5 % of messages (one of the two models) | drop |
| `device`, `last_seen`, `update` | not declared | every message | Zigbee2MQTT's envelope: `device` gives the identity, `last_seen` the time |

**Implement:** one schema (`lab-house-zigbee-climate-delta` v1: the common columns plus `temperature, humidity,
battery`), one table, one data flow that reads every Zigbee2MQTT device topic, looks the device up in the dataset and
keeps only `climate`; Telegraf exports `temperature` and `humidity`; dashboard panel 1. Plus, once, the "unhandled"
table and flow (empty for now).

| Added | Size |
|---|---|
| `infra/cloud-sinks/main.bicep`: shared house section + `zigbee-climate` (+ `zigbee-unhandled`) | +95 lines, of which the climate type is 6 |
| `infra/aio/dataflows.bicep`: shared map, dataset, flow loop, unhandled flow + the climate entry | +100 lines, of which the climate type is 8 |
| `k8s/device-metrics/telegraf.yaml`, `grafana/dashboards/house.json` | one input, one panel |

```bash
scripts/deploy.sh cloud-sinks && scripts/deploy.sh dataflows
kubectl apply -f k8s/device-metrics/telegraf.yaml
scripts/house-replay.sh run --only zigbee2mqtt/temperature-humidity- --start 0 --end 21600 --speed 120   # 6 h in 3 min
scripts/house-delta-count.sh house-zigbee-climate house-zigbee-unhandled
```

**Result:** 674 climate messages in the first six capture hours, **674 rows** in `house-zigbee-climate`, 0 unhandled.
Every column filled: `deviceId` (IEEE address) and `label` from the message's `device` block, `model`, `vendor` and
`deviceClass` from the dataset, `ts` from `last_seen` (on the replay's virtual clock).

Dashboard panel 1: `grafana/house-step1-temperatures.png` (six capture hours compressed into three minutes).

---

*Part 7 starts here: growing the environment.*

## Step 2: a second device type joins, lights

**Before anything is prepared for it.** The house adds lights (replay: climate and light, capture hours 6–12):

| Table | Rows added |
|---|---|
| `house-zigbee-climate` | +694 (all of them: the first type is untouched) |
| `house-zigbee-unhandled` | **+3,476**: every light message, with `deviceClass = light`, `label` light-01..22, `model` and `vendor` from the dataset |

Nothing was lost and nothing failed: the climate flow ignored the lights, and the unhandled table shows what
arrived, from which devices, of which model. That table is how you notice a new type.

**Learn** (`z2m_schema_learn.py --cls light`, 22 lights, 9 models): `state` (binary, sent as `"ON"`/`"OFF"`),
`brightness` (0..254) and `color_temp` (mired) are declared and sent. **The two sources disagree**: `color_mode` is sent
in 73 % of messages but not declared (kept: it says whether `brightness` or `color_temp` is the live setting), and
`philips_raw` is sent by one vendor's lights, not declared (dropped). Fourteen declared properties (effects, startup
levels, hue/saturation, x/y) were never sent in the day.

**Implement:** one more entry in `houseTables` (6 lines) and in `zigbeeFlows` (8 lines), `state` and `brightness` in
Telegraf (plus an ON/OFF-to-1/0 mapping), dashboard panel 2.

**What did NOT change:** the bridge, the dataset, the climate schema, the climate flow, the shared map. The unhandled
flow's filter is generated from `zigbeeFlows`, so it now also skips lights without being edited. What-if shows `+`
for the light schema, table and flow only; the `~` lines on existing resources are read-only status noise.

```bash
scripts/deploy.sh cloud-sinks && scripts/deploy.sh dataflows && kubectl apply -f k8s/device-metrics/telegraf.yaml
scripts/house-replay.sh run --only zigbee2mqtt/temperature-humidity-,zigbee2mqtt/light- --start 43200 --end 64800 --speed 120
scripts/house-delta-count.sh house-zigbee-climate house-zigbee-light house-zigbee-unhandled
```

**Result (capture hours 12–18):** climate **+714** (all), light **1,555** (all), unhandled **+0**. Panel 2:
`grafana/house-step2-lights.png`.

## Step 3: metering plugs, and the volume question

**Learn** (`--cls plug`, 6 plugs, one model): `state, power, current, voltage, energy_today, total_energy` (and month,
yesterday, output-energy variants) are declared and sent; nine overload settings (access 7) arrive in every message;
`ac_current_current_value` is sent but not declared. **Disagreement in kind**: `state` and `network_indicator` are
both declared *binary*, but one arrives as `"ON"/"OFF"` and the other as `true/false`: a schema must follow what is
sent, not the declared type name.

**The volume.** All six plugs were **off at 0 W for the whole day**, and each still reported every 10 s: together 62 %
of the house's device messages and 67 % of its bytes, for a voltage that moves by a few tenths of a volt
(`grafana/house-step3-plugs.png`). Over the day (`tools/house_traffic_stats.py` on the capture, 21.4 h):

| Stream | Raw messages | Raw MB | As the cloud shape, MB | After the edge filter: messages | MB |
|---|---:|---:|---:|---:|---:|
| plugs (downsampled to 1/min) | 47,756 | 62.85 | 12.54 | 7,787 | 2.05 |
| lights (change-only) | 14,301 | 9.58 | 3.36 | 1,212 | 0.28 |
| climate (change-only) | 2,522 | 1.93 | 0.59 | 876 | 0.20 |
| TRVs (change-only, step 4) | 9,539 | 18.89 | 3.34 | 1,105 | 0.39 |
| **per 24 h, all Zigbee and C-Bus** | **85,930** | **104.6** | **22.6** | **12,809** | **3.3** |

Two levers, in this order: projecting each message to its type's cloud shape (drops Zigbee2MQTT's `device` block and
settings) cuts bytes by 78 %; filtering at the edge cuts messages by 85 % and bytes by a further 85 %.

**Implement the filter, two ways, each where it fits:**

- **Plugs: downsample in the data flow.** A built-in filter can't see the previous message, but it can read the time:
  keep the report whose `last_seen` second is 00–09 (`str::substring($2, 17, 18) != "0"` drops the rest): one a
  minute per plug. (`second_of_minute()`, `window` and `throttle` exist in data flow *graphs* only.)
- **Climate and lights: change-only in Node-RED** (`nodered/`, tab "House: change-only"). Dropping repeats needs the
  previous value, which a built-in data flow doesn't keep. Node-RED learns each device's type from the retained
  `bridge/devices`, compares that type's mapped fields with the last message, and republishes the original payload on
  `lab/<site>/house-edge/...` only on a change. The climate and light flows switch source to that stream (one word
  each). The gateway role may now read `house/#` and write `house-edge/#`.

**Measured in the lab** (capture hours 18–21.4, plugs, lights and climate replayed at 120x):

| | Raw on the edge broker | Sent on by the edge | Rows in Delta |
|---|---:|---:|---:|
| plugs | 8,267 | (downsampled in the flow) | **1,306** (16 %) |
| lights | 3,804 | **768** (20 %) | +768 |
| climate | 440 | **174** (40 %) | +174 |
| unhandled | | | +0 |

**In cost terms** (list prices, EUR, North Europe, read 2026-12-12: Event Hubs Standard ingress EUR 0.0255 per
million events, throughput unit EUR 0.0273 an hour; ADLS Gen2 hot LRS EUR 0.0201 per GB-month):

- One house: Event Hubs ingress about EUR 0.07 a month raw against EUR 0.01 filtered; the fixed EUR 20 a month per
  throughput unit dwarfs both. Storage grows by about 3.1 GB a month raw JSON against 0.1 GB (Delta compresses more).
  For one house, filtering saves cents, not euros.
- A thousand houses: 2.6 billion events a month raw (EUR 66) against 0.38 billion (EUR 10); 1.2 MB/s raw needs two
  throughput units, 0.04 MB/s fits in one; storage grows by 3.1 TB a month against 0.1 TB. The point of filtering is
  the fleet, and a clean signal: 7,787 plug rows a day that say "off" are still 7,787 rows too many.

**What did NOT change:** the bridge, the dataset, the schemas of steps 1–2. Added: the plug table entry (9 lines),
its flow entry (10 lines), the Node-RED tab, two topics in the gateway rule.

```bash
scripts/deploy.sh broker-external && scripts/deploy.sh cloud-sinks && scripts/deploy.sh dataflows
python3 nodered/gen_flows.py nodered/flows.json && scripts/node-red.sh     # or: refresh ConfigMap nodered-flows + restart
scripts/house-replay.sh run --only zigbee2mqtt/temperature-humidity-,zigbee2mqtt/light-,zigbee2mqtt/plug-power- --start 64800 --end 90000 --speed 120
scripts/house-watch.sh 'lab/edge01/house/#' 230 & LPORT=18885 scripts/house-watch.sh 'lab/edge01/house-edge/#' 230
```

## Step 4: radiator valves, and commands from the cloud to the device

**Learn** (`--cls trv`, 25 valves, three models): the models share `local_temperature`, `occupied_heating_setpoint`,
`system_mode`, `battery`; `running_state` and `external_temperature_input` come from two of the three, the valve
position from one. **Disagreements**: `away_preset_temperature` is declared numeric and sent as a string by one model;
`smart_temperature_control` arrives as a bool from one model and a string from another; `internal_heating_setpoint`
is sent but not declared. Schema: the readings most models share, all nullable (a model without one leaves it empty).

**Implement the type:** one `houseTables` entry (10 lines), one `zigbeeFlows` entry (9 lines, change-only source),
one line in Node-RED's `FIELDS`, three Telegraf fields (+ heat/idle to 1/0), panel 4
(`grafana/house-step4-valves.png`). Replay of capture hours 0–6, all four types: TRV **2,825 raw → 355 after
change-only → 359 rows**; climate +209, light +258 (both exactly what Node-RED forwarded), plugs +2,181, unhandled +0.

**Cloud to device.** A command published in Azure arrives at the device through the same edge, in reverse:

```
Event Grid  cmd/<site>/zigbee2mqtt/<device>/set  {"state":"ON","brightness":77}
  -> data flow eventgrid-to-zigbee (allow-listed keys)  -> AIO  lab/<site>/house/zigbee2mqtt/<device>/set
  -> bridge IN (Mosquitto)  -> house broker  zigbee2mqtt/<device>/set  -> (SIMULATED) Zigbee2MQTT
  <- state echo on zigbee2mqtt/<device>  <- bridge OUT  <- AIO  lab/<site>/house/zigbee2mqtt/<device>  (and to Delta)
```

- **The command schema** (`lab-house-zigbee-set-command` v1, JSON Schema in the same registry): `state`
  (ON/OFF/TOGGLE), `brightness` 0–254, `color_temp` 150–500, `transition`, `occupied_heating_setpoint` 5–35, nothing else.
- **Who may write what**, three gates: Event Grid topic space (`cmd/#`); the data flow copies only the schema's keys;
  AIO authorization lets the bridge subscribe to `lab/<site>/house/zigbee2mqtt/+/set` only; the Mosquitto bridge brings in
  `zigbee2mqtt/+/set` only (never `/get`, `bridge/request`, `homeassistant/#`).
- **No radio in the lab**: `tools/z2m_responder.py` (in the `house-sim` pod) answers like Zigbee2MQTT: validates the
  `/set`, applies it to the device's last known state, publishes the state echo with a fresh `last_seen`; a bad value gets
  no echo. **It is simulated.**

`scripts/house-command-test.sh` (Event Grid on for the test, then `scripts/sinks-off.sh`):

| Test | Result |
|---|---|
| Light `{"state":"ON","brightness":77}` | at the edge at 01:11:22, echo `ON/77` at 01:11:22.7: **under a second**, Event Grid to device and back |
| TRV `{"occupied_heating_setpoint":21.5}` | echo with 21.5 three seconds later |
| `{"state":"OFF","color":"red"}` | `color` stripped by the flow; the device saw `{"state":"OFF"}` and echoed it |
| `{"brightness":999}` | **passed the edge**, rejected by the device side (no echo). See the trap below |
| House broker down 30 s, command sent | reached the AIO broker, **never reached the house**: lost (the bridge's session is `cleansession true`, nothing queues for it) |
| Command data flow down (pod deleted), command sent | **queued by Event Grid** for the flow's persistent session and delivered when the pod came back (8–10 s later in one run, 2–3 s in another) |
| Same, with a 3 s MQTT message expiry | delivered: the outage was only 2–3 s. Expiry is **not proven** |

**Correlation.** Zigbee2MQTT's `/set` carries no command id, and its state echo doesn't say which command caused it.
Correlate on the device and the requested values within a time window (what the test does). For exact matching,
put an id in the cloud command and keep it at the edge (a map can copy it into a user property); Zigbee2MQTT won't
echo it back.

**Trap: a built-in data flow can't validate optional fields.** Any expression that reads a field fails on a message
without that field ("Expected a Value::Number or a Value::String, but got Empty"), and the message is dropped: the
combined filter `$2 != () && $2 < 0` (no short-circuit), `if()`, one filter rule per field, and a map with an
expression all do it. Only a plain copy tolerates an absent field. So the flow allow-lists keys, and ranges are
checked by the device side (Zigbee2MQTT rejects an invalid write), or in a data flow *graph*, where
`field ?? default` exists.

**Trap: stacked PRs and a deploying main.** Merging step 2 into `main` made CI deploy main's `broker-external.bicep`
over the step 4 version minutes later: the bridge's `/set` subscription vanished and commands stopped at the AIO
broker (no error anywhere; the AIO broker logs list the bridge's subscriptions on reconnect, and `/set` wasn't
among them). Deploy from one place at a time.

**What did NOT change:** the types of steps 1–3, the dataset, the bridge OUT topics.
