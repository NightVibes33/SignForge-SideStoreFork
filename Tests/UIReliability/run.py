"""Test shipping Swift, not a Python model. Run on macOS with Xcode CLI tools."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[2]
controller = (root / "AltStore/My Apps/MyAppsViewController.swift").read_text()
start = controller.index("enum BackupSnapshotPromotion")
end = controller.index("// MARK: - End backup promotion", start)
helper = controller[start:end]
restore = controller.split("func restore(_ installedApp:", 1)[1].split("func exportBackup(", 1)[0]
assert restore.index("style: .destructive, handler:") < restore.index("BackupSnapshotPromotion.promote") < restore.index("AppManager.shared.restore")
assert restore.count("BackupSnapshotPromotion.promote") == 1
widget = root / "AltWidget/Manager/PageInfoManager.swift"
with tempfile.TemporaryDirectory() as temp:
    work = Path(temp)
    actual = work / "BackupSnapshotPromotion.swift"
    actual.write_text("import Foundation\nimport Darwin\n" + helper)
    certs = (root / "SideStore/Views/Settings/Advanced/Certificates/CertificatesViewModel.swift").read_text()
    selected_file = work / "SelectedImportFile.swift"
    selected_file.write_text("import Foundation\n" + certs[certs.index("enum SelectedImportFile"):certs.index("// MARK: - End selected file access")])
    method = certs.split("func processNextImport() {", 1)[1].split("func submitImportPassword()", 1)[0]
    assert "processNextImport()" not in method, "the callback recursed synchronously again"
    screenshot = (root / "AltStore/Core/Model/AppScreenshot.swift").read_text()
    cell = (root / "AltStore/App Detail/Screenshots/AppScreenshotCollectionViewCell.swift").read_text()
    helpers = work / "ScreenshotHelpers.swift"
    helpers.write_text("import Foundation\n" + screenshot[screenshot.index("enum ScreenshotGeometry"):screenshot.index("// MARK: - End screenshot geometry")]
        + cell[cell.index("@MainActor\nfinal class ScreenshotRetryWorker"):cell.index("// MARK: - End screenshot retry ownership")])
    subprocess.run(["xcrun", "swiftc", str(actual), str(widget), str(selected_file), str(helpers), str(root / "Tests/UIReliability/main.swift"), "-o", str(work / "suite")], check=True)
    subprocess.run([str(work / "suite")], check=True)
print("Confirmed destructive file promotion only occurs inside the confirm action.")
