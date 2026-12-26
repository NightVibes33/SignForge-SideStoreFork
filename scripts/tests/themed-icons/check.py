"""Validate new alternate app icons at source and, optionally, in the produced IPA.

This checks catalog registration and payload metadata. It does not test the OS
confirmation dialog or home screen appearance on a physical device.
"""
from pathlib import Path, PurePosixPath
import argparse
import json
import plistlib
import shutil
import struct
import subprocess
import tempfile
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[3]
THEMED = [
    ("Toxic", "Toxic"),
    ("CarbonChrome", "Carbon Chrome"),
    ("Gold", "Gold"),
    ("Galaxy", "Galaxy"),
    ("Lava", "Lava"),
    ("Space", "Space"),
    ("Neon", "Neon"),
    ("Ice", "Ice"),
    ("Ruby", "Ruby"),
    ("Iridescent", "Iridescent"),
    ("Thunderstorm", "Thunderstorm"),
    ("OceanAbyss", "Ocean Abyss"),
    ("ObsidianEclipse", "Obsidian Eclipse"),
    ("CyberCircuit", "Cyber Circuit"),
    ("RoseQuartz", "Rose Quartz"),
    ("Amethyst", "Amethyst"),
    ("Sandstone", "Sandstone"),
    ("Aurora", "Aurora"),
    ("LiquidMercury", "Liquid Mercury"),
    ("Sakura", "Sakura"),
]
ORIGINAL = ["Blue", "Dark", "Honeydew", "Pride", "Sandy", "Sky", "Snow",
            "Starburst", "Storm", "Vista", "Winter"]


def record(slug, display=None):
    return {"name": display or slug, "imageName": slug, "iconName": slug + "Icon"}


def verify_png(path):
    blob = path.read_bytes()
    assert blob[:8] == b"\x89PNG\r\n\x1a\n", path
    position = 8
    chunks, dimensions, ended = [], None, False
    while position + 12 <= len(blob):
        count = struct.unpack_from(">I", blob, position)[0]
        kind = blob[position + 4:position + 8]
        last = position + 8 + count
        assert last + 4 <= len(blob), f"truncated PNG: {path}"
        content = blob[position + 8:last]
        expected_crc = struct.unpack_from(">I", blob, last)[0]
        assert zlib.crc32(kind + content) == expected_crc, f"bad CRC: {path}"
        position = last + 4
        if kind == b"IHDR":
            assert dimensions is None and len(content) == 13
            dimensions = struct.unpack(">IIBBBBB", content)
        elif kind == b"IDAT":
            chunks.append(content)
        elif kind == b"tRNS":
            raise AssertionError(f"transparency in app icon: {path}")
        elif kind == b"IEND":
            ended = True
            assert count == 0 and position == len(blob)
            break
    # Apple app-icon source: full square, truecolor, 8-bit RGB, no alpha.
    assert dimensions == (1024, 1024, 8, 2, 0, 0, 0), (path, dimensions)
    assert ended and chunks, f"incomplete PNG: {path}"
    decoded = zlib.decompress(b"".join(chunks))
    stride = 1 + 1024 * 3
    assert len(decoded) == stride * 1024 and max(decoded[::stride]) <= 4, path
    return blob


