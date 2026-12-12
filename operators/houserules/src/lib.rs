//! Azure IoT Operations data flow graph operators for the house rules (docs/automations.md).
//!   houserules/map      every message in; a command out (topic and payload replaced), or the marker {"pending":true}
//!   houserules/filter   drops the marker (a map operator can't drop a message itself)
#![allow(clippy::missing_safety_doc)]
pub mod engine;

#[cfg(target_arch = "wasm32")]
mod map_houserules {
    use crate::engine::{Engine, Store};
    use std::cell::RefCell;
    use wasm_graph_sdk::logger::{self, Level};
    use wasm_graph_sdk::macros::map_operator;
    use wasm_graph_sdk::state_store;

    const ME: &str = "houserules/map";
    thread_local! { static ENGINE: RefCell<Option<Engine>> = const { RefCell::new(None) }; }

    struct StateStore;
    impl Store for StateStore {
        fn get(&self, key: &str) -> Result<Option<String>, String> {
            let got = state_store::get(key.as_bytes(), None).map_err(|e| format!("state store get {key}: {e}"))?;
            Ok(got.response.map(|v| String::from_utf8_lossy(&v).into_owned()))
        }
        fn set(&mut self, key: &str, value: &str) -> Result<(), String> {
            let options = state_store::SetOptions { conditions: state_store::SetConditions::Unconditional, expires: None };
            state_store::set(key.as_bytes(), value.as_bytes(), None, None, options)
                .map(|_| ())
                .map_err(|e| format!("state store set {key}: {e}"))
        }
    }

    fn init(configuration: ModuleConfiguration) -> bool {
        let find = |name: &str| configuration.properties.iter().find(|(k, _)| k == name).map(|(_, v)| v.clone());
        // The runtime calls EVERY operator's init in this module for every node that uses it, so this one also runs for the
        // filter node, which has no parameters. That is not an error; without rules the map refuses each message instead.
        let Some(rules) = find("rules") else {
            logger::log(Level::Info, ME, "no `rules` parameter: nothing to do on this node");
            return true;
        };
        let engine = Engine::new(&rules, find("engine").as_deref().unwrap_or("wasm"));
        match engine {
            Ok(engine) => {
                logger::log(Level::Info, ME, "rules loaded");
                ENGINE.with(|e| *e.borrow_mut() = Some(engine));
                true
            }
            Err(error) => {
                logger::log(Level::Error, ME, &error);
                false // the graph doesn't start: better than running without rules
            }
        }
    }

    #[map_operator(init = "init")]
    fn rules(input: DataModel) -> Result<DataModel, Error> {
        let DataModel::Message(mut message) = input else {
            return Err(Error { message: "expected a message".into() });
        };
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
        let topic = String::from_utf8_lossy(&message.topic.read()).into_owned();
        let payload = message.payload.read();
        let command = ENGINE
            .with(|e| e.borrow_mut().as_mut().ok_or("not initialised".to_string())?.process(&topic, &payload, now, &mut StateStore))
            .map_err(|error| {
                logger::log(Level::Error, ME, &error);
                Error { message: error }
            })?;
        message.schema = None;
        match command {
            Some(c) => {
                logger::log(Level::Info, ME, &format!("rule {} fired: {} {}", c.rule, c.topic, c.payload));
                message.topic = BufferOrBytes::Bytes(c.topic.into_bytes());
                message.payload = BufferOrBytes::Bytes(c.payload.into_bytes());
                message.properties.user_properties = vec![(BufferOrString::String("rule".into()), BufferOrString::String(c.rule.into()))];
            }
            None => message.payload = BufferOrBytes::Bytes(br#"{"pending":true}"#.to_vec()),
        }
        Ok(DataModel::Message(message))
    }
}

#[cfg(target_arch = "wasm32")]
mod filter_houserules {
    use wasm_graph_sdk::macros::filter_operator;

    fn init(_configuration: ModuleConfiguration) -> bool {
        true
    }

    #[filter_operator(init = "init")]
    fn keep(input: DataModel) -> Result<bool, Error> {
        let DataModel::Message(message) = input else {
            return Ok(false);
        };
        Ok(message.payload.read() != br#"{"pending":true}"#) // true = keep (the built-in filter is the other way round)
    }
}
