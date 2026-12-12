// The two house rules in Node-RED (docs/automations.md). Thresholds come from rules/house-rules.json at build time.
// State, per rule: latched (has it fired since it was last re-armed?) and when it last sent a command. It is kept in
// the context store named by the pod's RULE_STORE: "memory" forgets on a restart, "disk" survives one.
const CFG = __RULES__;
const STORE = env.get("RULE_STORE") || "memory";
const base = "lab/__SITE__/house/zigbee2mqtt/";
if (!msg.topic.startsWith(base)) return null;
const device = msg.topic.slice(base.length);
if (device.includes("/")) return null;                // only device state, never /set or /availability
let doc;
try { doc = JSON.parse(msg.payload); } catch (e) { return null; }

// "Dusk-ish": half an hour before a rough sunset for 53 degrees north, in UTC, from the day of the year.
function afterDusk(iso) {
  const t = new Date(iso);
  const doy = 30.4 * t.getUTCMonth() + t.getUTCDate();
  const sunset = 18.54 + 2.4 * Math.cos(2 * Math.PI * (doy - 172) / 365);
  return t.getUTCHours() + t.getUTCMinutes() / 60 >= sunset - 0.5;
}
const out = [];
for (const id of ["dusk", "cold"]) {
  const r = CFG[id], target = CFG.targets.nodered[id];
  if (device === target) {                            // what the device says about itself: used to skip a no-op command
    const known = context.get("known_" + id, "memory") || {};
    context.set("known_" + id, Object.assign(known, doc), "memory");
  }
  const v = doc[r.field];
  if (device !== r.sensor || typeof v !== "number") continue;
  const st = context.get("rule_" + id, STORE) || { latched: false, sentAt: 0 };
  let send = null;
  if (!st.latched && v < r.fireBelow && (!r.afterDusk || afterDusk(doc.last_seen))) { st.latched = true; send = r.fire; }
  else if (st.latched && v > r.resetAbove) { st.latched = false; send = r.reset || null; }
  else continue;
  if (send && Date.now() - st.sentAt < CFG.minIntervalMs) continue;   // too soon: leave the latch, the next reading retries
  const known = context.get("known_" + id, "memory") || {};
  if (send && Object.keys(send).every(k => known[k] === send[k])) send = null;   // it already is: no repeat command
  if (send) { st.sentAt = Date.now(); out.push({ topic: base + target + "/set", payload: JSON.stringify(send) }); }
  context.set("rule_" + id, st, STORE);
  node.status({ fill: st.latched ? "green" : "grey", shape: "dot", text: `${id}: ${v} -> ${st.latched ? "on" : "armed"}` });
}
return [out];
