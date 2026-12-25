#!/usr/bin/env python3
"""Read-only structural checks on the actual unsigned SideStore nightly IPA.

Does not install, sign, launch, or assess on-device behavior.
"""
import argparse
import io
import plistlib
import re
import struct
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


def device_executable(z, path):
    """Read only the architecture and platform load commands; not a launch/signature test."""
    total = z.getinfo(path).file_size
    with z.open(path) as f:
        def at(offset, length):
            require(0 <= offset <= total and 0 <= length <= total - offset,
                    path + ": executable data outside member")
            f.seek(offset)
            data = f.read(length)
            require(len(data) == length, path + ": truncated executable")
            return data

        magic = at(0, 4)
        slices = [(0, total)]
        if magic in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
            wide = magic[-1] == 0xbf
            count, = struct.unpack(">I", at(4, 4))
            require(0 < count <= 64, path + ": invalid universal slice count")
            entry_size = 32 if wide else 20
            table = at(8, entry_size * count)
            slices = []
            for i in range(count):
                row = table[i * entry_size:(i + 1) * entry_size]
                cpu, _, off, size = struct.unpack_from(">IIQQ" if wide else ">IIII", row)
                require(off >= 8 + len(table) and 0 < size <= total - off, path + ": invalid universal slice")
                if cpu == 0x0100000c:  # CPU_TYPE_ARM64
                    slices.append((off, size))
            require(slices, path + ": no arm64 slice")
        for offset, size in slices:
            require(size >= 32, path + ": truncated Mach-O header")
            hdr = struct.unpack("<8I", at(offset, 32))
            require(hdr[0] == 0xfeedfacf and hdr[1] == 0x0100000c and hdr[3] == 2,
                    path + ": expected arm64 MH_EXECUTE")
            ncmds, nbytes = hdr[4:6]
            require(0 < ncmds <= nbytes // 8 and nbytes <= min(size - 32, 8 << 20),
                    path + ": invalid Mach-O command table")
            cmds = at(offset + 32, nbytes)
            pos, platforms = 0, []
            for _ in range(ncmds):
                require(pos + 8 <= nbytes, path + ": truncated load command")
                cmd, length = struct.unpack_from("<II", cmds, pos)
                require(length >= 8 and length % 8 == 0 and length <= nbytes - pos,
                        path + ": invalid load command length")
                if cmd == 0x32:  # LC_BUILD_VERSION
                    require(length >= 24, path + ": short build version")
                    platforms.append(struct.unpack_from("<I", cmds, pos + 8)[0])
                elif cmd in (0x24, 0x25, 0x2f, 0x30):  # legacy LC_VERSION_MIN_*
                    require(length >= 16, path + ": short minimum version")
                    platforms.append(2 if cmd == 0x25 else -1)
                pos += length
            require(pos == nbytes and platforms == [2], path + ": expected an iOS device platform")

def bundle(z, prefix, identity, executable, package_type):
    meta = plistlib.loads(z.read(prefix + "Info.plist"))
    require(meta.get("CFBundleIdentifier") == identity, prefix + ": wrong bundle ID")
    require(meta.get("CFBundlePackageType") == package_type, prefix + ": wrong package type")
    require(meta.get("CFBundleExecutable") == executable, prefix + ": wrong declared executable")
    device_executable(z, prefix + executable)
    require(isinstance(meta.get("CFBundleVersion"), str) and meta["CFBundleVersion"].strip(),
            prefix + ": missing build version")
    require(isinstance(meta.get("CFBundleSupportedPlatforms"), list) and "iPhoneOS" in meta["CFBundleSupportedPlatforms"], prefix + ": not an iPhoneOS bundle")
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
