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
    """Background colour of the matrix cells: white at the minimum, orange at the maximum."""
    return [{
        "properties": {"backColor": {"solid": {"color": {"expr": {"FillRule": {
            "Input": field("Measure", "Solar", "Average power (kW)"),
            "FillRule": {"linearGradient2": {
                "min": {"color": {"Literal": {"Value": "'#FFFFFF'"}}},
                "max": {"color": {"Literal": {"Value": "'#E8701A'"}}},
                "nullColoringStrategy": {"strategy": {"Literal": {"Value": "'asZero'"}}}}}}}}}}},
        "selector": {"data": [{"dataViewWildcard": {"matchingOption": 1}}],
                     "metadata": "Solar.Average power (kW)"},
    }]


#  name, type, (x, y, w, h), title, query roles, objects, sort
VISUALS = [
    ("cardcurrentpower0001", "card", (20, 20, 300, 130), "Current power (kW)", {"Values": [m("Current power (kW)")]}, None, None),
    ("cardenergyday0000001", "card", (340, 20, 300, 130), "Energy, latest day (kWh)", {"Values": [m("Energy, latest day (kWh)")]}, None, None),
    ("cardexport0000000001", "card", (660, 20, 280, 130), "Export in the selected period (kWh)", {"Values": [m("Export (kWh)")]}, None, None),
    ("cardstatus0000000001", "card", (960, 20, 300, 130), "Data status", {"Values": [m("Data status")]}, None, None),
    ("line24hours000000001", "lineChart", (20, 165, 1240, 255), "Power, last 24 hours (kW, UTC)",
     {"Category": [c("Timestamp UTC")], "Y": [m("Power, last 24 h (kW)")]}, None, ("Column", "Timestamp UTC", "Ascending")),
    ("heatmaphourday000001", "pivotTable", (20, 435, 700, 265), "Average power by hour (kW, UTC)",
     {"Rows": [c("Date", "Date")], "Columns": [c("Hour")], "Values": [m("Average power (kW)")]}, {"values": heat()}, None),
    ("tablehealth000000001", "tableEx", (740, 435, 520, 265), "Device health",
     {"Values": [c("Inverter"), c("Source"), c("Device type code"), c("Protocol version"), m("Readings"),
                 m("Last reading (UTC)"), m("Minutes since last reading")]}, None, None),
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
            "visual": "2.5.0", "report": "3.1.0", "page": "2.3.0"}}},
        "resourcePackages": [{"name": "SharedResources", "type": "SharedResources", "items": [
            {"name": "CY25SU12", "path": "BaseThemes/CY25SU12.json", "type": "BaseTheme"}]}],
        "settings": {"useStylableVisualContainerHeader": True, "useEnhancedTooltips": True}})
    write("definition/pages/pages.json", {"$schema": S + "definition/pagesMetadata/1.0.0/schema.json",
                                          "pageOrder": [PAGE], "activePageName": PAGE})
    write(f"definition/pages/{PAGE}/page.json", {"$schema": S + "definition/page/2.0.0/schema.json", "name": PAGE,
                                                 "displayName": "Solar overview", "displayOption": "FitToPage",
                                                 "height": 720, "width": 1280})
    for i, (name, vtype, (x, y, w, h), title, roles, objects, sort) in enumerate(VISUALS):
        query = {"queryState": {r: {"projections": ps} for r, ps in roles.items()}}
        if sort:
            query["sortDefinition"] = {"sort": [{"field": field(sort[0], "Solar", sort[1]), "direction": sort[2]}]}
        visual = {"visualType": vtype, "query": query, "drillFilterOtherVisuals": True,
                  "visualContainerObjects": {"title": [{"properties": {"show": lit("true"), "text": lit(f"'{title}'")}}]}}
        if objects:
            visual["objects"] = objects
        write(f"definition/pages/{PAGE}/visuals/{name}/visual.json", {
            "$schema": S + "definition/visualContainer/2.0.0/schema.json", "name": name,
            "position": {"x": x, "y": y, "z": i * 1000, "height": h, "width": w, "tabOrder": i * 1000},
            "visual": visual})


if __name__ == "__main__":
    main()
