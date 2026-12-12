#!/usr/bin/env python3
"""Publishes the solar model and report to a Power BI / Fabric workspace, with no browser, no Windows and no stored secret.

  scripts/analytics-deploy.py check                              read only: capacities, licence mode, what exists
  scripts/analytics-deploy.py powerbi --account <sa> --yes       workspace, its identity, storage role, connection, import model, report, refresh
  scripts/analytics-deploy.py fabric  --account <sa> --yes       lakehouse + shortcuts + Direct Lake model (needs a TRIAL capacity)
  scripts/analytics-deploy.py query                              runs the measures (DAX) and prints them
  scripts/analytics-deploy.py export  --out solar.pdf            the report as PDF (needs the workspace on a capacity)
  scripts/analytics-deploy.py down    --account <sa> --yes       removes everything the two steps made

State on 2026-12-12: `check`, `powerbi` and `query` work on a Power BI Pro licence with no Fabric capacity; `fabric` and `export`
work on the free trial (F4). `down` waits for the teardown: it is written from Learn and has NOT been run.

How it signs in: the Azure CLI context in AZURE_CONFIG_DIR. Tokens stay in this process. The storage account is read by the
workspace's own identity (an Entra service principal that Fabric manages), not by a person.
It never buys anything: it refuses any capacity that is not a trial.
"""
import argparse
import base64
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent.parent / "analytics/powerbi"
AZ = os.environ.get("AZ") or shutil.which("az") or os.path.expanduser("~/.local/bin/az")
FABRIC, PBI = "https://api.fabric.microsoft.com", "https://api.powerbi.com"
READER = "Storage Blob Data Reader"
_tokens = {}


def az(*args):
    return subprocess.run([AZ, *args], check=True, capture_output=True, text=True).stdout.strip()


def token(base):
    res = "https://analysis.windows.net/powerbi/api" if base == PBI else FABRIC
    got, at = _tokens.get(res, (None, 0))
    if time.time() - at > 1200:
        got = az("account", "get-access-token", "--resource", res, "--query", "accessToken", "-o", "tsv")
        _tokens[res] = (got, time.time())
    return got


def call(method, url, body=None, base=FABRIC):
    """One API call; follows Fabric's long-running operations to their result."""
    if url.startswith("/"):
        url = base + url
    req = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + token(base), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            status, head, raw = r.status, r.headers, r.read()
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {url.split('?')[0]} -> HTTP {e.code}\n{e.read().decode()[:1500]}")
    if status == 202 and head.get("x-ms-operation-id"):
        op = head["x-ms-operation-id"]
        while True:
            time.sleep(int(head.get("Retry-After") or 5))
            st = call("GET", f"/v1/operations/{op}")
            if st["status"] == "Failed":
                sys.exit(f"{method} {url.split('?')[0]} failed: {json.dumps(st.get('error'))[:1500]}")
            if st["status"] == "Succeeded":
                try:
                    with urllib.request.urlopen(urllib.request.Request(
                            f"{FABRIC}/v1/operations/{op}/result", headers={"Authorization": "Bearer " + token(FABRIC)})) as r:
                        return json.loads(r.read() or b"{}")
                except urllib.error.HTTPError:
                    return {}  # some operations have no result
    return json.loads(raw) if raw else {}


def find(items, name):
    return next((i for i in items if i.get("displayName") == name), None)


def workspace(name):
    return find(call("GET", "/v1/workspaces")["value"], name)


def need_workspace(name):
    return workspace(name) or sys.exit(f"no workspace '{name}': run the powerbi step first")


def trial():
    """A trial capacity, or None. Trial SKUs start with FT; everything else is paid and is never used."""
    return next((c for c in call("GET", "/v1/capacities")["value"]
                 if c.get("sku", "").upper().startswith("FT") and c.get("state") == "Active"), None)


def parts(folder, replace, override=None):
    out = []
    for p in sorted(folder.rglob("*")):
        rel = p.relative_to(folder).as_posix()
        if p.is_dir() or rel.startswith(".pbi/"):
            continue
        text = (override or {}).get(rel) or p.read_text()
        for a, b in replace.items():
            text = text.replace(a, b)
        out.append({"path": rel, "payload": base64.b64encode(text.encode()).decode(), "payloadType": "InlineBase64"})
    return {"parts": out}


def publish(ws, kind, name, definition):
    """Creates the item, or updates its definition when it exists."""
    have = find(call("GET", f"/v1/workspaces/{ws}/{kind}")["value"], name)
    if have:
        call("POST", f"/v1/workspaces/{ws}/{kind}/{have['id']}/updateDefinition", {"definition": definition})
    else:
        call("POST", f"/v1/workspaces/{ws}/{kind}", {"displayName": name, "definition": definition})
        have = find(call("GET", f"/v1/workspaces/{ws}/{kind}")["value"], name)
    print(f"{kind}: {name} published")
    return have["id"]


def storage_id(account):
    return az("storage", "account", "list", "--query", f"[?name=='{account}'].id | [0]", "-o", "tsv")


