#!/usr/bin/env python3
import io
import plistlib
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

def components(prefix, ident, executable, kind):
    info = {"CFBundleIdentifier": ident, "CFBundlePackageType": kind,
            "CFBundleExecutable": executable, "CFBundleVersion": "0700",
            "CFBundleShortVersionString": VER, "CFBundleSupportedPlatforms": ["iPhoneOS"]}
    if kind == "XPC!":
        info["NSExtension"] = {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}
    return [(prefix + "Info.plist", plistlib.dumps(info)), (prefix + executable, b"fixture executable")]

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

    def test_duplicate_member(self):
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            artifact = self.archive(members=self.main + self.widget + [self.main[-1]])
        with self.assertRaises(ValueError):
            verify(artifact, SHA, 37)

if __name__ == "__main__":
    unittest.main()
