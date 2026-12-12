import datetime
import json
import os
import unittest

from rules import after_dusk, decide

CFG = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "rules", "house-rules.json")))
T0 = datetime.datetime(2026, 12, 12, 18, 0, tzinfo=datetime.timezone.utc)
P = "lab/edge01/house/zigbee2mqtt/"


class Rules(unittest.TestCase):
    def setUp(self):
        self.state, self.now = {}, T0

    def say(self, device, age=0.5, at="2026-12-12T18:00:00.000Z", **fields):
        self.now += datetime.timedelta(seconds=5)
        edge = (self.now - datetime.timedelta(seconds=age)).isoformat()
        command, why = decide({"topic": P + device, "edgeTime": edge, "last_seen": at, **fields}, CFG, self.state, self.now, 30)
        return (command or {}).get("payload"), why

    def test_dusk_once(self):
        self.assertIsNone(self.say("light-level-01", illuminance=10, at="2026-12-12T12:00:00.000Z")[0])
        self.assertEqual(self.say("light-level-01", illuminance=10)[0], CFG["dusk"]["fire"])
        for v in (8, 40, 9, 300):
            self.assertIsNone(self.say("light-level-01", illuminance=v)[0])
        self.assertEqual(self.say("light-level-01", illuminance=10)[0], CFG["dusk"]["fire"])

    def test_cold_band(self):
        got = [self.say("temperature-humidity-09", temperature=t)[0] for t in (18.4, 16.5, 16.2, 17.4, 18.1, 17.3)]
        self.assertEqual(got, [None, CFG["cold"]["fire"], None, None, CFG["cold"]["reset"], None])

    def test_a_stale_reading_changes_nothing(self):
        payload, why = self.say("temperature-humidity-09", temperature=10, age=300)
        self.assertIsNone(payload)
        self.assertTrue(why.startswith("stale"))
        self.assertEqual(self.say("temperature-humidity-09", temperature=10)[0], CFG["cold"]["fire"])  # a fresh one still fires

    def test_no_command_for_what_is_already_so(self):
        self.say("light-04", state="ON", brightness=120)
        self.assertEqual(self.say("light-level-01", illuminance=10), (None, "already so"))

    def test_season(self):
        self.assertTrue(after_dusk("2026-12-12T15:50:00Z"))
        self.assertFalse(after_dusk("2026-06-21T19:30:00Z"))


if __name__ == "__main__":
    unittest.main()
