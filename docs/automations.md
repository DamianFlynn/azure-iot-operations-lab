# Where do automations live?

Home Assistant has automations. Node-RED has flows. What do you use when the house, or the factory, is connected with
Azure IoT Operations? This page builds **the same two rules in five places**, measures them side by side, pulls the plug
on Azure, and says which logic belongs where.

| Rule | When | Then |
|---|---|---|
| **1, dusk** | it is after dusk for the time of year **and** the light level falls below 20 lux | switch a light on, **once**. Not again until it has been bright (above 60 lux) |
| **2, cold** | a room falls below 17.0 °C | set that room's valve to 20 °C. Back to 16 °C above 17.8 °C, nothing in between |

Small rules, but they need what most automations need: two inputs, a clock, a memory, and the sense not to repeat
themselves. The thresholds are in one file for every engine: `rules/house-rules.json`.

**What is real here.** The room temperature in the 24-hour run is **replayed** from a house capture (private, not in this
repo). The light level is **synthetic**: that house has no such sensor. Every command lands on a **simulated** responder
in the lab (`tools/z2m_responder.py`); no real device is reachable. Read on Microsoft Learn on 2026-12-12; Azure IoT
Operations 1.5.45.

## The short answer

| Engine | Rule 1 | Rule 2 | Sensor to command, median | Link to Azure down | Remembers after a restart |
|---|---|---|---:|---|---|
| Node-RED, in the cluster | yes | yes | **3 ms** | works | only with a file-backed context store |
| A plain data flow | **no** | yes | **2 ms** | works | the valve is the memory, but it has to speak first |
| A data flow graph, built-in transforms | yes | yes | **2,003 ms** | works | no, for rule 1 |
| A data flow graph, our own WASM operator | yes | yes | **2,005 ms** | works | yes, in the state store |
| An Azure Function | yes | yes | **223 ms** (2,232 ms through a graph, **12.3 s** after a quiet spell) | **doesn't work** | yes, in a blob |

Every engine drove its own light and valve from the same sensor messages, at the same time: five rounds, 70 expected
commands, 70 sent, none extra. Times are taken on the house broker, in one pod, with one clock: sensor message out,
command in. The simulated device adds 200 ms to its echo and answers one command at a time, so light-state echoes came
after 203 ms (Node-RED) to 2.6 s.

**Read the cloud number with care.** This "edge" is a virtual machine in the same Azure region as the Function. A real
house adds its broadband, both ways.

## 1. At the edge, in Node-RED

`nodered/rules.js`, tab "House: rules": one subscription, one function node of 40 lines, one publish.

- **State**: what has fired, and when it last sent something, per rule, in a context store. Plus what each device last
  said about itself, to skip a command that would change nothing.
- **After a restart** (`scripts/rules-restart-test.sh nodered`): with the default in-memory store it **forgot**. Somebody
  had switched the light off, the pod restarted, and the next dark reading switched it on again. With a `localfilesystem`
  store on the pod's volume it stayed quiet. Node-RED writes that store every 30 s unless you say otherwise; the lab
  says 1 s (`containers/node-red/lab-settings.js`).
- **Changing a threshold**: edit and press Deploy. Here the flow comes from Git, so it's a file and a
  pod restart.

## 2. At the edge, in Azure IoT Operations itself

There is no rules engine and no automation editor. There are three steps of a ladder (`infra/aio/rules.bicep`).

### A plain data flow: rule 2, and no further

One source with two topics, the room sensor and the valve. `occupied_heating_setpoint ? $last` in the filter remembers
the last set point the valve reported, so the two topics are **joined**, and the condition is an ordinary expression:

```text
drop unless (temperature < 17 && set point < 20) || (temperature > 17.8 && set point > 16)
then set occupied_heating_setpoint = if(temperature < 17, 20, 16)
```

The valve itself is the memory, so nothing can repeat. At 2 ms this was the fastest of all. The weak spot is a restart: the
last value seen is gone, and until the valve reports again the rule can't decide. In the test a cold room was missed right
after one. A valve that reports every few minutes hides that; one that reports once a day doesn't.

It stops at rule 1: a plain data flow has no date functions, no window, and no default for a missing field, so every
message from the valve (which has no temperature) ends as an error line in the log. Harmless, but noisy.

### A data flow graph with the built-in transforms: both rules

