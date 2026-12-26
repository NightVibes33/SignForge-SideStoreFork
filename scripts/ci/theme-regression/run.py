#!/usr/bin/env python3
"""Compile and execute the real Foundation theme model, not a duplicate implementation."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[3]
model = root / "Shared/Theme/ThemeConfiguration.swift"
tests = root / "scripts/ci/theme-regression/main.swift"
with TemporaryDirectory(prefix="theme-regression-") as work:
    executable = Path(work) / "theme-cross-regression"
    subprocess.run(["swiftc", "-swift-version", "5", str(model), str(tests), "-o", str(executable)],
                   cwd=root, check=True, timeout=120)
    subprocess.run([str(executable)], cwd=root, check=True, timeout=90)