def verify_source():
    resource = ROOT / "AltStore/Resources"
    plist = plistlib.loads((resource / "AltIcons.plist").read_bytes())
    assert list(plist) == ["classic", "modern", "themed"]
    assert plist["classic"] == [{"name": "Original", "imageName": "App", "iconName": "AppIcon"}]
    assert plist["modern"] == [record(slug) for slug in ORIGINAL]
    assert len(THEMED) == 20 and len({slug for slug, _ in THEMED}) == 20
    assert plist["themed"] == [record(slug, label) for slug, label in THEMED]
    icons = resource / "Icons.xcassets"
    assert (icons / "AppIcon.appiconset/Contents.json").is_file()
    assert (icons / "Classic/App.imageset/Contents.json").is_file()
    for slug in ORIGINAL:
        assert (icons / "Modern" / f"{slug}.imageset/Contents.json").is_file()
        assert (icons / "Modern" / f"{slug}Icon.appiconset/Contents.json").is_file()

    themed = icons / "Themed"
    assert json.loads((themed / "Contents.json").read_text())["info"]["version"] == 1
    seen = set()
    for slug, _ in THEMED:
        preview = themed / f"{slug}.imageset"
        alternate = themed / f"{slug}Icon.appiconset"
        filename = slug + ".png"
        p = json.loads((preview / "Contents.json").read_text())
        a = json.loads((alternate / "Contents.json").read_text())
        assert p["images"] == [{"filename": filename, "idiom": "universal"}]
        assert a["images"] == [{"filename": filename, "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
        image = verify_png(alternate / filename)
        assert (preview / filename).read_bytes() == image, f"preview differs from selected artwork: {slug}"
        assert image not in seen, f"duplicated artwork: {slug}"
        seen.add(image)
    project = (ROOT / "AltStore.xcodeproj/project.pbxproj").read_text()
    assert "ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;" in project
    assert "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS = YES;" in project
    controller = (ROOT / "AltStore/Settings/AltAppIconsViewController.swift").read_text()
    assert "case themed" in controller and 'case .themed: return NSLocalizedString("Themed"' in controller
    assert "self.populatedSections[indexPath.section]" in controller
    assert "self.populatedSections.compactMap" in controller
    print(f"PASS: all {len(THEMED)} unique, opaque 1024x1024 PNGs; preview bytes match alternate icons; old choices retained.")
    return plist


def verify_ipa(ipa_path, source_plist):
    with zipfile.ZipFile(ipa_path) as ipa:
        manifests = []
        for name in ipa.namelist():
            parts = PurePosixPath(name).parts
            if len(parts) == 3 and parts[0] == "Payload" and parts[1].endswith(".app") and parts[2] == "Info.plist":
                manifests.append(name)
        assert len(manifests) == 1, manifests
        manifest = manifests[0]
        app = manifest.rsplit("/", 1)[0]
        info = plistlib.loads(ipa.read(manifest))
        assert plistlib.loads(ipa.read(app + "/AltIcons.plist")) == source_plist
        expected = {icon["iconName"] for group in ("modern", "themed") for icon in source_plist[group]}
        for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
            if key not in info and key.endswith("~ipad"):
                continue
            icons = info[key]
            primary = icons["CFBundlePrimaryIcon"]
            primary_names = [primary.get("CFBundleIconName", "")] + primary.get("CFBundleIconFiles", [])
            assert any(name.startswith("AppIcon") for name in primary_names), primary_names
            alternates = icons["CFBundleAlternateIcons"]
            assert expected <= set(alternates), f"{key} missing registered alternates: {expected - set(alternates)}"
            for name in expected:
                entry = alternates[name]
                assert entry.get("CFBundleIconName") or entry.get("CFBundleIconFiles"), (key, name, entry)
        assets = ipa.read(app + "/Assets.car")
        assert assets, "empty compiled asset catalog"
        print(f"PASS: installed app manifest registers original primary and {len(expected)} alternatives; menu plist exactly matches source.")
        tool = shutil.which("assetutil")
        if tool:
            with tempfile.TemporaryDirectory() as temp:
                car = Path(temp) / "Assets.car"
                car.write_bytes(assets)
                catalog = json.loads(subprocess.check_output([tool, "--info", str(car)], timeout=60))
                names = {x.get("Name") for x in catalog if isinstance(x, dict)}
                missing = {slug for slug, _ in THEMED} - names
                assert not missing, f"compiled catalog is missing themed preview renditions: {missing}"
                print(f"PASS: all {len(THEMED)} themed preview images are packaged as named asset catalog renditions.")
        else:
            print("NOTE: assetutil unavailable; preview metadata validated at source, not introspected in Assets.car.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ipa", type=Path)
    args = parser.parse_args()
    source = verify_source()
    if args.ipa:
        verify_ipa(args.ipa, source)