def connection(ws_name, account, container):
    name = f"{ws_name}-{container}"
    have = find(call("GET", "/v1/connections")["value"], name)
    if not have:
        have = call("POST", "/v1/connections", {
            "connectivityType": "ShareableCloud", "displayName": name, "privacyLevel": "Organizational",
            "connectionDetails": {"type": "AzureDataLakeStorage", "creationMethod": "AzureDataLakeStorage", "parameters": [
                {"dataType": "Text", "name": "server", "value": f"https://{account}.dfs.core.windows.net"},
                {"dataType": "Text", "name": "path", "value": container}]},
            "credentialDetails": {"singleSignOnType": "None", "connectionEncryption": "NotEncrypted",
                                  "skipTestConnection": False, "credentials": {"credentialType": "WorkspaceIdentity"}}})
    print(f"connection: {name}")
    return have


def refresh(ws, model):
    call("POST", f"/v1.0/myorg/groups/{ws}/datasets/{model}/refreshes", {"notifyOption": "NoNotification"}, PBI)
    while True:
        time.sleep(10)
        last = call("GET", f"/v1.0/myorg/groups/{ws}/datasets/{model}/refreshes?$top=1", base=PBI)["value"][0]
        if last["status"] != "Unknown":
            print(f"refresh: {last['status']} {last.get('serviceExceptionJson', '')}")
            return last["status"] == "Completed"


def do_check(a):
    for c in call("GET", "/v1/capacities")["value"]:
        print(f"capacity: {c.get('displayName')} {c.get('sku')} {c.get('region')} {c.get('state')}")
    print("trial capacity:", "yes" if trial() else "none (start one in the browser: docs/enterprise-analytics.md)")
    w = workspace(a.workspace)
    print(f"workspace {a.workspace}:", "exists" if w else "not there")


def do_powerbi(a):
    w = workspace(a.workspace) or call("POST", "/v1/workspaces", {"displayName": a.workspace})
    ws = w["id"]
    full = call("GET", f"/v1/workspaces/{ws}")
    who = full.get("workspaceIdentity") or call("POST", f"/v1/workspaces/{ws}/provisionIdentity")
    print("workspace and its identity: ready")
    az("role", "assignment", "create", "--assignee-object-id", who["servicePrincipalId"], "--assignee-principal-type",
       "ServicePrincipal", "--role", READER, "--scope", storage_id(a.account))
    print(f"role: {READER} on the storage account (give it a few minutes the first time)")
    con = connection(a.workspace, a.account, "solar")
    model = publish(ws, "semanticModels", "Solar", parts(HERE / "Solar.SemanticModel", {"STORAGE_ACCOUNT": a.account}))
    # Bind with the path the MODEL reports (".../solar/"), not the connection's (".../solar"): the match is exact, slash included.
    used = call("GET", f"/v1/workspaces/{ws}/items/{model}/connections")["value"][0]["connectionDetails"]
    call("POST", f"/v1/workspaces/{ws}/semanticModels/{model}/bindConnection", {"connectionBinding": {
        "id": con["id"], "connectivityType": "ShareableCloud", "connectionDetails": used}})
    pbir = json.loads((HERE / "Solar.Report/definition.pbir").read_text())
    pbir["datasetReference"] = {"byConnection": {"connectionString": f"semanticmodelid={model}"}}
    publish(ws, "reports", "Solar", parts(HERE / "Solar.Report", {}, {"definition.pbir": json.dumps(pbir)}))
    if refresh(ws, model):
        do_query(a)


def do_fabric(a):
    cap = trial() or sys.exit("No trial capacity. Nothing created; this script doesn't use paid capacity.")
    ws = need_workspace(a.workspace)["id"]
    call("POST", f"/v1/workspaces/{ws}/assignToCapacity", {"capacityId": cap["id"]})
    lake = find(call("GET", f"/v1/workspaces/{ws}/lakehouses")["value"], "lab")
    if not lake:
        call("POST", f"/v1/workspaces/{ws}/lakehouses", {"displayName": "lab"})
        lake = find(call("GET", f"/v1/workspaces/{ws}/lakehouses")["value"], "lab")
    print("lakehouse: lab")
    for c in a.container or ["solar"]:
        con = connection(a.workspace, a.account, c)
        call("POST", f"/v1/workspaces/{ws}/items/{lake['id']}/shortcuts?shortcutConflictPolicy=CreateOrOverwrite", {
            "path": "Tables", "name": c.replace("-", "_"),  # one folder below the container: that is where the table is
            "target": {"adlsGen2": {"location": f"https://{a.account}.dfs.core.windows.net", "subpath": f"/{c}/{c}",
                                    "connectionId": con["id"]}}})
        print(f"shortcut: Tables/{c.replace('-', '_')} -> {c}/{c}")
    model = publish(ws, "semanticModels", "SolarDirectLake", parts(HERE / "SolarDirectLake.SemanticModel",
                                                                  {"WORKSPACE_ID": ws, "LAKEHOUSE_ID": lake["id"]}))
    refresh(ws, model)
    end = call("GET", f"/v1/workspaces/{ws}/lakehouses/{lake['id']}")["properties"].get("sqlEndpointProperties") or {}
    print("SQL endpoint:", end.get("provisioningStatus"), "- run analytics/sql/solar-views.sql there")


