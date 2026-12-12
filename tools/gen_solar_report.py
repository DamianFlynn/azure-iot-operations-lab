#!/usr/bin/env python3
"""Writes analytics/powerbi/Solar.Report (PBIR) from the layout below. Run it again after changing the layout.

  python3 tools/gen_solar_report.py

One page, the dashboard of the older delivery with its faults fixed: current power, the day's energy, data status,
a 24-hour chart, an hour-by-day heatmap and a device health table.
"""
import json
import pathlib
import shutil

ROOT = pathlib.Path(__file__).resolve().parent.parent / "analytics/powerbi/Solar.Report"
S = "https://developer.microsoft.com/json-schemas/fabric/item/report/"
PAGE = "solaroverview0000001"


def field(kind, entity, prop):
    return {kind: {"Expression": {"SourceRef": {"Entity": entity}}, "Property": prop}}


def proj(kind, entity, prop):
    return {"field": field(kind, entity, prop), "queryRef": f"{entity}.{prop}", "nativeQueryRef": prop}


def m(name):
    return proj("Measure", "Solar", name)


def c(name, entity="Solar"):
    return proj("Column", entity, name)


def lit(v):
    return {"expr": {"Literal": {"Value": v}}}


def heat():
    """Background colour of the matrix cells: pale at 0 kW, orange at the maximum, none where there is no data."""
    return [{
        "properties": {"backColor": {"solid": {"color": {"expr": {"FillRule": {
            "Input": field("Measure", "Solar", "Average power (kW)"),
            "FillRule": {"linearGradient2": {
                "min": {"color": {"Literal": {"Value": "'#FDEBDD'"}}},
                "max": {"color": {"Literal": {"Value": "'#E8701A'"}}},
                "nullColoringStrategy": {"strategy": {"Literal": {"Value": "'noColor'"}}}}}}}}}}},
        "selector": {"data": [{"dataViewWildcard": {"matchingOption": 1}}],
                     "metadata": "Solar.Average power (kW)"},
    }]


def flag(name, value):
    return [{"properties": {name: lit(value)}}]


CARD = {"labels": [{"properties": {"fontSize": lit("28D")}}]}
MATRIX = {"values": heat(), "subTotals": [{"properties": {"rowSubtotals": lit("false"), "columnSubtotals": lit("false")}}]}
# The time axis joins its points across empty slots, so each unbroken stretch is a series of its own. The theme
# gives every series the same colour: a default colour on the visual is ignored once it has a series.
LINE = {"categoryAxis": flag("showAxisTitle", "false"), "valueAxis": flag("showAxisTitle", "false"), "legend": flag("show", "false")}
LAST_24H = {"filters": [{
    "name": "last24hours", "type": "Categorical", "howCreated": "User", "field": field("Column", "Time slot", "Last 24 h"),
    "filter": {"Version": 2, "From": [{"Name": "t", "Entity": "Time slot", "Type": 0}], "Where": [{"Condition": {"In": {
        "Expressions": [{"Column": {"Expression": {"SourceRef": {"Source": "t"}}, "Property": "Last 24 h"}}],
        "Values": [[{"Literal": {"Value": "true"}}]]}}}]}}]}

#  name, type, (x, y, w, h), title, query roles, objects, roles that also show items with no data, filters
VISUALS = [
    ("cardcurrentpower0001", "card", (20, 15, 300, 110), "Current power (kW)", {"Values": [m("Current power (kW)")]}, CARD, (), None),
    ("cardenergyday0000001", "card", (340, 15, 300, 110), "Energy, latest day (kWh)", {"Values": [m("Energy, latest day (kWh)")]}, CARD, (), None),
    ("cardexport0000000001", "card", (660, 15, 280, 110), "Export in the selected period (kWh)", {"Values": [m("Export (kWh)")]}, CARD, (), None),
    ("cardstatus0000000001", "card", (960, 15, 300, 110), "Data status", {"Values": [m("Data status")]}, CARD, (), None),
    ("line24hours000000001", "lineChart", (20, 135, 1240, 255), "Power, last 24 hours (average kW per 15 minutes, UTC; a gap means no data)",
     {"Category": [c("Slot UTC", "Time slot")], "Series": [c("Stretch", "Time slot")],
      "Y": [m("Average power (kW)")]}, LINE, (), LAST_24H),
    ("heatmaphourday000001", "pivotTable", (20, 400, 1240, 180), "Average power by hour (kW, UTC; an empty cell means no data)",
     {"Rows": [c("Date", "Date")], "Columns": [c("Hour", "Hour")], "Values": [m("Average power (kW)")]}, MATRIX, ("Columns",), None),
    ("tablehealth000000001", "tableEx", (20, 590, 1240, 115), "Device health",
     {"Values": [c("Inverter"), m("Last reading (UTC)"), m("Minutes since last reading"), m("Readings"), c("Source"),
                 c("Device type code"), c("Protocol version")]}, {"total": flag("totals", "false")}, (), None),
]


