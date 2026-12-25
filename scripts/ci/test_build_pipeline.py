#!/usr/bin/env python3
"""Test CI failure propagation without running Xcode, touching signing, or publishing."""
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile
import unittest
from unittest.mock import patch

import workflow


class BuildPipelineTests(unittest.TestCase):
    def test_pipeline_surfaces_failed_producer(self):
        with self.assertRaises(subprocess.CalledProcessError) as caught:
            workflow.run_pipeline("exit 29 | cat")
        self.assertEqual(caught.exception.returncode, 29)

    def test_pipeline_accepts_success(self):
        workflow.run_pipeline("true | cat")

    def test_build_and_test_stages_do_not_mask_failures(self):
        with patch.object(workflow, "run") as ordinary, patch.object(workflow, "run_pipeline") as piped, \
             patch.object(workflow, "is_sim_booted", return_value=True):
            workflow.build()
            workflow.tests_build()
            workflow.tests_run("fixture")
        commands = [call.args[0] for call in piped.call_args_list]
        for producer in ["make -B build ", "make fakesign ", "make ipa ", "make -B build-tests ", "make run-tests "]:
            self.assertTrue(any(producer in cmd and "|" in cmd for cmd in commands), producer)
        self.assertFalse(any("|" in call.args[0] for call in ordinary.call_args_list))

    def _package(self, fail=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "SideStore.xcarchive/Products/Applications/SideStore.app"
            app.mkdir(parents=True)
            (app / "SideStore").write_bytes(b"synthetic payload, not an iOS executable")
            # Existing user/build directories must be left alone.
            stale = root / "Payload/Old.app"
            stale.mkdir(parents=True)
            unrelated = root / "Payload-local-notes"
            unrelated.mkdir()
            out = root / "SideStore.ipa"
            out.write_bytes(b"previous archive")
            env = os.environ.copy()
            if fail:
                bindir = root / "bin"
                bindir.mkdir()
                fakezip = bindir / "zip"
                marker = root / "zip-invoked"
                fakezip.write_text('#!/bin/sh\n: > "$ZIP_MARKER"\nexit 23\n')
                env["ZIP_MARKER"] = str(marker)
                fakezip.chmod(0o755)
                env["PATH"] = str(bindir) + os.pathsep + env["PATH"]
            proc = subprocess.run(["make", "-f", str(workflow.ROOT / "Makefile"), "ipa"],
                                  cwd=root, env=env, capture_output=True, text=True, timeout=60)
            self.assertTrue(stale.exists() and unrelated.exists())
            if fail:
                self.assertTrue(marker.is_file(), "make never reached the failing zip command")
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(out.read_bytes(), b"previous archive")
            else:
                self.assertEqual(proc.returncode, 0, proc.stderr)
                with zipfile.ZipFile(out) as archive:
                    self.assertEqual(archive.read("Payload/SideStore.app/SideStore"),
                                     (app / "SideStore").read_bytes())
                    self.assertFalse(any("Old.app" in entry for entry in archive.namelist()))

    def test_packaging_uses_an_isolated_payload(self):
        self._package()

    def test_failed_zip_preserves_previous_archive(self):
        self._package(fail=True)


if __name__ == "__main__":
    unittest.main()