Graphs add `now()`, `hour_of_day()`, defaults (`?? 0`), branches and windows. Rule 1 is **one window that stays open**
until it has seen a bright reading and, after that, a dark one after dusk:

```text
close when illuminance < 20 && running_max(illuminance) > 60 && <after dusk>
```

The open window is the memory. It can't fire twice, because the next window starts empty.

- **It waits 2 seconds.** A graph holds a message until the next one arrives on any of its topics, or until 2 s have
  passed. With another reading 100 ms later the command came after 104 ms; after 500 ms, 507 ms; after 1 s, 1,005 ms. The
  work itself takes 3 to 5 ms. Learn doesn't mention this, and there's no setting for it that I found. Fine for a light
  at dusk, wrong for a light switch.
- **A restart loses the window.** Bright, restart, dark: rule 1 missed that evening.
- **`? $last` is one value per field, not per device.** Two rooms in one graph would overwrite each other's set point. One
  graph per room, or write an operator.
- **A loop is refused.** A graph that reads a topic it also writes doesn't deploy: `contains a cyclical topic loop`. Good:
  that is how you flood a broker. It also means a rule can't keep its memory on a topic.

### A data flow graph with your own operator: no limits, and it's software

`operators/houserules`: 100 lines of Rust for the decision, as many for the plumbing, six unit tests, a 226 KB WebAssembly
module. Built and tested in the registry (`scripts/rules-wasm-build.sh`, two minutes, nothing to install), pulled by the
cluster, started by a data flow graph. Its memory is in the broker's **state store**, where it survived every pod restart.

It doesn't survive everything. Learn, "Data persistence in the MQTT broker state store" (2026-06-13): "Stopping or
restarting the Kubernetes cluster causes the state store contents to be lost." Seen here: a dataset loaded the day before
was gone after the VM had been stopped overnight. Broker persistence is the answer, and it has to be switched on at deployment
(Learn, "Broker persistence", 2026-07-31). The disk-backed message buffer is something else: more room, not durability.

### What it can and can't do today

| | Plain data flow | Graph, built-in | Graph, own operator |
|---|---|---|---|
| One message, one condition | yes | yes | yes |
| Join two topics | `? $last`, one value per field | the same | yes |
| Time of day, date | no | yes, UTC or the message's own offset | yes |
| Hysteresis | if the device reports its state | the same, or a window | yes |
| "Once, until it resets" | no | a window | yes |
| Memory across a pod restart | no | no | state store |
| "If nothing arrives for 10 minutes" | no | not without a clock message | the same: nothing runs unless a message arrives |
| Sunrise and sunset, holidays, presence | no | do the sums yourself | write it |
| See what the rule did, and why | pod logs | pod logs | your own log lines |
| Test before it goes live | no | no | `cargo test`, Microsoft's local runner |
| Status on Learn | "generally available" | no preview label, and recommended for new projects; yet the comparison page (2026-11-11) gives "a generally available, production-ready solution" as a reason to choose data flows | the same |

Microsoft's own patterns for this (Learn, "Alarm hysteresis", "Align and correlate records", 2026-11-04) are custom WASM
samples too, tagged `1.0.0-rc.4`, with their state in memory.

## 3. In the cloud

```text
sensor -> house broker -> edge broker -> data flow -> Event Hubs -> Azure Function -> Event Grid (HTTP publish)
       -> data flow (allow-listed keys) -> edge broker -> house broker -> device
```

`functions/house-rules`, Python on Flex Consumption. Managed identity throughout, no key anywhere. The Function speaks no
MQTT: Event Grid takes the command as an HTTPS request and publishes it (Learn, "HTTP publish", 2026-11-26).

- **Round trip**: 223 ms when a plain data flow carries the reading up, 2.2 s when a graph does (its 2-second hold).
  Event Hubs to Function took 50 to 90 ms, the publish 60 to 120 ms.
- **Cold start**: after 22 minutes without a message the next command took **12.3 s**. The Function had scaled to zero.
  A house with a chatty sensor keeps it awake; a paid always-ready instance does too.
- **State**: a Function forgets everything between runs. The memory is a blob, written with an ETag so that two copies
  can't both act.
- **The earlier delivery** planned it the other way round: a cloud service that connects straight to the edge broker and
  publishes its advice as a retained message. I would not repeat that design: it needs an open port into the site, and
  advice that stays on the broker long after it stopped being true. Here the site only calls out.

Other cloud routes, from Learn and the price list, **not tested**:

