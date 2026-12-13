"""The synthetic house (tools/house_synthetic.py) against what the rest of the repository expects of a capture. No Azure, no
cluster, no broker:  python3 -m unittest discover -s tests     (the Node-RED test runs when `node` is on the PATH)"""
import collections
import datetime
import gzip
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path[:0] = [os.path.join(ROOT, "tools"), os.path.join(ROOT, "functions", "house-rules")]
from house_traffic_stats import CLASS_OF_PREFIX, FIELDS, zclass  # noqa: E402
from rules import decide  # noqa: E402
from z2m_devices_dataset import device_class  # noqa: E402


def tool(name, *args):
    return subprocess.run([sys.executable, "-I", os.path.join(ROOT, "tools", name), *args], check=True, capture_output=True, text=True).stdout


def rows(*parts):
    path = os.path.join(*parts)
    with (gzip.open if path.endswith(".gz") else open)(path, "rt", encoding="utf-8") as f:
        return [json.loads(line) for line in f]


def text(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as f:
        return f.read()


def tree(path):
    return {str(p.relative_to(path)): p.read_bytes() for p in pathlib.Path(path).rglob("*") if p.is_file()}


class SyntheticHouse(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.tmp, cls.dir = tmp.name, os.path.join(tmp.name, "house")
        tool("house_synthetic.py", cls.dir)
        cls.zigbee = rows(cls.dir, "zigbee2mqtt", "replay-24h.jsonl.gz")
        cls.cbus = rows(cls.dir, "cbus", "replay-24h.jsonl")
        with open(os.path.join(cls.dir, "zigbee2mqtt", "bridge-devices.json"), encoding="utf-8") as f:
            cls.devices = json.load(f)

    def states(self):
        return [(r, json.loads(r["payload"])) for r in self.zigbee if re.fullmatch(r"zigbee2mqtt/[^/]+", r["topic"])]

    def test_the_same_seed_gives_the_same_files(self):
        for name, seed in (("again", "1"), ("other", "2")):
            tool("house_synthetic.py", os.path.join(self.tmp, name), "--seed", seed)
        self.assertEqual(tree(self.dir), tree(os.path.join(self.tmp, "again")))
        self.assertNotEqual(tree(self.dir), tree(os.path.join(self.tmp, "other")))

    def test_every_file_the_setup_copies_is_there(self):
        wanted = re.findall(r"(?:zigbee2mqtt|cbus)/[\w-]+\.json\S*", text("scripts", "house-replay.sh").split("for f in", 1)[1].split("; do", 1)[0])
        self.assertEqual(len(wanted), 6)
        for f in wanted:
            self.assertTrue(os.path.getsize(os.path.join(self.dir, f)), f)

    def test_lines_are_ordered_and_complete(self):
        for stream in (self.zigbee, self.cbus):
            times = [r["t"] for r in stream]
            self.assertEqual(times, sorted(times))
            self.assertTrue(0 <= times[0] and times[-1] < 86400)
            self.assertTrue(all(set(r) == {"t", "topic", "payload", "qos", "retain"} and isinstance(r["payload"], str) for r in stream))

    def test_the_replay_never_holds_a_command(self):
        self.assertFalse([r["topic"] for r in self.zigbee + self.cbus if "/set" in r["topic"] or "/get" in r["topic"]])

    def test_classes_and_addresses(self):
        kinds = collections.Counter(device_class(d) for d in self.devices if d["type"] != "Coordinator")
        self.assertEqual(kinds, {"climate": 20, "light": 22, "plug": 6, "trv": 25, None: 1})
        by_name = {d["friendly_name"]: d["ieee_address"] for d in self.devices}
        self.assertEqual(len(set(by_name.values())), len(self.devices))
        self.assertTrue(all(int(a, 16) < 0x1000 for a in by_name.values()), "an address that could belong to a real device")
        for r, doc in self.states():
            name = r["topic"].split("/")[1]
            self.assertEqual((doc["device"]["ieeeAddr"], doc["device"]["friendlyName"]), (by_name[name], name))

    def test_values_fit_the_delta_schemas(self):
        """Every column of the cloud schemas is sent by some device, with the type the schema says (a mismatch drops the record)."""
        bicep = text("infra", "cloud-sinks", "main.bicep")
        python_type = {"double": (int, float), "string": str}
        seen = collections.defaultdict(set)
        for r, doc in self.states():
            for k in FIELDS.get(zclass(r["topic"]), []):
                if k in doc:
                    seen[zclass(r["topic"]), k].add(type(doc[k]))
        for cls in CLASS_OF_PREFIX.values():
            table = bicep.split(f"name: 'zigbee-{cls}'", 1)[1].split("\n  }\n", 1)[0]
            columns = dict(re.findall(r"f\('(\w+)', '(\w+)'\)", table))
            self.assertEqual(set(columns), set(FIELDS[cls]))
            for column, kind in columns.items():
                self.assertTrue(seen[cls, column], f"{cls}.{column} is never sent")
                self.assertTrue(all(issubclass(t, python_type[kind]) and t is not bool for t in seen[cls, column]), f"{cls}.{column}: {seen[cls, column]}")

    def test_message_types_that_are_not_devices(self):
        snapshot = [r for r in self.zigbee if r["topic"].endswith("/availability") and r["t"] == 0]
        self.assertEqual(collections.Counter(json.loads(r["payload"])["state"] for r in snapshot), {"online": 72, "offline": 2})
        self.assertTrue(all(r["retain"] for r in snapshot))
        events = [json.loads(r["payload"]) for r in self.zigbee if r["topic"] == "zigbee2mqtt/bridge/event"]
        self.assertEqual([e["data"]["friendly_name"] for e in events], ["light-22"])

    def test_the_day_gives_both_rules_something_to_do(self):
        cfg = json.loads(text("rules", "house-rules.json"))
        day = os.path.join(self.tmp, "day.jsonl")
        tool("rules_day.py", "--rules", os.path.join(ROOT, "rules", "house-rules.json"),
             "--capture", os.path.join(self.dir, "zigbee2mqtt", "replay-24h.jsonl.gz"), "--out", day)
        start, state, sent = datetime.datetime(2026, 12, 11, 21, tzinfo=datetime.timezone.utc), {}, []
        # As in scripts/rules-day.sh: the rule has switched the light on before the day starts, and the valve is low.
        state = {"rules": {"dusk": {"latched": True, "sentAt": 0}}, "known": {"thermostat-trv-04": {"occupied_heating_setpoint": 16}}}
        for r in rows(day):
            now = start + datetime.timedelta(seconds=r["t"])
            event = {**json.loads(r["payload"]), "topic": "lab/edge01/house/" + r["topic"], "last_seen": now.isoformat(), "edgeTime": now.isoformat()}
            command, _ = decide(event, cfg, state, now, 30)
            if command:
                state["known"].setdefault(command["device"], {}).update(command["payload"])  # the device echoes it
                sent.append((command["rule"], command["payload"]))
        cold = cfg["cold"]
        self.assertEqual([p for rule, p in sent if rule == "cold"], [cold["fire"], cold["reset"]] * 2)
        self.assertEqual([p for rule, p in sent if rule == "dusk"], [cfg["dusk"]["fire"]])

    @unittest.skipUnless(shutil.which("node"), "node is not installed")
    def test_node_red_forwards_what_the_statistics_predict(self):
        """The committed change-only function, run over the whole day, against tools/house_traffic_stats.py."""
        stats = tool("house_traffic_stats.py", os.path.join(self.dir, "zigbee2mqtt", "replay-24h.jsonl.gz"), os.path.join(self.dir, "cbus", "replay-24h.jsonl"))
        predicted = {line.split()[0]: int(line.split()[4]) for line in stats.splitlines() if re.match(r"(trv|light|climate|cbus-\w+) ", line)}
        func = next(n["func"] for n in json.loads(text("nodered", "flows.json")) if n.get("name") == "change-only")
        harness = """
const fs = require("fs"), zlib = require("zlib"), path = require("path"), dir = process.argv[2];
const store = {}, context = {get: k => store[k], set: (k, v) => { store[k] = v; }}, node = {status() {}, warn(m) { throw new Error(m); }};
const run = new Function("msg", "context", "node", fs.readFileSync(0, "utf8")), n = {};
const lines = b => b.toString().trim().split("\\n").map(l => JSON.parse(l));
const z = path.join(dir, "zigbee2mqtt");
const all = [{t: -1, topic: "zigbee2mqtt/bridge/devices", payload: fs.readFileSync(path.join(z, "bridge-devices.json"), "utf8")},
  ...lines(zlib.gunzipSync(fs.readFileSync(path.join(z, "replay-24h.jsonl.gz")))), ...lines(fs.readFileSync(path.join(dir, "cbus", "replay-24h.jsonl")))];
for (const r of all.sort((a, b) => a.t - b.t))
  for (const m of (run({topic: "lab/edge01/house/" + r.topic, payload: r.payload}, context, node) || [[]])[0]) {
    const p = m.topic.split("/"), kind = p[3] === "cbus" ? "cbus-" + JSON.parse(m.payload).kind : (store.st.cls[p[4]] || p[3]);
    n[kind] = (n[kind] || 0) + 1;
  }
console.log(JSON.stringify(n));
"""
        script = os.path.join(self.tmp, "change-only.js")
        with open(script, "w") as f:
            f.write(harness)
        out = json.loads(subprocess.run(["node", script, self.dir], input=func, check=True, capture_output=True, text=True).stdout)
        out.pop("stats", None)
        self.assertEqual(out, predicted)


if __name__ == "__main__":
    unittest.main()
