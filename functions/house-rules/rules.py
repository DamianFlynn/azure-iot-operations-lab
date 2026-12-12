"""The two house rules, in the cloud: the same decision as nodered/rules.js and operators/houserules, plus one the edge
doesn't need: a reading that is too old is not acted on (it waited somewhere while the link was down).

Pure functions, no Azure: `python3 -m unittest` in this folder runs the tests."""
import datetime
import math


def parse(iso):
    return datetime.datetime.fromisoformat(iso.replace("Z", "+00:00"))


def after_dusk(iso):
    """Half an hour before a rough sunset for 53 degrees north, in UTC, from the day of the year."""
    t = parse(iso)
    doy = 30.4 * (t.month - 1) + t.day
    return t.hour + t.minute / 60 >= 18.04 + 2.4 * math.cos(2 * math.pi * (doy - 172) / 365)


def decide(event, cfg, state, now, max_age_s):
    """One event from the edge and the whole remembered state in; (command or None, why) out. Changes `state`."""
    device = event["topic"].rsplit("/", 1)[-1]
    targets = cfg["targets"]["cloud"]
    for rule_id, target in targets.items():
        if device == target:
            known = state.setdefault("known", {}).setdefault(target, {})
            known.update({k: v for k, v in event.items() if v is not None and k not in ("topic", "edgeTime", "last_seen")})
            return None, "device state"
    for rule_id, target in targets.items():
        rule = cfg[rule_id]
        value = event.get(rule["field"])
        if device != rule["sensor"] or not isinstance(value, (int, float)):
            continue
        age = (now - parse(event["edgeTime"])).total_seconds()
        if age > max_age_s:
            return None, f"stale: {age:.0f} s old"
        st = state.setdefault("rules", {}).setdefault(rule_id, {"latched": False, "sentAt": 0})
        if not st["latched"] and value < rule["fireBelow"] and (not rule.get("afterDusk") or after_dusk(event["last_seen"])):
            latched, command = True, rule["fire"]
        elif st["latched"] and value > rule["resetAbove"]:
            latched, command = False, rule.get("reset")
        else:
            return None, "nothing to do"
        ms = int(now.timestamp() * 1000)
        if command and ms - st["sentAt"] < cfg["minIntervalMs"]:
            return None, "too soon"
        st["latched"] = latched
        known = state.get("known", {}).get(target, {})
        if not command or all(known.get(k) == v for k, v in command.items()):
            return None, "already so" if command else "re-armed"
        st["sentAt"] = ms
        return {"device": target, "payload": command, "rule": rule_id}, f"fired, reading {age:.1f} s old"
    return None, "not ours"
