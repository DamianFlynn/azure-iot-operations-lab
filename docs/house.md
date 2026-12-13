# The replayed house: Zigbee2MQTT and C-Bus, one device type at a time (series parts 9 and 10)

The house's own MQTT traffic was captured for a day (Zigbee2MQTT and the C-Bus bridge cbus2-mqtt, read-only) and
is **replayed** into the lab's house-broker stand-in, which is bridged to the Azure IoT Operations broker as in part
5. The capture is private and not in this repo; a **synthetic house** with the same shapes is, and you can run this whole
page with it (next section). `tests/fixtures/house-synthetic.jsonl` shows those shapes in ten lines. Nothing is ever sent toward the real house.

This page is built the way the post tells it: **one device type at a time**, each step a separate PR. Each step
records what was added, what did not change, the commands, and a check that the earlier types still flow.

## Replay it yourself: the synthetic house

You don't need the capture. `tools/house_synthetic.py` writes a day of an **invented** house in the same layout: the same
kinds of device, topics and keys, with made-up addresses and values from simple models. Same seed, same files.

```bash
scripts/house-replay.sh setup --synthetic     # write the set to ~/iot-lab-work/house-synthetic, start the pod, copy it in
python3 tools/house_synthetic.py /tmp/house   # or only write the files: no lab, no Azure, two seconds
```

After that every `house-replay.sh run` command on this page works as written: the device names and the capture hours are the
same. Where a step says `HOUSE_SAMPLES=<capture dir> ... setup`, use `setup --synthetic`. Where a tool asks for a capture,
give it `~/iot-lab-work/house-synthetic/zigbee2mqtt/replay-24h.jsonl.gz`.

**What you get:** 20 climate sensors, 22 lights, 6 plugs, 25 radiator valves, 40 C-Bus groups with their hourly poll, and one
light-level sensor for `docs/automations.md`. 81,462 messages, 41 MB (the real house sends bigger messages, 105 MB a day).

**Your numbers will differ from the ones on this page**, which come from the real capture. These are the ones to expect with the
default seed. The whole day was replayed on the lab on 2026-12-13 (`--speed 60 --collapse-gaps 60`, all topics: 81,466 messages in 24 minutes)
and the rows were counted in Delta before and after (`scripts/house-delta-count.sh`):

| Table | Messages sent | Predicted rows | **Rows added** |
|---|---:|---:|---:|
| `house-zigbee-climate-v2` | 2,748 | 1,563 | **1,563** |
| `house-zigbee-light` | 14,611 | 471 | **475** |
| `house-zigbee-trv` | 9,420 | 1,572 | **1,581** |
| `house-zigbee-plug` (one a minute per plug) | 51,840 | about 8,640 | **8,639** |
| `house-cbus` (states and levels, events) | 2,438 | 598 | **598** |
| `house-zigbee-availability` | 76 | 76 | **76** |
| `house-zigbee-bridge-event` | 1 | 1 | **1** |
| `house-zigbee-unhandled` (the light-level sensor) | 288 | 288 | **288** |

The few extra light and valve rows are the house rules at work. `scripts/node-red.sh` turns them on, and they sent seven commands to the
simulated devices that day: every command gives a report that differs, and the next replayed message changes it back. `house-zigbee-climate`
(schema version 1) gets nothing: climate goes to version 2.

To replay only a part of the day, expect these rows. They are predictions from the tools, not counted one by one:

| After change-only | hours 0–6 | 6–12 | 12–18 | 18–24 |
|---|---:|---:|---:|---:|
| climate | 379 | 438 | 347 | 403 |
| light | 196 | 50 | 22 | 269 |
| valves | 343 | 459 | 410 | 419 |
| plugs | about 2,160 | about 2,160 | about 2,160 | about 2,160 |

They are for a Node-RED that has just started and has nothing to compare with. One that has been running forwards a few less.

**Load the dataset first.** The flows look each device up in `lab_z2m_devices`. Without it every device message ends in
`house-zigbee-unhandled`, and that dataset is gone after the edge has been switched off. To load it before the first real message:

```bash
scripts/house-replay.sh run --start 0 --end 1 --only cbus/    # only the retained documents
scripts/house-dataset.sh
scripts/house-replay.sh run --speed 60 --collapse-gaps 60     # the whole day, 24 minutes; then wait a minute and count
```

Three things in it the capture didn't have, so that the later steps have something to show:

- `light-22` goes offline at capture hour 14 and is announced again 40 minutes later: two more availability messages and one
  `bridge/event` (step 5). `temperature-humidity-20` and `thermostat-trv-25` are offline all day.
- `light-level-01` has a type no flow handles, so its 288 messages a day belong in `house-zigbee-unhandled`.
- The room of `temperature-humidity-09` crosses both thresholds of the cold rule, twice.

