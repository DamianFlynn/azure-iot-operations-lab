//! The two house rules as a pure function: message in, at most one command out. No Azure types, so `cargo test` runs it.
//! Same rules, same numbers as nodered/rules.js and functions/house-rules/function_app.py (rules/house-rules.json).
use serde_json::{json, Map, Value};
use std::collections::HashMap;

/// Where a rule keeps what it must remember. In the cluster this is the Azure IoT Operations state store.
pub trait Store {
    fn get(&self, key: &str) -> Result<Option<String>, String>;
    fn set(&mut self, key: &str, value: &str) -> Result<(), String>;
}

pub struct Engine {
    config: Value,
    name: String,
    /// What each target last said about itself (memory only: losing it costs at most one repeated command).
    known: HashMap<String, Map<String, Value>>,
}

pub struct Command {
    pub topic: String,
    pub payload: String,
    pub rule: &'static str,
}

/// "Dusk-ish": half an hour before a rough sunset for 53 degrees north, UTC, from the day of the year.
/// `iso` is YYYY-MM-DDTHH:MM:...Z.
pub fn after_dusk(iso: &str) -> bool {
    let n = |a: usize, b: usize| iso.get(a..b).and_then(|s| s.parse::<f64>().ok());
    let (Some(month), Some(day), Some(hour), Some(minute)) = (n(5, 7), n(8, 10), n(11, 13), n(14, 16)) else {
        return false;
    };
    let doy = 30.4 * (month - 1.0) + day;
    let sunset = 18.54 + 2.4 * (2.0 * std::f64::consts::PI * (doy - 172.0) / 365.0).cos();
    hour + minute / 60.0 >= sunset - 0.5
}

impl Engine {
    pub fn new(config: &str, name: &str) -> Result<Self, String> {
        let config: Value = serde_json::from_str(config).map_err(|e| format!("rules are not JSON: {e}"))?;
        for id in ["dusk", "cold"] {
            if config["targets"][name][id].as_str().is_none() || config[id]["fireBelow"].as_f64().is_none() {
                return Err(format!("rule {id}: no target for engine {name}, or no fireBelow"));
            }
        }
        Ok(Engine { config, name: name.into(), known: HashMap::new() })
    }

    pub fn process(&mut self, topic: &str, payload: &[u8], now_ms: u64, store: &mut dyn Store) -> Result<Option<Command>, String> {
        let (prefix, device) = topic.rsplit_once('/').ok_or("topic has one level")?;
        let doc: Value = serde_json::from_slice(payload).map_err(|e| format!("payload is not JSON: {e}"))?;
        for id in ["dusk", "cold"] {
            let target = self.config["targets"][&self.name][id].as_str().unwrap_or_default().to_owned();
            if device == target {
                if let Some(fields) = doc.as_object() {
                    self.known.entry(target.clone()).or_default().extend(fields.clone());
                }
            }
            let rule = &self.config[id];
            if rule["sensor"].as_str() != Some(device) {
                continue;
            }
            let Some(value) = rule["field"].as_str().and_then(|f| doc[f].as_f64()) else { continue };
            let key = format!("lab_rules/{}/{id}", self.name);
            // A store that can't be read is an error, not "never fired": the message is dropped and nothing is switched.
            let state: Value = match store.get(&key)? {
                Some(s) => serde_json::from_str(&s).map_err(|e| format!("bad state in {key}: {e}"))?,
                None => json!({"latched": false, "sentAt": 0}),
            };
            let latched = state["latched"].as_bool().unwrap_or(false);
            let sent_at = state["sentAt"].as_u64().unwrap_or(0);
            let dusk_ok = !rule["afterDusk"].as_bool().unwrap_or(false) || after_dusk(doc["last_seen"].as_str().unwrap_or(""));
            let (next, command) = if !latched && value < rule["fireBelow"].as_f64().unwrap_or(f64::MIN) && dusk_ok {
                (true, rule.get("fire"))
            } else if latched && value > rule["resetAbove"].as_f64().unwrap_or(f64::MAX) {
                (false, rule.get("reset"))
            } else {
                continue;
            };
            let min_interval = self.config["minIntervalMs"].as_u64().unwrap_or(0);
            if command.is_some() && now_ms.saturating_sub(sent_at) < min_interval {
                continue; // too soon: leave the latch, the next reading retries
            }
            // It already is what the command would make it: no repeat.
            let known = self.known.get(&target);
            let command = command.and_then(Value::as_object).filter(|c| !c.iter().all(|(k, v)| known.and_then(|s| s.get(k)) == Some(v)));
            let sent_at = if command.is_some() { now_ms } else { sent_at };
            // State first, command second: a crash between the two loses one command, it never repeats one.
            store.set(&key, &json!({"latched": next, "sentAt": sent_at}).to_string())?;
            return Ok(command.map(|c| Command {
                topic: format!("{prefix}/{target}/set"),
                payload: Value::Object(c.clone()).to_string(),
                rule: id,
            }));
        }
        Ok(None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Default)]
    struct Mem(HashMap<String, String>);
    impl Store for Mem {
        fn get(&self, key: &str) -> Result<Option<String>, String> {
            Ok(self.0.get(key).cloned())
        }
        fn set(&mut self, key: &str, value: &str) -> Result<(), String> {
            self.0.insert(key.into(), value.into());
            Ok(())
        }
    }
    struct Broken;
    impl Store for Broken {
        fn get(&self, _: &str) -> Result<Option<String>, String> {
            Err("down".into())
        }
        fn set(&mut self, _: &str, _: &str) -> Result<(), String> {
            Err("down".into())
        }
    }
    const RULES: &str = include_str!("../house-rules.json");
    const P: &str = "lab/edge01/house/zigbee2mqtt";