def do_query(a):
    ws = need_workspace(a.workspace)["id"]
    dax = {
        "Solar": ["EVALUATE ROW(\"Readings\", [Readings], \"Current kW\", [Current power (kW)], \"Last\", [Last reading (UTC)], \"Status\", [Data status])",
                  "EVALUATE SUMMARIZECOLUMNS('Date'[Date], \"kWh\", [Energy (kWh)], \"Export\", [Export (kWh)]) ORDER BY 'Date'[Date]",
                  "EVALUATE VAR T = ADDCOLUMNS(CALCULATETABLE(VALUES('Time slot'[Slot UTC]), 'Time slot'[Last 24 h]), \"kW\", [Average power (kW)]) RETURN ROW(\"slots in 24 h\", COUNTROWS(T), \"with data\", COUNTROWS(FILTER(T, NOT ISBLANK([kW]))))",
                  "EVALUATE SUMMARIZECOLUMNS('Date'[Date], Hour[Hour], \"avg kW\", [Average power (kW)]) ORDER BY 'Date'[Date], Hour[Hour]"],
        "SolarDirectLake": ["EVALUATE ROW(\"Readings\", [Readings], \"Current kW\", [Current power (kW)], \"Last\", [Last reading (UTC)])"]}
    for m in call("GET", f"/v1/workspaces/{ws}/semanticModels")["value"]:
        for q in dax.get(m["displayName"], []):
            r = call("POST", f"/v1.0/myorg/groups/{ws}/datasets/{m['id']}/executeQueries",
                     {"queries": [{"query": q}], "serializerSettings": {"includeNulls": True}}, PBI)
            print(m["displayName"], json.dumps(r["results"][0]["tables"][0]["rows"], indent=1))


def do_export(a):
    ws = need_workspace(a.workspace)["id"]
    base = f"/v1.0/myorg/groups/{ws}/reports/{find(call('GET', f'/v1/workspaces/{ws}/reports')['value'], 'Solar')['id']}"
    fmt = pathlib.Path(a.out).suffix[1:].upper()
    job = call("POST", base + "/ExportTo", {"format": fmt}, PBI)
    while job["status"] not in ("Succeeded", "Failed"):
        time.sleep(5)
        job = call("GET", f"{base}/exports/{job['id']}", base=PBI)
    if job["status"] == "Failed":
        sys.exit(json.dumps(job.get("error")))
    req = urllib.request.Request(f"{PBI}{base}/exports/{job['id']}/file", headers={"Authorization": "Bearer " + token(PBI)})
    with urllib.request.urlopen(req) as r:
        pathlib.Path(a.out).write_bytes(r.read())
    print("written:", a.out)


def do_down(a):
    w = workspace(a.workspace)
    if w:
        ws = w["id"]
        who = call("GET", f"/v1/workspaces/{ws}").get("workspaceIdentity")
        if who:
            az("role", "assignment", "delete", "--assignee", who["servicePrincipalId"], "--role", READER,
               "--scope", storage_id(a.account))
            call("POST", f"/v1/workspaces/{ws}/deprovisionIdentity")  # before the workspace, or the app registration lingers
        call("DELETE", f"/v1/workspaces/{ws}")
    for c in call("GET", "/v1/connections")["value"]:
        # Publishing the model also leaves an unnamed personal connection to the same path, with no credential in it.
        stray = c["connectivityType"] == "PersonalCloud" and f"//{a.account}." in c["connectionDetails"].get("path", "")
        if stray or (c.get("displayName") or "").startswith(a.workspace + "-"):
            call("DELETE", f"/v1/connections/{c['id']}")
    print("removed: role assignment, identity, workspace with its items, connections. Cancel the trial in the browser.")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("step", choices=["check", "powerbi", "fabric", "query", "export", "down"])
    ap.add_argument("--workspace", default="iot-lab-analytics")
    ap.add_argument("--account", help="storage account that holds the Delta tables")
    ap.add_argument("--container", action="append", help="containers to expose as shortcuts (default: solar)")
    ap.add_argument("--out", default="solar.pdf", help="export: .pdf, or .png if the tenant allows image export")
    ap.add_argument("--yes", action="store_true", help="really create or delete")
    a = ap.parse_args()
    want = os.environ.get("LAB_SUBSCRIPTION_ID") or sys.exit("set LAB_SUBSCRIPTION_ID (lab.env)")
    if az("account", "show", "--query", "id", "-o", "tsv") != want:
        sys.exit("REFUSING: az is not on the lab subscription")
    if a.step in ("powerbi", "fabric", "down"):
        if not a.account:
            sys.exit("--account is required")
        if not a.yes:
            sys.exit(f"'{a.step}' changes things in your tenant. Read docs/enterprise-analytics.md, then add --yes.")
    globals()["do_" + a.step](a)


if __name__ == "__main__":
    main()