| | What it's good at | For these rules |
|---|---|---|
| Azure Stream Analytics (2026-02-06) | SQL over streams: windows, joins, patterns over many devices | about EUR 0.34 an hour per streaming unit, all month. It needs a Function to send the command anyway |
| Fabric Activator (2026-10-13), generally available since November 2024 | no-code rules per object, with `BECOMES`, ranges and "no data" built in; "subsecond for stateless rules" | its actions are people and data jobs: mail, Teams, Power Automate, pipelines, notebooks. To reach a device you still need a function. Needs Fabric capacity |
| Logic Apps | a drawn workflow with hundreds of connectors | fine for "tell somebody", slow and fiddly for "switch something" |

## 4. Pull the plug

`scripts/rules-outage-test.sh` drops the packets to Event Hubs and Event Grid and leaves the rest alone.

| What was cut | What happened |
|---|---|
| Everything, for 2 minutes. It gets dark and cold meanwhile | Node-RED, both data flow kinds and WASM switched on time, as if nothing had happened. The cloud rule did **nothing** |
| The link returns | the waiting readings reached the Function within 6 to 8 s, 136 and 144 s old. It refused them as stale. **The next fresh reading** switched the light |
| Only the way down, for 15 seconds | the command waited at Event Grid and arrived when the line came back, 18 s after the reading |
| Only the way down, for over a minute | the Function fired, Event Grid took the command, and it **never arrived**: it expires after 30 s. The rule's memory said "done", so the next dark readings did nothing either. **The light stayed off** |

Three lessons, and they hold for any cloud-to-device rule:

1. **Give every command an expiry** and every reading an age limit. Without them the link comes back and the house acts on
   the past.
2. **An expiry isn't enough.** In a run where only outgoing packets were dropped, a command with a 30 s expiry was
   delivered after 67 s: it was already on its way on a stalled connection. If late is dangerous, the last hop has to check.
3. **Sent isn't done.** A rule whose memory is "I sent it" stays wrong. A rule whose memory is what the device reports
   (rule 2 in a data flow) puts itself right at the next reading. That holds at the edge too.

## 5. The safety case

| Guard | Where |
|---|---|
| Node-RED may command two devices, by name | the broker's authorization. A command to any other light: `0x87 Not authorized` (`scripts/rules-authz-test.sh`) |
| A data flow may command **anything** | its broker listener has no authorization attached by default. What limits a rule here is its destination topic, so keep it fixed: one device, no wildcard |
| The cloud may only send known keys, to one topic shape | the Event Grid topic space, the command flow, the bridge (`docs/house.md`, step 4) |
| No repeats | each rule compares with what the device says it is. In the house capture, three of four commands repeated the last value |
| Rate limit | at most one command per second per rule (unit-tested, not stressed in the lab). Microsoft's throttle transform does the same in a graph |
| Nothing known, nothing sent | if the state store can't be read, the operator drops the reading instead of guessing (unit-tested) |

## 6. The comparison

| | Node-RED | Data flow | Graph | WASM operator | Function |
|---|---|---|---|---|---|
| State lives in | context store: memory or file | the device, and the last value in memory | an open window in memory | state store | a blob |
| Change a threshold | the editor, or Git | Bicep, about a minute | Bicep, about a minute, all graphs of the profile reload | the same: it's a parameter | an app setting or a deploy |
| Try it first | inject node, debug pane | on the live broker | on the live broker | unit tests | unit tests |
| Extra cost | none | none | none. Essentials allows two graphs | a container registry | about EUR 47 a month for the two throughput units (list price, North Europe, 2026-12-12), even when nothing happens. The Function stays in the free grant |
| Who can read it | anyone who has seen a flow | somebody who knows the expression language | the same, slowly | a developer | a developer |

Changing a graph has a side effect: the profile's pod restarts and readings wait while the transforms load. In the lab,
commands came out several seconds late and one of them was already wrong. Keep rules in **their own data flow profile**.

## 7. What I'd do

### If you run Home Assistant or Node-RED today

**Keep your automations there.** They are faster, easier to read, easier to change and easier to debug than anything
Azure IoT Operations has for this job, and they know about sunsets, holidays and people. Azure IoT Operations doesn't
replace that, and doesn't claim to.

What it adds is around the rules, not in them: certificates and a per-device permission list at the broker, one way to
deploy the same thing to many sites, a way out to Azure that buffers, and a way back in without an open port.

Then, in this order:

