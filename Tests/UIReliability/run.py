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
    subprocess.run(["xcrun", "swiftc", str(actual), str(widget), str(root / "Tests/UIReliability/main.swift"), "-o", str(work / "suite")], check=True)
    subprocess.run([str(work / "suite")], check=True)
print("Confirmed destructive file promotion only occurs inside the confirm action.")