    fn engine() -> Engine {
        Engine::new(RULES, "wasm").unwrap()
    }
    fn lux(e: &mut Engine, s: &mut dyn Store, v: f64, at: &str, now: u64) -> Option<String> {
        let body = json!({"illuminance": v, "last_seen": format!("2026-12-12T{at}:00.000Z")}).to_string();
        e.process(&format!("{P}/light-level-01"), body.as_bytes(), now, s).unwrap().map(|c| format!("{} {}", c.topic, c.payload))
    }
    fn temp(e: &mut Engine, s: &mut dyn Store, v: f64, now: u64) -> Option<String> {
        let body = json!({"temperature": v}).to_string();
        e.process(&format!("{P}/temperature-humidity-09"), body.as_bytes(), now, s).unwrap().map(|c| c.payload)
    }

    #[test]
    fn dusk_fires_once_and_rearms() {
        let (mut e, mut s) = (engine(), Mem::default());
        assert_eq!(lux(&mut e, &mut s, 10., "12:00", 10_000), None); // dark, but noon
        let cmd = lux(&mut e, &mut s, 10., "18:00", 20_000).unwrap();
        assert_eq!(cmd, format!(r#"{P}/light-03/set {{"brightness":120,"state":"ON"}}"#));
        assert_eq!(lux(&mut e, &mut s, 8., "18:05", 30_000), None);
        assert_eq!(lux(&mut e, &mut s, 40., "18:06", 40_000), None);
        assert_eq!(lux(&mut e, &mut s, 9., "18:07", 50_000), None);
        assert_eq!(lux(&mut e, &mut s, 300., "18:08", 60_000), None); // re-armed
        assert!(lux(&mut e, &mut s, 9., "18:09", 70_000).is_some());
    }
    #[test]
    fn a_restart_keeps_the_latch() {
        let mut s = Mem::default();
        assert!(lux(&mut engine(), &mut s, 10., "18:00", 20_000).is_some());
        assert_eq!(lux(&mut engine(), &mut s, 10., "18:05", 30_000), None);
    }
    #[test]
    fn cold_has_a_band() {
        let (mut e, mut s) = (engine(), Mem::default());
        assert_eq!(temp(&mut e, &mut s, 18.4, 10_000), None);
        assert_eq!(temp(&mut e, &mut s, 16.5, 20_000).unwrap(), r#"{"occupied_heating_setpoint":20}"#);
        assert_eq!(temp(&mut e, &mut s, 17.4, 30_000), None);
        assert_eq!(temp(&mut e, &mut s, 18.1, 40_000).unwrap(), r#"{"occupied_heating_setpoint":16}"#);
        assert_eq!(temp(&mut e, &mut s, 17.3, 50_000), None);
    }
    #[test]
    fn no_command_for_a_light_that_is_on_and_none_too_soon() {
        let (mut e, mut s) = (engine(), Mem::default());
        e.process(&format!("{P}/light-03"), br#"{"state":"ON","brightness":120}"#, 1, &mut s).unwrap();
        assert_eq!(lux(&mut e, &mut s, 10., "18:00", 20_000), None);
        assert!(temp(&mut e, &mut s, 16.0, 30_000).is_some());
        assert_eq!(temp(&mut e, &mut s, 18.5, 30_500), None); // 500 ms later: too soon
        assert!(temp(&mut e, &mut s, 18.5, 31_500).is_some()); // the next reading gets through
    }
    #[test]
    fn no_state_store_means_no_command() {
        let body = json!({"temperature": 10}).to_string();
        assert!(engine().process(&format!("{P}/temperature-humidity-09"), body.as_bytes(), 1, &mut Broken).is_err());
    }
    #[test]
    fn dusk_moves_with_the_season() {
        assert!(after_dusk("2026-12-12T15:50:00.000Z") && !after_dusk("2026-12-12T15:00:00.000Z"));
        assert!(after_dusk("2026-06-21T20:40:00.000Z") && !after_dusk("2026-06-21T19:30:00.000Z"));
        assert!(!after_dusk("nonsense"));
    }
}
