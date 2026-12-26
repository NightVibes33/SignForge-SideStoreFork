"""Disposable, process-level native regression for filesystem recovery and cache ownership."""
from pathlib import Path
import subprocess, tempfile
repo = Path(__file__).resolve().parents[3]
src = Path(__file__).resolve().parent
def section(name, start, end=None):
    s=(repo / name).read_text()
    return s[s.index(start):s.index(end, s.index(start)) if end else len(s)]
ui="AltStore/My Apps/MyAppsViewController.swift"
cache="SideStore/Core/Operations/StandaloneOperations/ClearAppCacheOperation.swift"
with tempfile.TemporaryDirectory() as d:
    work=Path(d)
    units=[section("SideStore/Utils/importexport/ImportExport.swift","enum BackupImportTransaction {","// MARK: - End backup import transaction"),
           section(ui,"enum BackupSnapshotPromotion {","// MARK: - End backup promotion"),
           section(ui,"enum BackupExportStaging {","// MARK: - End backup UI ownership"),
           section("SideStore/DeepLinks/FileImportHandler.swift","enum IPAImportStaging","// MARK: - End local import staging"),
           section(cache,"enum TemporaryCachePolicy","// MARK: - End temporary cleanup policy"),
           section(cache,"enum BackupDirectoryPolicy"),(src/"Recovery.swift").read_text()]
    main=work/"main.swift"
    main.write_text("import Foundation\nimport Darwin\n"+"\n".join(units))
    exe=work/"recovery"
    subprocess.run(["swiftc","-swift-version","5",str(main),"-o",str(exe)],check=True,timeout=100)
    for phase in ["ordinary","orphaned","diverged","otherOwner","noPrevious"]:
        base=work/phase
        base.mkdir()
        if phase != "ordinary":
            ck=subprocess.run([str(exe),"interrupt",str(base),phase],timeout=20)
            assert ck.returncode==75, ck.returncode
        subprocess.run([str(exe),"verify",str(base),phase],check=True,timeout=20)
