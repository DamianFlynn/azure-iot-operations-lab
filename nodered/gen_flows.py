import json, pathlib, sys

SITE, INV = "edge01", "sungrow-sim"
BASE = f"lab/{SITE}/solar/{INV}"

DECODE = r"""// Decode the Sungrow logger block (registers 8000-8109, FC4, unit 247) and publish on change.
// Register map and word orders: the vendor's public Modbus protocol, as used in the earlier delivery.
// The device is SIMULATED in this lab (containers/sungrow-sim).
const r = msg.payload;
if (!Array.isArray(r) || r.length < 110) { node.warn("short Modbus read: " + (r && r.length)); return null; }
const at = n => n - 8000;
const u16 = n => r[at(n)];
const u32bew = n => r[at(n)] * 65536 + r[at(n) + 1];          // high word first
const u32lew = n => r[at(n) + 1] * 65536 + r[at(n)];          // LOW word first
const u64be = n => ((r[at(n)] * 65536 + r[at(n) + 1]) * 65536 + r[at(n) + 2]) * 65536 + r[at(n) + 3];
const v = {
    current_power_w: u64be(8070),
    apparent_power_va: u64be(8106),
    daily_generation_kwh: u32lew(8074) / 10,
    daily_export_kwh: u32lew(8090) / 10,
    monthly_generation_kwh: u64be(8098) / 10,
    annual_generation_kwh: u64be(8102) / 10,
    lifetime_generation_kwh: u64be(8078) / 10,
    total_export_kwh: u32bew(8094) / 10,
    device_type_code: u16(8000),
    protocol_version: u32bew(8003)
};
// Change detection: relative thresholds per metric (the earlier delivery's table), plus a 5-minute heartbeat.
const T = { current_power_w: 0.005, apparent_power_va: 0.005, daily_generation_kwh: 0.001, daily_export_kwh: 0.001,
            monthly_generation_kwh: 0.01, annual_generation_kwh: 0.01, lifetime_generation_kwh: 0.02,
            total_export_kwh: 0.01, device_type_code: 1, protocol_version: 1 };
const last = context.get("last") || {};
const changed = Object.keys(v).filter(k => last[k] === undefined ||
    (last[k] === 0 ? v[k] !== 0 : Math.abs(v[k] - last[k]) / Math.abs(last[k]) >= T[k]));
const heartbeat = Date.now() - (context.get("sentAt") || 0) > 300000;
node.status({ fill: changed.length ? "green" : "grey", shape: "dot",
              text: `${v.current_power_w} W, ${changed.length} changed` });
if (!changed.length && !heartbeat) return null;
context.set("last", v);
context.set("sentAt", Date.now());
msg.topic = "__BASE__/telemetry";
msg.payload = Object.assign({ timestamp: new Date().toISOString(), site_id: "__SITE__", inverter_id: "__INV__",
                              source: "simulated", changed_count: changed.length }, v);
return msg;
""".replace("__BASE__", BASE).replace("__SITE__", SITE).replace("__INV__", INV)

ERR = r"""msg.topic = "__BASE__/status/error";
msg.payload = { timestamp: new Date().toISOString(), source: (msg.error && msg.error.source && msg.error.source.name) || "",
                message: (msg.error && msg.error.message) || String(msg.payload) };
return msg;
""".replace("__BASE__", BASE)

