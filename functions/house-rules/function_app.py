"""Azure Function (Flex Consumption, Python): the house rules evaluated in the cloud (docs/automations.md).

Event hub `rules` (from the data flow graph rule-cloud-up) -> decide() -> Event Grid's HTTP publish -> MQTT topic
cmd/<site>/zigbee2mqtt/<device>/set -> the edge's allow-listed command flow. Managed identity everywhere, no keys, and no
package beyond the Functions worker: the three calls to Azure are plain HTTPS.

The rules' memory is one small blob. A Function keeps nothing between runs, so this is the part the edge got for free.
"""
import datetime
import json
import logging
import os
import time
import urllib.error
import urllib.parse
import urllib.request

import azure.functions as func

from rules import decide

app = func.FunctionApp()
HERE = os.path.dirname(os.path.abspath(__file__))
CFG = json.load(open(os.path.join(HERE, "house-rules.json")))
STATE_URL = os.environ.get("STATE_BLOB_URL", "")
GRID_HOST = os.environ.get("EVENTGRID_MQTT_HOST", "")
SITE = os.environ.get("SITE", "edge01")
MAX_AGE_S = float(os.environ.get("MAX_READING_AGE_S", "30"))
EXPIRY_S = os.environ.get("COMMAND_EXPIRY_S", "30")
_tokens = {}


def token(resource):
    value, expires = _tokens.get(resource, ("", 0))
    if expires - time.time() < 300:
        url = f"{os.environ['IDENTITY_ENDPOINT']}?api-version=2019-08-01&resource={urllib.parse.quote(resource)}"
        req = urllib.request.Request(url, headers={"X-IDENTITY-HEADER": os.environ["IDENTITY_HEADER"]})
        doc = json.load(urllib.request.urlopen(req, timeout=10))
        value, expires = doc["access_token"], int(doc["expires_on"])
        _tokens[resource] = (value, expires)
    return value


def blob(method, body=None, etag=None):
    headers = {"Authorization": f"Bearer {token('https://storage.azure.com/')}", "x-ms-version": "2023-11-03"}
    if method == "PUT":
        headers.update({"x-ms-blob-type": "BlockBlob", "Content-Type": "application/json"})
        # Two copies of this function must not both act on the same reading: the second write fails (412) and is retried.
        headers.update({"If-Match": etag} if etag else {"If-None-Match": "*"})
    return urllib.request.urlopen(urllib.request.Request(STATE_URL, data=body, method=method, headers=headers), timeout=10)


def load_state():
    try:
        r = blob("GET")
        return json.load(r), r.headers["ETag"]
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return {}, None
        raise


def send(command):
    topic = f"cmd/{SITE}/zigbee2mqtt/{command['device']}/set"
    url = f"https://{GRID_HOST}/mqtt/messages?topic={urllib.parse.quote(topic, safe='')}&api-version=2025-02-15-preview"
    req = urllib.request.Request(url, data=json.dumps(command["payload"]).encode(), method="POST", headers={
        "Authorization": f"Bearer {token('https://eventgrid.azure.net/')}", "Content-Type": "application/json",
        "mqtt-qos": "1", "mqtt-message-expiry-interval": EXPIRY_S})  # a command nobody collects in time is dropped
    with urllib.request.urlopen(req, timeout=10) as r:
        return r.status


@app.event_hub_message_trigger(arg_name="events", event_hub_name="rules", connection="RulesEventHub",
                               consumer_group="rules", cardinality=func.Cardinality.MANY)
def house_rules(events):
    state, etag = load_state()
    before = json.dumps(state, sort_keys=True)
    commands = []
    for e in events:
        event = json.loads(e.get_body())
        now = datetime.datetime.now(datetime.timezone.utc)
        command, why = decide(event, CFG, state, now, MAX_AGE_S)
        hub_ms = (now - e.enqueued_time.replace(tzinfo=datetime.timezone.utc)).total_seconds() * 1000 if e.enqueued_time else -1
        logging.info("RULE %s edgeTime=%s hub->function=%d ms: %s", event["topic"].rsplit("/", 1)[-1], event.get("edgeTime"), hub_ms, why)
        if command:
            commands.append(command)
    if json.dumps(state, sort_keys=True) != before:
        blob("PUT", json.dumps(state).encode(), etag)  # state first, command second: a crash loses a command, never repeats one
    for command in commands:
        t = time.time()
        logging.info("RULE %s command %s %s -> HTTP %s in %d ms", command["rule"], command["device"], json.dumps(command["payload"]),
                     send(command), (time.time() - t) * 1000)