1. **A rule that switches something lives at the edge.** In Node-RED, with its state on disk.
2. **A threshold on a value that already flows through a data flow** can live there. Two milliseconds, nothing to patch.
3. **A graph** when the rule is really about the data: smoothing, "only when it changed", a window, routing.
4. **A WASM operator** when the same tested rule must run on fifty sites. Not for one house.
5. **The cloud** for what needs more than one site, a long memory, a forecast, or a person: "this valve has been opening
   earlier every week". Let it **advise**: change a set point that the edge then keeps. Don't let it hold the switch.

### By kind of site

The lab is one node. Where this goes beyond what was measured above, it says **reasoning**.

| | Connected: factories, shopping centres, hotels, hospitals | Remote, thin links: water plants, wind turbines | Disconnected: ships |
|---|---|---|---|
| **Rules live** | at the edge; the cloud compares sites and tunes set points | at the edge, all of them; the cloud sees summaries | on board, all of them; shore sees what happened |
| **State** | file or state store, broker persistence on. Learn's FAQ asks for three nodes for "zero message loss" (2026-06-13) | the same, on disk, sized for the longest outage | the same, for the whole voyage |
| **Buffer** | memory is enough for minutes | disk, and a local copy of the data | a local copy first; a queue second |
| **Link drops** | edge rules carry on (proven, 2 and 4 minutes) | the same, for days (reasoning) | the normal state |
| **Link returns** | old readings arrive: fine for history, refuse them for rules (proven) | the same, plus hours of backlog over a thin line: send alarms and summaries first (reasoning) | treat it as a file transfer, not a live feed (reasoning) |
| **Commands from the cloud** | short expiry, confirm by the echo | a target with an end time, never a switch (reasoning) | none that the ship depends on (reasoning) |

**Connected sites.** Nothing here should tempt you to move a switch to the cloud because the line is good. 200 ms is fast
until the day it is two minutes. For a shopping centre or a hotel the cloud is right for comfort and energy across
buildings, with the edge keeping the last good set point. **In a hospital or a plant**, anything that protects people
(medical gas, theatre pressure, refrigeration alarms, emergency stops, interlocks) must not depend on the cloud, and not
on Azure IoT Operations, Node-RED or this cluster either. That belongs in certified controllers; the edge may watch and
report. This is engineering judgement, not a lab result.

