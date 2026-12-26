"""Compile shipping helpers on Darwin and exercise only disposable directories."""
import pathlib, subprocess, tempfile
root = pathlib.Path(__file__).resolve().parents[3]
engine = (root / "SideBackup/BackupEngine.swift").read_text()
imports = (root / "SideStore/Utils/importexport/ImportExport.swift").read_text()
pkg = pathlib.Path(__file__).resolve().parent
gate = "try Self.importBackupContents(from: selectedURL, to: candidate)\n                        try BackupImportTransaction.validateAppLayout(at: candidate)"
assert gate in imports
assert "guard BackupCopyFailure.mayOmit(error, requested: skipNonCopyable || inbox) else { throw error }" in engine
for name in ("documentsDirectory", "libraryDirectory"):
    assert f"if FileManager.default.fileExists(atPath: {name}.path)" not in engine
    assert f"try FileManager.default.copyDirectoryContents(at: {name}," in engine

with tempfile.TemporaryDirectory() as d:
    p = pathlib.Path(d)
    actual = p / "main.swift"
    actual.write_text("""import Foundation
import Darwin
struct ConsoleLog {}
func debugLog(_ log: ConsoleLog, _ text: String) {}
func verboseLog(_ log: ConsoleLog, _ text: String) {}
""" + engine[engine.index("final class CopyProgressTracker:"):engine.index("final class BackupEngine:")]
        + engine[engine.index("private extension FileManager {"):]
        + imports[imports.index("enum BackupImportTransaction {"):imports.index("// MARK: - End backup import transaction")]
        + (pkg / "Fixture.swift").read_text())
    subprocess.run(["swiftc", "-swift-version", "5", str(actual), "-o", str(p / "fixture")], check=True, timeout=90)
    subprocess.run([str(p / "fixture")], check=True, timeout=45)
