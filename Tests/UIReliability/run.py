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
        + cell[cell.index("@MainActor\nfinal class ReusableArtworkRequest"):cell.index("// MARK: - End screenshot retry ownership")])
    tabs = (root / "AltStore/TabBarController.swift").read_text()
    imports = (root / "SideStore/DeepLinks/FileImportHandler.swift").read_text()
    console = (root / "SideStore/Utils/iostreams/ConsoleLog.swift").read_text()
    file_stream = root / "SideStore/Utils/common/FileOutputStream.swift"
    streams = (root / "SideStore/Utils/common/OutputStream.swift").read_text()
    more = work / "MoreUIHelpers.swift"
    more.write_text("import Foundation\nenum TabTests {\n" + tabs[tabs.index("nonisolated static func savedTabRanks"):tabs.index("// MARK: - End saved tab preferences")] + "\n}\n"
        + imports[imports.index("enum IPAImportStaging"):imports.index("// MARK: - End local import staging")]
        + console[console.index("enum ConsoleLogFile"):console.index("// MARK: - End console log file")]
        + streams[streams.index("public protocol OutputStream"):streams.index("// NOTE:")])
    temp_policy = (root / "SideStore/Core/Operations/StandaloneOperations/ClearAppCacheOperation.swift").read_text()
    with more.open("a") as out:
        out.write(temp_policy[temp_policy.index("enum TemporaryCachePolicy"):temp_policy.index("// MARK: - End temporary cleanup policy")])
    prefetch = (root / "AltStore/Core/DataSources/CellContentPrefetchingDataSource.swift").read_text()
    with more.open("a") as out:
        out.write(prefetch[prefetch.index("@MainActor\nfunc visiblePrefetchResult"):prefetch.index("// MARK: - End displayed prefetch outcome")])
    for source in ("ArrayDataSource", "FetchedResultsDataSource", "CompositeDataSource"):
        data = (root / f"AltStore/Core/DataSources/{source}.swift").read_text()
        assert data.count("await visiblePrefetchResult {") == 2  # UITableView and UICollectionView
        assert data.count("self.cellRequests.owns(id, for: key)") >= 2
    refresh = controller.split("private func performCheckForUpdates(", 1)[1].split("@objc func didChangeAppIcon", 1)[0]
    assert "try await AppManager.shared.fetchSources()" in refresh and "notifications(named:" not in refresh and "context.save()" not in refresh.split("catch let mergeError as MergeError", 1)[0]
    assert "STDERR_FILENO" not in file_stream.read_text()
    import_export = (root / "SideStore/Utils/importexport/ImportExport.swift").read_text()
    backup_helpers = work / "BackupImportTransaction.swift"
    backup_helpers.write_text("import Foundation\nimport Darwin\n"
        + import_export[import_export.index("enum BackupImportTransaction"):import_export.index("// MARK: - End backup import transaction")]
        + controller[controller.index("struct BackupActionGate"):controller.index("// MARK: - End backup UI ownership")])
    assert "try Self.renameBackupContents" not in import_export
    assert "importBackupContents(from: selectedURL, to: candidate)" in import_export
    subprocess.run(["xcrun", "swiftc", str(backup_helpers), str(actual), str(widget), str(selected_file), str(helpers), str(more), str(file_stream), str(root / "Tests/UIReliability/main.swift"), "-o", str(work / "suite")], check=True, timeout=180)
    subprocess.run([str(work / "suite")], check=True, timeout=120)
print("Confirmed destructive file promotion only occurs inside the confirm action.")

subprocess.run(["python3", str(root / "Tests/UIReliability/news_reuse.py")], check=True, timeout=90)

subprocess.run(["python3", str(root / "Tests/UIReliability/interface_state.py")], check=True, timeout=120)
