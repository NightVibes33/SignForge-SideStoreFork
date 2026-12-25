#!/usr/bin/env python3
"""Run the real ordered maps + bounded regression. No iOS SDK/device or network."""
from pathlib import Path
from tempfile import TemporaryDirectory
from subprocess import run, TimeoutExpired
import re
import shutil

ROOT = Path(__file__).resolve().parents[3]
UTIL = ROOT / "SideStore/Utils/datastructures"
TESTS = ROOT / "SideStore/Tests/UnitTests/datastructures"
HERE = Path(__file__).resolve().parent

def main():
    with TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        source = tmp / "main.swift"
        source.write_text((UTIL / "TreeMap.swift").read_text() + "\n" + (HERE / "TreeChecks.swift").read_text())
        binary = tmp / "check"
        run(["swiftc", "-swift-version", "5", str(source), "-o", str(binary)], check=True, timeout=120)
        for arg, timeout in [("root-delete", 10), ("differential", 90)]:
            print(f"Running shipping TreeMap: {arg}", flush=True)
            try:
                run([str(binary), arg], check=True, timeout=timeout)
            except TimeoutExpired as e:
                raise SystemExit(f"FAIL: {arg} did not finish within {timeout}s") from e
        # Run the repository's pre-existing XCTest cases (not just source parsing).
        # Build a disposable local package: no package downloads, app signing or simulator.
        library = tmp / "Sources" / "OrderedMaps"
        testdir = tmp / "Tests" / "OrderedMapsTests"
        library.mkdir(parents=True)
        testdir.mkdir(parents=True)
        for name in ["TreeMap", "LinkedHashMap"]:
            shutil.copyfile(UTIL / (name + ".swift"), library / (name + ".swift"))
            path = TESTS / (name + "Tests.swift")
            (testdir / path.name).write_text("import OrderedMaps\n" + path.read_text())
        (tmp / "Package.swift").write_text("""// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "OrderedMaps", targets: [
    .target(name: "OrderedMaps"),
    .testTarget(name: "OrderedMapsTests", dependencies: ["OrderedMaps"])
])
""")
        # swift test fails the step for build/test failures; timeouts detect hangs.
        # Filters are exact suite names from the repository's XCTest sources.
        for suite in ["TreeMapTests", "LinkedHashMapTests"]:
            result = run(["swift", "test", "--package-path", str(tmp), "--filter", suite],
                         check=False, capture_output=True, text=True, timeout=180)
            output = result.stdout + result.stderr
            print(output, flush=True)
            result.check_returncode()
            # No matching tests is otherwise a zero exit on some SwiftPM versions.
            expected = set(re.findall(r"^\s*func\s+(test\w+)\s*\(", (TESTS / (suite + ".swift")).read_text(), re.M))
            passed_lines = "\n".join(line for line in output.splitlines()
                                     if line.startswith("Test Case ") and " passed " in line and suite in line)
            missing = [name for name in sorted(expected) if not re.search(r"\b" + re.escape(name) + r"\b", passed_lines)]
            if not expected or missing:
                raise SystemExit(f"FAIL: missing passing XCTest cases for {suite}: {missing}")
            print(f"PASS: all {len(expected)} repository cases in {suite}")

if __name__ == "__main__":
    main()