**What was checked, and what wasn't** (2026-12-12): `python3 -m unittest discover -s tests` checks the files against the
replay script, the dataset tool, the columns in `infra/cloud-sinks`, both house rules and the committed Node-RED function.
The whole day was replayed on the cluster once, with seed 1. The step by step commands below were not run again with the synthetic set.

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
mapping would reach all of them: in a Delta flow a record with a mapped field of the wrong type is dropped (step 5).

## Follow it one step at a time

`main` is the **finished** state. There, the climate, light and valve flows read the stream that Node-RED filters (step 3),
and climate goes to `house-zigbee-climate-v2` (step 5). So if you deploy `main` and run only step 1, without Node-RED, the climate
table stays **empty**. There are two ways round it:

- **Run the finished state:** deploy Node-RED first (`scripts/node-red.sh`), and count `house-zigbee-climate-v2`.
- **Follow the steps:** each step is one commit, and steps 0 to 2 need no Node-RED.

| Step | Commit | Node-RED | Climate lands in |
|---|---|---|---|
| 0, replay plumbing | `f7f8328` | no | (no table yet) |
| 1, climate | `63e8e56` | no | `house-zigbee-climate` |
| 2, lights | `3568d79` | no | `house-zigbee-climate` |
| 3, plugs and change-only | `0855a01` | **yes** | `house-zigbee-climate` |
| 4, valves and commands | `451ab9f` | yes | `house-zigbee-climate` |
| 5, message types, schema v2 | `6a0bed5` | yes | `house-zigbee-climate-v2` |
| 6, C-Bus | `a4db453` | yes | `house-zigbee-climate-v2` |

```bash
git worktree add ../lab-step 63e8e56 && cp lab.env ../lab-step/      # lab.env is git-ignored, so copy it
../lab-step/scripts/deploy.sh broker-external
../lab-step/scripts/deploy.sh cloud-sinks && ../lab-step/scripts/deploy.sh dataflows
git -C ../lab-step checkout 3568d79                                  # the next step: deploy the same layers again
```

Deploy the three layers and the flows (`nodered/`) from the step's commit; run the replay and the test scripts from `main`.
Two things to know: the deployment only adds and changes, so going **back** a step leaves the later flows running; and
deploying an older commit over a newer lab takes the newer roles off the broker (the trap in step 4). Start on a lab that
hasn't had the house yet. The Bicep of all seven commits builds; the steps were first run in this order, but not re-run from these
commits.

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
HOUSE_SAMPLES=<capture dir> scripts/house-replay.sh setup     # or: scripts/house-replay.sh setup --synthetic
scripts/house-replay.sh run --start 0 --end 600 --speed 10   # ten capture minutes, all types
scripts/house-dataset.sh
```

## Step 1: the first device type, temperature and humidity sensors (part 9 ends here)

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
scripts/device-metrics.sh
scripts/house-replay.sh run --only zigbee2mqtt/temperature-humidity- --start 0 --end 21600 --speed 120   # 6 h in 3 min
scripts/house-delta-count.sh house-zigbee-climate house-zigbee-unhandled
```