**Remote sites.** Learn, "Plan for offline operation and recovery" (2026-11-21): local processing continues, and recovery
"after up to 45 days without cloud connectivity is validated in the tested configurations". The small print matters more:
local messaging and data flows were tested through a **seven-day** outage, on single-node K3s, and it "isn't a guarantee
of uninterrupted operation, complete message retention, or zero data loss". While offline you can't change devices,
assets or configuration through Azure, and secrets don't sync. Two dates to watch: the Arc certificate, valid for up to
90 days, with a connection at least every 30 (this lab's runs out on 2027-03-10); and your own certificates. The disk
buffer for the broker is chosen at deployment and can't be added later.

**Ships.** Learn, "Azure Arc-enabled Kubernetes connectivity modes" (2026-09-14): clusters "that can't access Azure aren't
currently supported". Azure IoT Operations is built on that. A ship that calls at a port with a good connection well
inside the 45 days fits the documented window. One that doesn't, doesn't. The alternatives on Learn: Azure IoT Edge, which
"can function offline indefinitely after the initial, one-time sync" (2026-11-24), and disconnected operations for Azure
Local (2026-11-30), whose list of services has Arc-enabled Kubernetes but not Azure IoT Operations, and which needs its
own hardware and an approval. Either way the rules themselves can be what they are in this lab: Node-RED, or a container
of your own, next to a broker on board. None of this was tested here.

## Run it

You don't need a house capture: `setup --synthetic` writes an invented one (`docs/house.md`). The bench, the restart test and
the outage test make their own sensor messages and never use the capture at all. Only `scripts/rules-day.sh` reads it, for the
room temperature. In the synthetic set that room crosses 17.0 and 17.8 °C twice, so each engine should move its valve **four**
times and switch its light on once. That was checked against the Function's code and, on a laptop, with the Node-RED function and an MQTT
broker. `scripts/rules-day.sh` itself was not run on the cluster with the synthetic set. The plain replay of `docs/house.md` was, with Node-RED's rules on:
four valve moves as predicted, after one command that set the valve low at the start, but the light was switched on twice. That replay starts its day at the moment you start it, so the
hour of day doesn't match the light; add `--clock-base <yesterday>T21:00:00Z` to line them up. With your own capture: `HOUSE_SAMPLES=<capture dir> scripts/house-replay.sh setup`.

```bash
scripts/node-red.sh                                         # Node-RED with the rules tab, state on disk
scripts/rules-wasm-build.sh 0.1.1                           # test, build and push the WASM module (ACR Tasks)
RULES_WASM=true scripts/deploy.sh rules                     # data flow, graphs, WASM operator
scripts/rules-cloud-on.sh                                   # Event Hubs, Event Grid, the Function (billed by the hour)
scripts/house-replay.sh setup --synthetic                   # the pod that runs the bench
scripts/rules-bench.sh --engines nodered,flow,graph,wasm,cloud --rounds 5
scripts/rules-restart-test.sh wasm
scripts/rules-room.sh                                       # a light and a valve under control (Node-RED only)
scripts/rules-outage-test.sh both
scripts/rules-off.sh                                        # everything off again
```

### A device under control

Reading a sensor is half the job. `scripts/rules-room.sh` closes the loop: a **simulated** room loses heat all day, and only
its valve can warm it. Node-RED runs the rules; the broker, the bridge and the commands are the real path. Everything in the
two pictures is synthetic: eight hours, played in 24 minutes.

![A light under control: light level, command, reported state](../grafana/automations-light-control.png)

**1** the light level falls, **2** Node-RED sends `{"state":"ON"}` to `zigbee2mqtt/light-01/set`, **3** the light reports that
it is on. The dark hour at noon sends nothing: it isn't dusk.

![A valve under control: room temperature, commands, valve position](../grafana/automations-valve-control.png)

**1** the room falls below 17.0 °C, **2** Node-RED sends a set point of 20 °C, **3** the valve reports that it has opened, and
the room warms up. Above 17.8 °C the command is 16 °C, the valve closes, and it starts again. Between the two lines nothing is
sent.

The orange and violet dots are counted commands, not states: `house_commands_sent` in `k8s/device-metrics/telegraf.yaml`. A
command takes milliseconds and the metrics are read every 30 seconds, so here the dot and the report land in the same half
minute. The real distance was 3 ms to the command and 203 ms to the report.

### A whole day, every engine

`scripts/rules-day.sh` plays a whole day in 24 minutes for panels 1 and 2 of `grafana/dashboards/automations.json`. Every
engine moved its valve at the same three moments and switched its light on once, at about half past four. At noon a
(synthetic) thunderstorm made it as dark as dusk, and nothing happened.

![Rule 1 over a day: the light level and the four lights](../grafana/automations-dusk.png)

Rule 1 over that day, 21:00 to 21:00, light level **synthetic**. The four lines are drawn above each other so you can tell
them apart. The drop on the left is somebody switching the lights off at 23:30. The picture of rule 2 isn't here: it shows
a real room's day.

## Traps, and where it differed from Learn

| Trap | What to do |
|---|---|
| `hour_of_day` "is not bound to anything" | the date functions need version **1.1.0** of the filter and map artifacts; Learn's examples say 1.0.0 |
| A window closes after 60 s even if you set only a trigger | set `delay` yourself, as long as you dare |
| A graph says "Succeeded" and does nothing | look in the log of the profile's pod, and of `aio-wasm-graph-controller`, which pulls the module |
| `AADSTS700213` in that log | a user-assigned identity is federated to the data flow's service account, not to the one that pulls. Use the system-assigned identity with `AcrPull` |
| The operator's `init` fails on a node it isn't used on | the runtime calls every operator's `init` in a module, for each node. Missing parameters must not be an error |
| An old command after an outage | see the three lessons in section 4 |
| A reading lost in a restart | a graph holds a message for up to 2 s; a restart in that time loses it |
| Grafana answers 200 with a picture that says "Concurrent server side render limit reached" | look at the picture, not at the status |
| Application Insights leaves things behind | it creates an alert rule and an action group by itself; `rules-off.sh` removes them |

## Not tested

- A real radio, a real light, a real valve; a house with its own broadband.
- A link down for hours or days, a full broker queue, the disk buffer, broker persistence.
- More than one node: graphs keep their state per instance.
- Microsoft's ready-made alarm and correlation samples; Stream Analytics, Activator, Logic Apps.
- The graph's 2-second hold on any version but this one.
