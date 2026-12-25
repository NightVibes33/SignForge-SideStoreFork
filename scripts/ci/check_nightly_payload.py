#!/usr/bin/env python3
"""Read-only structural checks on the actual unsigned SideStore nightly IPA.

Does not install, sign, launch, or assess on-device behavior.
"""
import argparse
import io
import plistlib
import re
from pathlib import Path
from zipfile import ZipFile

HOST = "Payload/SideStore.app/"
WIDGET = HOST + "PlugIns/AltWidgetExtension.appex/"
BACKUP = "Payload/SideBackup.app/"
BUNDLE_ID = "com.SideStore.SideStore"

def require(ok, why):
    if not ok:
        raise ValueError(why)

def inspect_archive(z, label):
    files = [entry.filename for entry in z.infolist()]
    require(len(files) == len(set(files)), label + ": duplicate archive member")
    require(z.testzip() is None, label + ": damaged member")

def bundle(z, prefix, identity, executable, package_type):
    meta = plistlib.loads(z.read(prefix + "Info.plist"))
    require(meta.get("CFBundleIdentifier") == identity, prefix + ": wrong bundle ID")
    require(meta.get("CFBundlePackageType") == package_type, prefix + ": wrong package type")
    require(meta.get("CFBundleExecutable") == executable, prefix + ": wrong declared executable")
    require(z.getinfo(prefix + executable).file_size > 0, prefix + ": empty executable")
    require("iPhoneOS" in meta.get("CFBundleSupportedPlatforms", []), prefix + ": not an iPhoneOS bundle")
    return meta

def verify(path, expected_commit, run_number):
    require(isinstance(expected_commit, str) and re.fullmatch(r"[0-9a-f]{40}", expected_commit),
            "Pass the producing checkout's full commit SHA")
    require(isinstance(run_number, int) and run_number > 0, "Pass the producing nightly's run number")
    with ZipFile(path) as z:
        inspect_archive(z, "SideStore")
        app = bundle(z, HOST, BUNDLE_ID, "SideStore", "APPL")
        version = app.get("CFBundleShortVersionString", "")
        # Mirrors workflow.compute_normalized_version and permits git's variable short SHA length.
        match = re.fullmatch(r"0\.7\.0-[0-9]{8}\.([1-9][0-9]*)\+([0-9a-f]{7,40})", version)
        require(match and int(match[1]) == run_number and expected_commit.startswith(match[2]),
                "Nightly version does not identify the expected run number and source commit")
        widget = bundle(z, WIDGET, BUNDLE_ID + ".AltWidget", "AltWidgetExtension", "XPC!")
        require(widget.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension",
                "Wrong extension point on widget")
        require(widget.get("CFBundleShortVersionString") == version and
                widget.get("CFBundleVersion") == app.get("CFBundleVersion"),
                "Widget build or marketing version differs from the host")
        with ZipFile(io.BytesIO(z.read(HOST + "SideBackup.ipa"))) as backup:
            inspect_archive(backup, "SideBackup")
            bundle(backup, BACKUP, BUNDLE_ID + ".SideBackup", "SideBackup", "APPL")
    return version

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--run-number", required=True, type=int)
    args = parser.parse_args()
    print("PASS: host, widget, nested SideBackup and producing build:", verify(args.ipa, args.commit, args.run_number))