**Result:** 674 climate messages in the first six capture hours, **674 rows** in `house-zigbee-climate`, 0 unhandled.
Every column filled: `deviceId` (IEEE address) and `label` from the message's `device` block, `model`, `vendor` and
`deviceClass` from the dataset, `ts` from `last_seen` (on the replay's virtual clock).

Dashboard panel 1: `grafana/house-step1-temperatures.png` (six capture hours compressed into three minutes).

---

*Part 10 starts here: growing the environment.*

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
scripts/deploy.sh cloud-sinks && scripts/deploy.sh dataflows && scripts/device-metrics.sh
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

## Step 5: message types that aren't devices, a schema version 2, and a message that doesn't fit

Zigbee2MQTT publishes more than device state. Two more message types get their own schema and flow, routed by
topic rather than by the dataset:

| Topic | Payload | Schema / table | Flow |
|---|---|---|---|
| `zigbee2mqtt/<name>` | the device's state (steps 1–4) | one per device type | one per type, routed by `deviceClass` from the dataset |
| `zigbee2mqtt/<name>/availability` | `{"state":"online"}` (retained) | `lab-house-zigbee-availability-delta` (site, label, state) | `house-zigbee-availability`; the label is cut from the topic |
| `zigbee2mqtt/bridge/event` | `{"type":"device_announce","data":{"friendly_name","ieee_address"}}` | `lab-house-zigbee-bridge-event-delta` (eventType, deviceId, label) | `house-zigbee-bridge-event` |
| `zigbee2mqtt/bridge/devices` | the device list (retained) | none: it **is** the enrichment dataset | `scripts/house-dataset.sh` |

**Added:** two `houseTables` entries, two flows (26 lines each), a climate schema v2, a container for the v2 table,
an availability input in Telegraf, panel 5. 162 lines across six files, plus three test scripts.

**The day held less than expected.** The capture has **no** `bridge/event` at all, and its 74 availability messages
are the retained snapshot at t=0 (70 online, 4 offline): nothing went on or off line that day. So both flows are
proven with synthetic messages (`scripts/house-events-test.sh`: one valve goes offline, is announced, comes back):
availability **+2 of 2**, bridge-event **+1 of 1** (`eventType device_announce`, the label right).

**Retained state lands again on every restart.** The availability table has 101 rows for 76 messages: when the
data flow pod restarted (a redeploy), the flow subscribed again and the broker handed it all 74 retained messages a
second time. A table of retained state needs de-duplication downstream (or a "latest per device" view).

**Panel 5** (`grafana/house-step5-availability.png`): devices online, 70 (the snapshot), and the average link
quality. Availability is *state*, sent once and kept retained, while Telegraf forgets a series after 180 s, so the
panel reads `last_over_time(...[24h])` (and Telegraf had to be restarted to receive the retained snapshot).

### Schema version 2: a new column needs a new table

Every climate message carries `linkquality` (radio signal, 0–255), which v1 didn't keep. v2 adds it:
`lab-house-zigbee-climate-delta` version 2, registered next to version 1 (a flow still on `:1` keeps working), and
the climate flow moved to `:2` with one more mapped field.

**What happened:** the Delta destination does not add a column to an existing table. With the flow on `:2` and the
v1 table as its destination, the v1 table got **no more commits** while the light, plug and valve tables kept
committing through the full-day replay; the climate records waited in the flow's MQTT session. Pointed at a new
table (`house-zigbee-climate-v2`, one extra container), **all 736 were written**, `linkquality` filled in every row,
the oldest carrying timestamps from the replay ~25 minutes earlier. Nothing was lost, but nothing said anything
either: the flow's provisioning status stayed "Succeeded". (The writer's error, if there was one, went with the pod logs on the
redeploy: not captured.) So:

- a version that **adds** columns: a new table (here `-v2`), old table frozen, a view or Fabric shortcut over both;
- a version that only **tightens** (a range, an enum): same table;
- check a new version by the rows (`scripts/house-delta-stats.sh <table>` reads per-column nulls and min/max from the
  Delta log), not by the flow's status.

### A message that doesn't fit

`scripts/house-nonconforming-test.sh` sends three climate messages, built from a real one:

| Message | Result |
|---|---|
| `"temperature": "warm"` (schema: double) | **dropped**; the flow logs `Cannot parse string source value 'warm' into Float64`. No dead letter: the log line is the only trace |
| no `humidity` (nullable) | **written**, humidity empty |
| an extra key `"pressure"` | **written**; the map copies only the schema's keys, so `pressure` never reaches the table |

**Climate rows +2 of 3.** To see the drop: count rows against messages (the edge stats or the broker), or alert on
that log line (Container insights holds the pod logs). A dead-letter path would need a data flow *graph* or a second
flow on the same source that keeps what the first one can't parse.

### Three ways a schema comes to exist

| Source | Where the schema comes from | What surprised us |
|---|---|---|
| ESPHome (part 5) | **We wrote it**: the firmware names every entity, so the schema is designed before the first message | nothing: the device sends what we said |
| Sungrow (SIMULATED, part 8) | **The vendor's register map**: addresses, scale factors and units are fixed in a PDF, the schema transcribes it | scale and signedness are the bugs, not the field list |
| Zigbee2MQTT (this page) | **Learned**: `exposes` in `bridge/devices` says what a model *can* send; the capture says what it *does* send | they disagree for every type (undeclared keys sent, declared keys never sent, a numeric sent as a string), and models in one class differ, so all fields are nullable |

### Checks

| Check | Result |
|---|---|
| Full day, compressed (`--speed 60 --collapse-gaps 60 --only zigbee2mqtt/`) | 74,196 messages, 87.6 MB in 21.6 min. Delta: climate 160 (v1) + 716 (v2) = **876**, light +1,202, plug +7,850, valve +1,101, unhandled +0. `house_traffic_stats.py` predicted 876, 1,212, 7,787 and 1,105 from the capture alone |
| Ten capture minutes at **original timing** (`--speed 1 --start 36000 --end 36600`) | 577 messages in 596 s; light +6, plug +60, valve +37, climate v2 +20 (change-only), unhandled +0 |
| New types | availability +2 of 2, bridge-event +1 of 1 (synthetic) |
| v2 | 736 rows in the v2 table, `linkquality` in every one |

