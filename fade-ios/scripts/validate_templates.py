#!/usr/bin/env python3
"""Validates every bundled cut template against templates.schema.json and
checks the cross-file rules (unique step ids, known cue ids, min_passes <= passes)."""
import glob, json, os, sys
import jsonschema

root = os.path.join(os.path.dirname(__file__), "..", "Fade", "Resources")
schema = json.load(open(os.path.join(root, "templates.schema.json")))
cues = {c["id"] for c in json.load(open(os.path.join(root, "cues.json")))["cues"]}
errors = 0
files = sorted(glob.glob(os.path.join(root, "Templates", "*.json")))
for f in files:
    t = json.load(open(f))
    try:
        jsonschema.validate(t, schema)
    except jsonschema.ValidationError as e:
        print(f"{f}: {e.message}"); errors += 1; continue
    ids = [s["id"] for s in t["steps"]]
    if len(ids) != len(set(ids)):
        print(f"{f}: duplicate step ids"); errors += 1
    for s in t["steps"]:
        for c in s["cues"]:
            if c not in cues:
                print(f"{f}: step {s['id']} unknown cue {c}"); errors += 1
        if s["done"]["min_passes"] > s["passes"]:
            print(f"{f}: step {s['id']} min_passes > passes"); errors += 1
print(f"{len(files)} templates checked, {errors} errors")
sys.exit(1 if errors or len(files) != 5 else 0)