def write(path, obj):
    p = ROOT / path
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(obj, indent=2) + "\n")


def main():
    shutil.rmtree(ROOT / "definition", ignore_errors=True)
    write("definition.pbir", {"$schema": S + "definitionProperties/2.0.0/schema.json", "version": "4.0",
                              "datasetReference": {"byPath": {"path": "../Solar.SemanticModel"}}})
    write("definition/version.json", {"$schema": S + "definition/versionMetadata/1.0.0/schema.json", "version": "2.0.0"})
    write("definition/report.json", {
        "$schema": S + "definition/report/3.1.0/schema.json",
        "themeCollection": {"baseTheme": {"name": "CY25SU12", "type": "SharedResources", "reportVersionAtImport": {
            "visual": "2.5.0", "report": "3.1.0", "page": "2.3.0"}}, "customTheme": {"name": "SolarTheme.json",
            "type": "RegisteredResources", "reportVersionAtImport": {"visual": "2.5.0", "report": "3.1.0", "page": "2.3.0"}}},
        "resourcePackages": [{"name": "SharedResources", "type": "SharedResources", "items": [
            {"name": "CY25SU12", "path": "BaseThemes/CY25SU12.json", "type": "BaseTheme"}]},
            {"name": "RegisteredResources", "type": "RegisteredResources", "items": [
                {"name": "SolarTheme.json", "path": "SolarTheme.json", "type": "CustomTheme"}]}],
        "settings": {"useStylableVisualContainerHeader": True, "useEnhancedTooltips": True}})
    write("StaticResources/RegisteredResources/SolarTheme.json", {"name": "Solar", "dataColors": ["#E8701A"] * 12})
    write("definition/pages/pages.json", {"$schema": S + "definition/pagesMetadata/1.0.0/schema.json",
                                          "pageOrder": [PAGE], "activePageName": PAGE})
    write(f"definition/pages/{PAGE}/page.json", {"$schema": S + "definition/page/2.0.0/schema.json", "name": PAGE,
                                                 "displayName": "Solar overview", "displayOption": "FitToPage",
                                                 "height": 720, "width": 1280})
    for i, (name, vtype, (x, y, w, h), title, roles, objects, show_all, filters) in enumerate(VISUALS):
        state = {r: {"projections": ps, **({"showAll": True} if r in show_all else {})} for r, ps in roles.items()}
        visual = {"visualType": vtype, "query": {"queryState": state}, "drillFilterOtherVisuals": True,
                  "visualContainerObjects": {"title": [{"properties": {"show": lit("true"), "text": lit(f"'{title}'")}}]}}
        if vtype == "lineChart":
            visual["query"]["sortDefinition"] = {"sort": [{"field": roles["Category"][0]["field"], "direction": "Ascending"}]}
        if objects:
            visual["objects"] = objects
        out = {"$schema": S + "definition/visualContainer/2.0.0/schema.json", "name": name,
               "position": {"x": x, "y": y, "z": i * 1000, "height": h, "width": w, "tabOrder": i * 1000}, "visual": visual}
        if filters:
            out["filterConfig"] = filters
        write(f"definition/pages/{PAGE}/visuals/{name}/visual.json", out)


if __name__ == "__main__":
    main()
