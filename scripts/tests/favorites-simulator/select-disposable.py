#!/usr/bin/env python3
"""Create exactly one *new* simulator from runtime/device compatibility evidence."""
import json
import os
from pathlib import Path
import subprocess
import uuid

root = Path(os.environ["RUNNER_TEMP"])
runtimes = {r["identifier"]: r for r in json.loads((root / "sim-runtimes.json").read_text())["runtimes"]
            if r.get("isAvailable") and ".iOS-" in r["identifier"]}
types = {d["identifier"]: d for d in json.loads((root / "sim-types.json").read_text())["devicetypes"]
         if d["name"].startswith("iPhone")}
by_name = {d["name"]: key for key, d in types.items()}
devices = json.loads((root / "sim-devices.json").read_text())["devices"]

# A device-specific runtime may have the same iOS version as a general one.
# Use only supported-device metadata or an actual available installed pairing.
pairs = {}
for runtime_id, runtime in runtimes.items():
    for supported in runtime.get("supportedDeviceTypes", []) or []:
        device_id = supported.get("identifier") if isinstance(supported, dict) else supported
        if device_id in types:
            pairs[(runtime_id, device_id)] = "runtime supportedDeviceTypes"
    for installed in devices.get(runtime_id, []):
        if not installed.get("isAvailable", False):
            continue
        device_id = installed.get("deviceTypeIdentifier") or by_name.get(installed.get("name"))
        if device_id in types:
            pairs[(runtime_id, device_id)] = "available simulator inventory"

def rank(pair):
    runtime_id, device_id = pair
    name = types[device_id]["name"]
    version = tuple(int(n) for n in runtimes[runtime_id]["version"].split("."))
    return (name == "iPhone 16", name == "iPhone 17", version,
            pairs[pair] == "available simulator inventory")

if not pairs:
    raise SystemExit("No inventory-supported available iPhone/runtime pair")
print("Inventory-supported candidates:", [(types[d]["name"], r, pairs[(r,d)]) for r,d in sorted(pairs,key=rank,reverse=True)], flush=True)
for runtime_id, device_id in sorted(pairs, key=rank, reverse=True):
    name = types[device_id]["name"]
    label = f"SideStore-Favorites-{os.environ['GITHUB_RUN_ID']}-{os.environ['GITHUB_RUN_ATTEMPT']}"
    result = subprocess.run(["xcrun", "simctl", "create", label, device_id, runtime_id],
                            text=True, capture_output=True, timeout=60)
    if result.returncode:
        print(f"Could not create {name} on {runtime_id}: {result.stderr.strip()}", flush=True)
        continue
    udid = str(uuid.UUID(result.stdout.strip())).upper()
    # Always record ownership before subsequent steps can fail; cleanup only this UUID.
    (root / "created-smoke-uuid").write_text(udid + "\n")
    print(f"Created disposable simulator: {name} ({device_id}), {runtimes[runtime_id]['name']} ({runtime_id}), UUID {udid}", flush=True)
    if name != "iPhone 16":
        print("This is not the user's exact iPhone 16 model; use result as compatible-runtime simulator evidence only.", flush=True)
    with open(os.environ["GITHUB_ENV"], "a") as out:
        print("SMOKE_RUNTIME=" + runtime_id, file=out)
        print("SMOKE_TYPE=" + device_id, file=out)
        print("SMOKE_UDID=" + udid, file=out)
    break
else:
    raise SystemExit("All inventory-supported iPhone/runtime pairs failed simulator creation")
