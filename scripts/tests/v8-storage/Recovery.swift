
// Compiled into a disposable native helper launched as separate processes by run.py.
let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args[2], isDirectory: true)
let phase = args[3]
let fm = FileManager.default
let current = dir.appendingPathComponent("com.fixture.app")
let previous = dir.appendingPathComponent("com.fixture.app.bak")
func content(_ url: URL) throws -> String { try String(contentsOf: url.appendingPathComponent("value"), encoding: .utf8) }
func put(_ url: URL, _ marker: String) throws {
    try fm.createDirectory(at: url.appendingPathComponent("App/Documents"), withIntermediateDirectories: true)
    try fm.createDirectory(at: url.appendingPathComponent("App/Library"), withIntermediateDirectories: true)
    try Data(marker.utf8).write(to: url.appendingPathComponent("value"))
}
func check(_ b: Bool, _ why: String) { if !b { fatalError(why) } }
if args[1] == "interrupt" {
    try put(current,"N")
    if phase != "noPrevious" { try put(previous,"N-1") }
    try BackupImportTransaction.replace(current: current, previous: previous, exchange: { a,b in
        try BackupImportTransaction.exchange(a,b)
        Darwin._exit(75) // Ends this fixture process between the two actual atomic exchanges, without running defer.
    }) { try put($0,"N+1") }
    fatalError("did not interrupt")
}
if phase == "ordinary" {
    let installed: Set<String> = ["com.fixture.app","com.fixture.app.team","real.bak"]
    check(!BackupDirectoryPolicy.isOrphan("com.fixture.app.bak",installed:installed), "prior collected")
    check(!BackupDirectoryPolicy.isOrphan("com.fixture.app.team.bak",installed:installed), "resigned prior collected")
    check(!BackupDirectoryPolicy.isOrphan("real.bak",installed:installed), "installed .bak ID collected")
    check(!BackupDirectoryPolicy.isOrphan("Temp",installed:installed), "reserved staging collected")
    check(BackupDirectoryPolicy.isOrphan("removed.app.bak",installed:installed), "unowned prior retained")
    try put(current,"N"); try fm.createDirectory(at: previous, withIntermediateDirectories: true)
    do { try BackupSnapshotPromotion.promote(previous:previous,current:current); fatalError("bad prior promoted") }
    catch { check(try content(current) == "N", "bad prior erased good current") }
    let export = try BackupExportStaging.prepare(name:"fixture",parent:dir) { try Data([7]).write(to:$0) }
    let stale = dir.appendingPathComponent("SideStore-backup-export-"+UUID().uuidString+"-"+UUID().uuidString)
    try fm.createDirectory(at:stale,withIntermediateDirectories:true)
    let clearable = Set(try TemporaryCachePolicy.clearableItems(in:dir).map(\.lastPathComponent))
    check(!clearable.contains(export.deletingLastPathComponent().lastPathComponent), "active export deleted")
    check(clearable.contains(stale.lastPathComponent), "prior-session abandoned export pinned")
    print("PASS: owned original/resigned fallback retention, invalid-prior preservation, active and stale export lifetimes")
} else {
    let stages = try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).filter { $0.lastPathComponent.hasPrefix(".import-backup-") }
    check(stages.count == 1,"expected one interrupted transaction")
    let stranded = stages[0].appendingPathComponent("snapshot")
    check(try content(stranded) == "N","original current missing after process kill")
    let newValue = try content(current)
    check(newValue == "N+1","atomic first exchange not observed")
    if phase == "diverged" {
        // Hold the previous inode elsewhere so external replacement is unambiguous.
        try fm.moveItem(at:previous,to:dir.appendingPathComponent("prior-kept"))
        try put(previous,"external")
        do { try BackupImportTransaction.recoverInterrupted(current:current,previous:previous); fatalError("external previous overwritten") }
        catch is BackupImportTransaction.RecoveryNeeded {}
        check(try content(stranded) == "N","original recovery lost")
        check(try content(previous) == "external","changed snapshot lost")
    } else if phase == "otherOwner" {
        try BackupImportTransaction.recoverInterrupted(current:dir.appendingPathComponent("other.app"),previous:dir.appendingPathComponent("other.app.bak"))
        check(try content(stranded) == "N","other app touched recovery")
        check(try content(previous) == "N-1","other app changed previous")
    } else {
        try BackupImportTransaction.recoverInterrupted(current:current,previous:previous)
        try BackupImportTransaction.recoverInterrupted(current:current,previous:previous)
        check(try content(previous) == "N","did not recover previous")
        check(try content(current) == "N+1","recovery changed current")
        if phase != "noPrevious" { check(try content(stranded) == "N-1","original older snapshot silently removed") }
    }
    print("PASS: actual post-exchange process interruption and restart, "+phase)
}
