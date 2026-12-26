#!/usr/bin/env python3
"""Execute the production test reset predicate; no device or UI access."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess

root = Path(__file__).resolve().parents[2]
source = (root / "SideStore/Tests/UITests/UITests.swift").read_text()
policy = source.split("enum DisposableUITestResetPolicy {", 1)[1].split("\n}\n", 1)[0]
setup = source.split("override func setUpWithError()", 1)[1].split("override func tearDownWithError()", 1)[0]
for call in ("Self.mockIdlingPrivateApiToNoOp", "Self.deleteMyApp2()"):
    assert setup.index("throw NSError") < setup.index(call)
assert "isSimulator: DisposableUITestResetPolicy.runningInSimulator" in setup
assert "environment: ProcessInfo.processInfo.environment" in setup
assert "TEST_RUNNER_SIDESTORE_DISPOSABLE_UI_TEST_RESET: '1'" in (root / ".github/workflows/alpha.yml").read_text()

with TemporaryDirectory() as tmp:
    p = Path(tmp) / "main.swift"
    p.write_text("enum DisposableUITestResetPolicy {" + policy + "\n}\n" + """
let key = "SIDESTORE_DISPOSABLE_UI_TEST_RESET"
for sim in [true, false] {
    for value: String? in [nil, "0", "1", "true", ""] {
        let env = value.map { [key: $0] } ?? [:]
        precondition(DisposableUITestResetPolicy.permits(isSimulator: sim, environment: env)
                        == (sim && value == "1"))
    }
}
precondition(!DisposableUITestResetPolicy.runningInSimulator)
print("PASS: reset guard refuses devices (including opt-in) and simulators without exact opt-in")
""")
    subprocess.run(["swift", p], check=True, timeout=60)