**Trap: a flow pointing at a deleted endpoint blocks every new flow.** `sinks-off.sh` deleted the Event Grid endpoint
but not the step 4 command flow that uses it. The operator then failed to reconcile the whole profile (`dataflowendpoints
"eventgrid" not found`, once a minute in the operator log) and the two new flows were created, showed "Succeeded",
and never ran. Deleting the stale flow fixed it within a minute; `sinks-off.sh` now deletes the command flows too.

**What did NOT change:** the light, plug and valve flows and tables, the dataset, the bridge, Node-RED.

## Step 6: C-Bus, a second bridge with a different shape

The house's C-Bus lighting has its own MQTT bridge (cbus2-mqtt) and nothing in common with Zigbee2MQTT's layout:

| Topic | Payload |
|---|---|
| `cbus/light/cbus2-mqtt/<group>/state` | `ON` / `OFF`, plain text |
| `cbus/light/cbus2-mqtt/<group>/brightness` | `0`–`100`, plain text |
| `cbus/light/cbus2-mqtt/<group>/attributes` | JSON, retained: unit type (dimmer, relay), unit model |
| `cbus/event/cbus2-mqtt/<group>/state` | JSON trigger event (event type, trigger unit) |
| `cbus/light/cbus2-mqtt/<group>/set`, `.../brightness/set` | commands IN, plain text |

The group id is `cbus_<network>_<application>_<group>`. An **hourly poll** re-sends every group's state and level
whether or not anything changed: of 2,490 state and level messages in the day, **428 are real changes** (83 % are the
poll repeating itself).

**The cloud shape** (proposed, kept small): one table `house-cbus`, one row per real change or trigger event:
`ts, site, deviceId (the group id), kind (group|event), network, application, group, state, brightnessPct,
unitType, eventType, triggerUnit, sourceTopic`. Two plain-text topics per group don't fit a data flow's JSON map, so
Node-RED (the same "change-only" tab) does the shaping: it drops a state or level equal to the last one, adds the unit
type from the retained attributes, and publishes **one record with every field present** (null when not known) on
`lab/<site>/house-edge/cbus/record/<group>`. The data flow `house-cbus` is then a plain copy, which can't trip over an
absent field (step 4's trap).

**Added:** bridge OUT and IN topics (8 lines), AIO authorization (3 topics), the Node-RED branch (25 lines), one
table, one flow, two command flows behind the Event Grid switch, Telegraf C-Bus inputs, panel 6
(`grafana/house-step6-cbus.png`). 155 lines across eight files, plus a command test.

**Check** (the C-Bus day, `--speed 60 --collapse-gaps 60 --only cbus/`): 2,574 light messages and 13 events sent;
**441 rows = 428 changes + 13 events**, exactly the count `house_traffic_stats.py` predicts from the capture; unit
type filled on group rows.

**Fewer messages, more bytes.** On the AIO broker: 2,605 raw C-Bus messages, 19.4 KB (one word per message). After
Node-RED: 449 records (the 441 plus 8 from the command test's echoes), **100 KB**: every record is a JSON document
with all thirteen fields. For C-Bus the shaping cuts messages by 83 % and multiplies bytes by five. Per message
billing (Event Hubs ingress) wins; per byte the raw form was smaller, and Delta's columnar compression on the
landing side is what makes the record shape cheap to store. Zigbee is the other way round (its raw messages are
large JSON documents, so dropping them cuts bytes too).

Zigbee device tables unchanged; availability **+296 = 4 x 74**: each restart of this
step's deploy (the data flow pod, the bridge) delivered the retained snapshot once more (step 5).

**A C-Bus group command from the cloud** (`scripts/house-cbus-command-test.sh`, Event Grid on for the test, then
`scripts/sinks-off.sh`): `cmd/<site>/cbus/<group>/set ON` and `cmd/<site>/cbus/<group>/brightness/set 40` go through two
data flows to `lab/<site>/house/cbus/light/cbus2-mqtt/<group>/...` and the bridge to the **SIMULATED** responder,
which echoes state and level. cbus2-mqtt takes plain text, so there's no key allow-list: the gate is the topic shape,
held in three places (the flows' sources, AIO authorization, the bridge's two IN topics).

| Test | Result |
|---|---|
| switch and level, three groups | **6 of 6 delivered** and echoed (`ON` -> state ON, level 100; level 40 -> state ON, level 40) |
| latency, Event Grid to echo | under a second to 5 s for four, **20 s and 64 s** for two; cause not found (the flows were 1–6 minutes old) |
| `cmd/<site>/cbus/<group>/attributes/set` (not an allowed shape) | **never reached the edge**, 3 of 3: no flow takes that topic |

**What did NOT change:** every Zigbee2MQTT schema, table and flow; the dataset.