TAB, MB, BRK, TLS = "a1b2c3d4e5f60001", "a1b2c3d4e5f60002", "a1b2c3d4e5f60003", "a1b2c3d4e5f60004"
n = lambda i: f"a1b2c3d4e5f6{i:04x}"
flows = [
    {"id": TAB, "type": "tab", "label": "Sungrow (simulated)", "disabled": False,
     "info": "Polls the SIMULATED Sungrow logger over Modbus TCP and publishes decoded telemetry to the Azure IoT Operations broker (X.509)."},
    {"id": n(16), "type": "comment", "z": TAB, "name": "SIMULATED inverter: see containers/sungrow-sim", "info": "", "x": 230, "y": 40, "wires": []},
    {"id": n(17), "type": "inject", "z": TAB, "name": "poll every 10 s", "props": [], "repeat": "10", "crontab": "",
     "once": True, "onceDelay": "5", "topic": "", "x": 150, "y": 100, "wires": [[n(18)]]},
    {"id": n(18), "type": "change", "z": TAB, "name": "FC4 8000-8109 (address 7999, 110 words)",
     "rules": [{"t": "set", "p": "payload", "pt": "msg", "to": '{"unitid":247,"fc":4,"address":7999,"quantity":110}', "tot": "json"}],
     "action": "", "property": "", "from": "", "to": "", "reg": False, "x": 380, "y": 100, "wires": [[n(19)]]},
    {"id": n(19), "type": "modbus-flex-getter", "z": TAB, "name": "read logger", "showStatusActivities": True,
     "showErrors": True, "showWarnings": True, "logIOActivities": False, "server": MB, "useIOFile": False, "ioFile": "",
     "useIOForPayload": False, "emptyMsgOnFail": False, "keepMsgProperties": False, "delayOnStart": False,
     "startDelayTime": "", "x": 620, "y": 100, "wires": [[n(20)], []]},
    {"id": n(20), "type": "function", "z": TAB, "name": "decode + change detection", "func": DECODE, "outputs": 1,
     "timeout": 0, "noerr": 0, "initialize": "", "finalize": "", "libs": [], "x": 830, "y": 100, "wires": [[n(21)]]},
    {"id": n(21), "type": "mqtt out", "z": TAB, "name": "telemetry -> AIO broker", "topic": "", "qos": "1", "retain": "false",
     "respTopic": "", "contentType": "application/json", "userProps": "", "correl": "", "expiry": "", "broker": BRK,
     "x": 1070, "y": 100, "wires": []},
    {"id": n(22), "type": "catch", "z": TAB, "name": "errors", "scope": None, "uncaught": False, "x": 140, "y": 180, "wires": [[n(23)]]},
    {"id": n(23), "type": "function", "z": TAB, "name": "format error", "func": ERR, "outputs": 1, "timeout": 0, "noerr": 0,
     "initialize": "", "finalize": "", "libs": [], "x": 330, "y": 180, "wires": [[n(24)]]},
    {"id": n(24), "type": "mqtt out", "z": TAB, "name": "error -> AIO broker", "topic": "", "qos": "1", "retain": "true",
     "respTopic": "", "contentType": "application/json", "userProps": "", "correl": "", "expiry": "", "broker": BRK,
     "x": 540, "y": 180, "wires": []},
    {"id": MB, "type": "modbus-client", "name": "sungrow logger (simulated)", "clienttype": "tcp", "bufferCommands": True,
     "stateLogEnabled": False, "queueLogEnabled": False, "failureLogEnabled": True,
     "tcpHost": "sungrow-sim.lab-apps.svc.cluster.local", "tcpPort": "502", "tcpType": "DEFAULT", "serialPort": "",
     "serialType": "RTU-BUFFERD", "serialBaudrate": "9600", "serialDatabits": "8", "serialStopbits": "1",
     "serialParity": "none", "serialConnectionDelay": "100", "serialAsciiResponseStartDelimiter": "0x3A",
     "unit_id": "247", "commandDelay": "1", "clientTimeout": "3000", "reconnectOnTimeout": True,
     "reconnectTimeout": "2000", "parallelUnitIdsAllowed": True, "showErrors": False, "showWarnings": True,
     "showLogs": True},
    {"id": BRK, "type": "mqtt-broker", "name": "AIO broker (lab-external, X.509)",
     "broker": "lab-external.azure-iot-operations.svc.cluster.local", "port": "8883", "tls": TLS, "clientid": "nodered",
     "autoConnect": True, "usetls": True, "protocolVersion": "5", "keepalive": "60", "cleansession": True,
     "autoUnsubscribe": True, "birthTopic": f"{BASE}/status", "birthQos": "1", "birthRetain": "true",
     "birthPayload": "online", "birthMsg": {}, "closeTopic": f"{BASE}/status", "closeQos": "1", "closeRetain": "true",
     "closePayload": "offline", "closeMsg": {}, "willTopic": f"{BASE}/status", "willQos": "1", "willRetain": "true",
     "willPayload": "offline", "willMsg": {}, "userProps": "", "sessionExpiry": ""},
    {"id": TLS, "type": "tls-config", "name": "lab device CA client cert, server verified",
     "cert": "/certs/tls.crt", "key": "/certs/tls.key", "ca": "/certs/ca.pem", "certname": "", "keyname": "", "caname": "",
     "servername": "lab-external.azure-iot-operations.svc.cluster.local", "verifyservercert": True, "alpnprotocol": ""},
]

