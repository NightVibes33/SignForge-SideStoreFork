#!/usr/bin/env python3
import io
import plistlib
import struct
import unittest
import warnings
import zipfile

from check_nightly_payload import BUNDLE_ID, HOST, WIDGET, BACKUP, verify

SHA = "0123456789abcdef0123456789abcdef01234567"
VER = "0.7.0-20261225.37+" + SHA[:8]

def zipped(members):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for path, content in members:
            archive.writestr(path, content)
    data.seek(0)
    return data

def macho_fixture(cpu=0x0100000c, filetype=2, platform=2):
    command = struct.pack("<6I", 0x32, 24, platform, 0, 0, 0)
    return struct.pack("<8I", 0xfeedfacf, cpu, 0, filetype, 1, len(command), 0, 0) + command

def components(prefix, ident, executable, kind):
    info = {"CFBundleIdentifier": ident, "CFBundlePackageType": kind,
            "CFBundleExecutable": executable, "CFBundleVersion": "0700",
            "CFBundleShortVersionString": VER, "CFBundleSupportedPlatforms": ["iPhoneOS"]}
    if kind == "XPC!":
        info["NSExtension"] = {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}
    return [(prefix + "Info.plist", plistlib.dumps(info)), (prefix + executable, macho_fixture())]

class PayloadChecks(unittest.TestCase):
    def setUp(self):
        self.backup = components(BACKUP, BUNDLE_ID + ".SideBackup", "SideBackup", "APPL")
        self.main = components(HOST, BUNDLE_ID, "SideStore", "APPL")
        self.widget = components(WIDGET, BUNDLE_ID + ".AltWidget", "AltWidgetExtension", "XPC!")

    def archive(self, members=None, backup=None):
        if members is None:
            members = self.main + self.widget
        if backup is None:
            backup = zipped(self.backup).getvalue()
        return zipped(members + [(HOST + "SideBackup.ipa", backup)])

    def test_valid_fixture(self):
        self.assertEqual(verify(self.archive(), SHA, 37), VER)

    def test_wrong_source_or_run(self):
        for commit, run in [(SHA, 38), ("a" * 40, 37)]:
            with self.subTest(commit=commit, run=run), self.assertRaises(ValueError):
                verify(self.archive(), commit, run)

    def test_missing_widget(self):
        with self.assertRaises(KeyError):
            verify(self.archive(members=self.main), SHA, 37)

    def test_wrong_widget_version(self):
        name, data = self.widget[0]
        p = plistlib.loads(data); p["CFBundleVersion"] = "old"
        with self.assertRaises(ValueError):
            verify(self.archive(members=self.main + [(name, plistlib.dumps(p)), self.widget[1]]), SHA, 37)

    def test_wrong_platform_and_executable(self):
        for field, value in [("CFBundleSupportedPlatforms", ["iPhoneSimulator"]), ("CFBundleExecutable", "Stale")]:
            name, data = self.main[0]
            p = plistlib.loads(data); p[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                verify(self.archive(members=[(name, plistlib.dumps(p)), self.main[1]] + self.widget), SHA, 37)

    def test_corrupt_or_incomplete_nested_backup(self):
        for data, error in [(b"not a zip", zipfile.BadZipFile),
                            (zipped(self.backup[:-1]).getvalue(), KeyError)]:
            with self.subTest(error=error), self.assertRaises(error):
                verify(self.archive(backup=data), SHA, 37)

    def test_reject_wrong_binary_despite_correct_plist(self):
        for blob in [b"text fixture", macho_fixture(cpu=0x01000007),
                     macho_fixture(filetype=6), macho_fixture(platform=7),
                     macho_fixture(platform=1), macho_fixture()[:-1],
                     macho_fixture()[:36] + struct.pack("<I", 1) + macho_fixture()[40:]]:
            with self.subTest(blob=blob), self.assertRaises(ValueError):
                verify(self.archive(members=[self.main[0], (self.main[1][0], blob)] + self.widget), SHA, 37)

    def test_nested_device_check(self):
        for which in ["widget", "backup"]:
            with self.subTest(which=which), self.assertRaises(ValueError):
                if which == "backup":
                    verify(self.archive(backup=zipped([self.backup[0], (self.backup[1][0], macho_fixture(platform=7))]).getvalue()), SHA, 37)
                else:
                    verify(self.archive(members=self.main + [self.widget[0], (self.widget[1][0], b"x" * 128)]), SHA, 37)

    def test_universal_arm64_slice(self):
        arm = macho_fixture()
        fat = struct.pack(">7I", 0xcafebabe, 1, 0x0100000c, 0, 32, len(arm), 2) + bytes(4) + arm
        self.assertEqual(verify(self.archive(members=self.main + [self.widget[0], (self.widget[1][0], fat)]), SHA, 37), VER)
        with self.assertRaises(ValueError):
            verify(self.archive(members=self.main + [self.widget[0], (self.widget[1][0], fat[:-1])]), SHA, 37)

    def test_missing_build_or_malformed_platform(self):
        for field in ("CFBundleVersion", "CFBundleSupportedPlatforms"):
            members = []
            for path, data in self.main + self.widget:
                if path.endswith("Info.plist"):
                    obj = plistlib.loads(data)
                    if field == "CFBundleVersion": del obj[field]
                    else: obj[field] = "NotiPhoneOS"
                    data = plistlib.dumps(obj)
                members.append((path, data))
            with self.subTest(field=field), self.assertRaises(ValueError):
                verify(self.archive(members=members), SHA, 37)

    def test_duplicate_member(self):
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            artifact = self.archive(members=self.main + self.widget + [self.main[-1]])
        with self.assertRaises(ValueError):
            verify(artifact, SHA, 37)

if __name__ == "__main__":
    unittest.main()