# --- Part 10 (house step 3): change-only at the edge ---
# In:  lab/<site>/house/#  (the house broker's Zigbee2MQTT topics, bridged in; retained bridge/devices first)
# Out: lab/<site>/house-edge/zigbee2mqtt/<name>  the ORIGINAL payload, only when one of its type's mapped values
#                                                 changed (plugs: downsampled by their data flow instead)
#      lab/<site>/house-edge/cbus/record/<group>  step 6: one cloud-shaped record per real C-Bus change or event
#      lab/<site>/house-edge/stats                messages and bytes in and out, every 60 s
CHANGE_ONLY = r"""// Change-only filter for the house stream. The device type comes from the retained zigbee2mqtt/bridge/devices
// document (by what a device exposes, not its model), so new or renamed devices need no code change.
// A new device type to filter = one line in FIELDS.
const FIELDS = {
  climate: ["temperature", "humidity", "battery"],
  light: ["state", "brightness", "color_temp", "color_mode"],
  trv: ["local_temperature", "occupied_heating_setpoint", "running_state", "system_mode", "heating_valve_position",
        "external_temperature_input", "battery"],
};
const parts = msg.topic.split("/");
const rest = parts.slice(3).join("/");
const base = parts.slice(0, 2).join("/") + "/house-edge/";
const raw = Buffer.isBuffer(msg.payload) ? msg.payload.toString() : String(msg.payload);
const st = context.get("st") || {in: 0, out: 0, inB: 0, outB: 0, last: {}, cls: {}, t: Date.now()};
st.in++; st.inB += raw.length;
const out = [];
function emit(topic, payload) { out.push({topic, payload}); st.out++; st.outB += payload.length; }
function props(e, acc) {
  if (!e || typeof e !== "object") return acc;
  if (e.property) acc.add(e.property);
  (e.features || []).forEach(f => props(f, acc));
  return acc;
}
function classOf(d) {
  const p = new Set();
  ((d.definition || {}).exposes || []).forEach(e => props(e, p));
  if (p.has("local_temperature")) return "trv";
  if (p.has("power")) return "plug";
  if (p.has("humidity")) return "climate";
  if (p.has("brightness")) return "light";
  return null;
}
if (rest === "zigbee2mqtt/bridge/devices") {
  try { JSON.parse(raw).forEach(d => { st.cls[d.friendly_name] = classOf(d); }); } catch (e) { node.warn("bridge/devices: " + e); }
} else if (/^zigbee2mqtt\/[^/]+$/.test(rest) && rest !== "zigbee2mqtt/bridge") {
  const fields = FIELDS[st.cls[rest.split("/")[1]]];
  if (fields) {
    let doc = null;
    try { doc = JSON.parse(raw); } catch (e) { }
    if (doc) {
      const key = JSON.stringify(fields.map(k => (doc[k] === undefined ? null : doc[k])));
      if (st.last[rest] !== key) { st.last[rest] = key; emit(base + rest, raw); }
    }
  }
// Step 6: C-Bus (cbus2-mqtt). A group's state and level arrive as two plain-text topics, re-sent by an hourly poll even
// when nothing changed. Kept: a real change, as ONE cloud-shaped record (every field present, null when not known, so
// the data flow can copy it as is); the unit type from the retained attributes; every trigger event.
} else if (/^cbus\/light\/[^/]+\/[^/]+\/attributes$/.test(rest)) {
  st.attrs = st.attrs || {};
  try { st.attrs[parts[6]] = JSON.parse(raw); } catch (e) { }
} else if (/^cbus\/light\/[^/]+\/[^/]+\/(state|brightness)$/.test(rest)) {
  if (st.last[rest] !== raw) {             // the hourly poll republishes unchanged levels: drop those
    st.last[rest] = raw;
    const g = parts[6], kind = parts[7], a = (st.attrs || {})[g] || {};
    const nag = g.replace(/^cbus_/, "").split("_").map(Number);
    emit(base + "cbus/record/" + g, JSON.stringify({
      ts: new Date().toISOString(), site: parts[1], deviceId: g, kind: "group",
      network: nag[0], application: nag[1], group: nag[2],
      state: kind === "state" ? raw : null, brightnessPct: kind === "brightness" ? Number(raw) : null,
      unitType: a.unit_type || null, eventType: null, triggerUnit: null}));
  }
} else if (/^cbus\/event\/[^/]+\/[^/]+\/state$/.test(rest)) {
  let e = {};
  try { e = JSON.parse(raw); } catch (x) { }
  const g = parts[6];
  const nag = g.replace(/^cbus_/, "").split("_").map(Number);
  emit(base + "cbus/record/" + g, JSON.stringify({
    ts: new Date().toISOString(), site: parts[1], deviceId: g, kind: "event",
    network: nag[0], application: nag[1], group: nag[2], state: null, brightnessPct: null, unitType: null,
    eventType: e.event_type || null, triggerUnit: e.trigger_unit || null}));
}
if (Date.now() - st.t > 60000) {
  st.t = Date.now();
  out.push({topic: base + "stats", payload: JSON.stringify({in: st.in, out: st.out, inBytes: st.inB, outBytes: st.outB})});
}
context.set("st", st);
node.status({text: `in ${st.in} / out ${st.out}`});
return [out];
"""
HT = "a1b2c3d4e5f60100"
flows += [
    {"id": HT, "type": "tab", "label": "House: change-only", "disabled": False,
     "info": "Replayed house: forwards Zigbee2MQTT state only when a mapped value changes, and C-Bus changes and events as records (part 10)."},
    {"id": n(0x101), "type": "comment", "z": HT, "name": "REPLAYED house capture: see tools/mqtt_replay.py", "info": "",
     "x": 230, "y": 40, "wires": []},
    {"id": n(0x102), "type": "mqtt in", "z": HT, "name": f"lab/{SITE}/house/#", "topic": f"lab/{SITE}/house/#", "qos": "1",
     "datatype": "utf8", "broker": BRK, "nl": False, "rap": True, "rh": 0, "inputs": 0, "x": 160, "y": 100,
     "wires": [[n(0x103)]]},
    {"id": n(0x103), "type": "function", "z": HT, "name": "change-only", "func": CHANGE_ONLY, "outputs": 1,
     "timeout": 0, "noerr": 0, "initialize": "", "finalize": "", "libs": [], "x": 380, "y": 100, "wires": [[n(0x104)]]},
    {"id": n(0x104), "type": "mqtt out", "z": HT, "name": "house-edge -> AIO broker", "topic": "", "qos": "1", "retain": "false",
     "respTopic": "", "contentType": "", "userProps": "", "correl": "", "expiry": "", "broker": BRK,
     "x": 610, "y": 100, "wires": []},
]
# --- Automations: the two house rules at the edge, in Node-RED (docs/automations.md) ---
# In:  the same lab/<site>/house/# subscription. Out: lab/<site>/house/zigbee2mqtt/<device>/set, for the two devices the
# broker's authorization allows this gateway to command (infra/aio/broker-external.bicep), and no other.
here = pathlib.Path(__file__).resolve().parent
rules = json.load(open(here.parent / "rules" / "house-rules.json"))
RULES = (here / "rules.js").read_text().replace("__RULES__", json.dumps(rules)).replace("__SITE__", SITE)
RT = "a1b2c3d4e5f60200"
flows += [
    {"id": RT, "type": "tab", "label": "House: rules", "disabled": False,
     "info": "Dusk: light on once when it is dark after dusk. Cold: valve set point up when the room is cold, down when warm."},
    {"id": n(0x201), "type": "comment", "z": RT, "name": "Thresholds: rules/house-rules.json. Commands reach the SIMULATED responder only",
     "info": "", "x": 290, "y": 40, "wires": []},
    {"id": n(0x202), "type": "mqtt in", "z": RT, "name": "device state", "topic": f"lab/{SITE}/house/zigbee2mqtt/+", "qos": "1",
     "datatype": "utf8", "broker": BRK, "nl": False, "rap": True, "rh": 0, "inputs": 0, "x": 130, "y": 100,
     "wires": [[n(0x203)]]},
    {"id": n(0x203), "type": "function", "z": RT, "name": "dusk and cold", "func": RULES, "outputs": 1,
     "timeout": 0, "noerr": 0, "initialize": "", "finalize": "", "libs": [], "x": 340, "y": 100, "wires": [[n(0x204)]]},
    {"id": n(0x204), "type": "mqtt out", "z": RT, "name": "command -> AIO broker", "topic": "", "qos": "1", "retain": "false",
     "respTopic": "", "contentType": "application/json", "userProps": "", "correl": "", "expiry": "", "broker": BRK,
     "x": 570, "y": 100, "wires": []},
]
json.dump(flows, open(sys.argv[1], "w"), indent=2)
print("wrote", len(flows), "nodes")
