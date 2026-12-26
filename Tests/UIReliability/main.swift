import Foundation

func check(_ value: Bool, _ why: String) {
    guard value else { fatalError(why) }
}

let pager = PageInfoManager()
func page(_ id: Int, _ count: Int = 9, _ kind: String = "small") -> Range<Int> {
    pager.range(kind: kind, id: id, count: count, perPage: 3)
}
func down(_ id: Int) { pager.navigate(kind: "small", id: id, forward: true) }
func up(_ id: Int) { pager.navigate(kind: "small", id: id, forward: false) }
down(1)
check(page(1) == 3..<6, "intent before first timeline")
check(page(1) == 3..<6, "duplicate timeline must not replay intent")
check(page(2) == 0..<3 && page(1, 9, "other") == 0..<3, "independent instances and kinds")
down(1); down(1)
check(page(1, 8) == 6..<8, "last partial page")
check(page(1, 2) == 0..<2 && page(1, 0).isEmpty, "shrinking store")
up(1); down(1)
check(page(1) == 3..<6, "press order at lower bound")
DispatchQueue.concurrentPerform(iterations: 100) { _ in down(3) }
check(page(3, 600) == 300..<303, "concurrent presses lost")
print("widget: cold launch, replay, isolation, shrinking store, bounds and 100 concurrent events passed")

let fm = FileManager.default
let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: parent, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: parent) }
let current = parent.appendingPathComponent("current", isDirectory: true)
let previous = parent.appendingPathComponent("previous", isDirectory: true)
func write(_ text: String, dir: URL, at path: String = "data/value.txt") throws {
    let file = dir.appendingPathComponent(path)
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
}
func read(_ dir: URL, at path: String = "data/value.txt") throws -> String {
    try String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8)
}
try write("current", dir: current)
do { try BackupSnapshotPromotion.promote(previous: previous, current: current); fatalError("missing previous must fail") }
catch { check(try read(current) == "current", "missing source erased current") }
try write("prior", dir: previous)
do { try BackupSnapshotPromotion.promote(previous: previous, current: current); fatalError("invalid directory replaced a valid current") }
catch { check(try read(current) == "current", "invalid layout erased prior current") }
for required in ["App/Documents", "App/Library"] {
    try fm.createDirectory(at: previous.appendingPathComponent(required), withIntermediateDirectories: true)
}
try write("old-only", dir: current, at: "old.txt")
try BackupSnapshotPromotion.promote(previous: previous, current: current)
check(try read(current) == "prior", "promotion did not replace")
check(try read(previous) == "prior", "previous snapshot not preserved")
check(!fm.fileExists(atPath: current.appendingPathComponent("old.txt").path), "merged not replaced")
let absent = parent.appendingPathComponent("absent")
try BackupSnapshotPromotion.promote(previous: previous, current: absent)
check(try read(absent) == "prior", "no current backup")
let notADirectory = parent.appendingPathComponent("file")
try Data().write(to: notADirectory)
do { try BackupSnapshotPromotion.promote(previous: notADirectory, current: current); fatalError("malformed backup unexpectedly succeeded") }
catch { check(try read(current) == "prior", "malformed source modified current") }
check(try fm.contentsOfDirectory(atPath: parent.path).allSatisfy { !$0.hasPrefix(".previous-") }, "leaked staging directory")
print("backup: missing and malformed inputs, nested directory swap, existing/absent current and staging cleanup passed")

var starts = 0, stops = 0
for success in [true, false] {
    let result = SelectedImportFile.withAccess(start: { starts += 1; return success },
        stop: { stops += 1 }, read: { 42 })
    check(result == 42, "read must be attempted even for a local non-scoped URL")
}
do {
    _ = try SelectedImportFile.withAccess(start: { starts += 1; return true }, stop: { stops += 1 },
        read: { () throws -> Int in throw CocoaError(.fileReadUnknown) })
    fatalError("file errors must not be swallowed")
} catch {}
check(starts == 3 && stops == 2, "unbalanced scope after file read or throw")
check(try SelectedImportFile.data(at: previous.appendingPathComponent("data/value.txt")) == Data("prior".utf8), "actual local file")
print("file import: successful, non-scoped, failing reads and balanced access lifetimes passed")

check(ScreenshotGeometry.validatedSize(width: 0, height: 0) == nil, "zero constraint multiplier")
check(ScreenshotGeometry.validatedSize(width: -640, height: 480) == nil, "negative dimensions")
check(ScreenshotGeometry.validatedSize(width: .nan, height: .infinity) == nil, "non-finite dimensions")
check(ScreenshotGeometry.validatedSize(width: nil, height: 300) == nil, "missing dimensions")
let validDimensions = ScreenshotGeometry.validatedSize(width: 640, height: 480)
check(validDimensions?.width == 640 && validDimensions?.height == 480, "ordinary screenshot")

@MainActor
func verifyRetryOwnership() async {
    let worker = ReusableArtworkRequest()
    var received: [Int] = []
    var release: CheckedContinuation<Void, Never>?
    let stopped = worker.start(load: { () async throws -> Int in
        await withCheckedContinuation { release = $0 }
        return 1  // Mimics a provider that ignores cancellation.
    }, finish: { received.append((try? $0.get()) ?? -1) })
    while release == nil { await Task.yield() }
    let current = worker.start(load: { 2 }, finish: { received.append((try? $0.get()) ?? -1) })
    release?.resume()
    await stopped.value
    await current.value
    check(received == [2], "reused cell painted stale retry")
    let failed = worker.start(load: { () throws -> Int in throw CocoaError(.fileReadUnknown) },
        finish: { received.append((try? $0.get()) ?? -1) })
    await failed.value
    check(received == [2, -1], "valid retry failure did not surface")
}
await verifyRetryOwnership()
print("screenshots: malformed sizes fall back; stale retry suppressed; current success/failure delivered")

let ranks = TabTests.savedTabRanks(["browse","old","browse","myapps"])
check(ranks == ["browse": 0, "old": 1, "myapps": 3], "duplicate saved tab identifiers")
let original = parent.appendingPathComponent("test.ipa")
try Data([21, 34, 55]).write(to: original)
let copyA = try IPAImportStaging.copy(original, into: parent)
let copyB = try IPAImportStaging.copy(original, into: parent)
check(copyA != copyB, "same filename collisions")
check(try Data(contentsOf: copyA) == Data(contentsOf: original), "staged bytes differ")
var deliveries = StagedIPAInbox()
deliveries.stage(copyA); deliveries.stage(copyB)
check(deliveries.pending == [copyA,copyB], "cold multiple opens overridden")
check(deliveries.accept(copyA) && !deliveries.accept(copyA), "duplicate staging presentation")
check(deliveries.pending == [copyB] && deliveries.accept(copyB), "second file lost")
check(deliveries.finish(copyA) && !deliveries.finish(copyA) && !deliveries.finish(original), "ownership boundary")
let before = try fm.contentsOfDirectory(atPath: parent.path).count
do { _ = try IPAImportStaging.copy(parent.appendingPathComponent("missing.ipa"), into: parent); fatalError("missing input accepted") } catch {}
check(try fm.contentsOfDirectory(atPath: parent.path).count == before, "failed staged copy leaked temp directory")
check(ConsoleLogFile.open(original.appendingPathComponent("invalid/log.txt")) == nil, "logging must fail softly on invalid parent")
let log = parent.appendingPathComponent("nested/console.log")
let first = ConsoleLogFile.open(log)!
try first.write(contentsOf: Data("a".utf8)); try first.close()
let second = ConsoleLogFile.open(log)!
try second.write(contentsOf: Data("b".utf8)); try second.close()
check(try Data(contentsOf: log) == Data("ab".utf8), "existing logs truncated")
var attempts = 0
let unavailable = FileOutputStream(fileHandle: nil, fileHandleProvider: { attempts += 1; return nil }, fileExistsProvider: { false })
for _ in 0..<50 { unavailable.write(Data("x".utf8)) }
check(attempts == 1, "failed logging did not back off")
print("tabs, multi-import ownership / missing input cleanup, logging append / unavailable destination / throttling passed")

let noIcon: Result<Int?, Error> = await visiblePrefetchResult { nil }
switch noIcon { case .success(nil): break; default: fatalError("a missing icon must deliver success(nil)") }
let realIcon: Result<Int?, Error> = await visiblePrefetchResult { 5 }
check(try realIcon.get() == 5, "present icon lost")
let failedIcon: Result<Int?, Error> = await visiblePrefetchResult { throw CocoaError(.fileReadUnknown) }
switch failedIcon { case .failure: break; default: fatalError("icon failure swallowed") }
print("shared prefetch: absent content, present content, error and ownership guard integration passed")

let backupRoot = parent.appendingPathComponent("backup-transaction", isDirectory: true)
try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
let latest = backupRoot.appendingPathComponent("current")
let older = backupRoot.appendingPathComponent("older")
try write("existing-current", dir: latest)
try write("existing-older", dir: older)
func originalBackupsRemain() throws {
    check(try read(latest) == "existing-current", "failed import modified the current backup")
    check(try read(older) == "existing-older", "failed import modified the previous backup")
    check(try fm.contentsOfDirectory(atPath: backupRoot.path).allSatisfy { !$0.hasPrefix(".import-backup-") }, "temporary staging leak")
}
// Partial output followed by error from decoding, reading, or a full destination.
for testError in [CocoaError(.fileReadCorruptFile), CocoaError(.fileWriteOutOfSpace)] {
    do {
        try BackupImportTransaction.replace(current: latest, previous: older) { candidate in
            try write("partial", dir: candidate)
            throw testError
        }
        fatalError("failed writer published partial data")
    } catch { try originalBackupsRemain() }
}
var swaps = 0
do {
    try BackupImportTransaction.replace(current: latest, previous: older, exchange: { a, b in
        swaps += 1
        if swaps == 2 { throw CocoaError(.fileWriteUnknown) }
        try BackupImportTransaction.exchange(a, b)
    }) { candidate in try write("replacement", dir: candidate) }
    fatalError("rotation failure succeeded")
} catch { try originalBackupsRemain() }
check(swaps == 3, "rotation rollback not exercised")
swaps = 0
do {
    try BackupImportTransaction.replace(current: latest, previous: older, exchange: { a, b in
        swaps += 1
        if swaps >= 2 { throw CocoaError(.fileWriteUnknown) }
        try BackupImportTransaction.exchange(a, b)
    }) { candidate in try write("uncommitted replacement", dir: candidate) }
    fatalError("unrecoverable rotation failure must report recovery")
} catch let recovery as BackupImportTransaction.RecoveryNeeded {
    check(try read(recovery.preservedDirectory.appendingPathComponent("snapshot")) == "existing-current", "failed rollback erased original")
    check(try read(older) == "existing-older", "failed rollback erased previous")
    // Fixture-only cleanup/recovery, independent of the shipping rollback.
    try BackupImportTransaction.exchange(latest, recovery.preservedDirectory.appendingPathComponent("snapshot"))
    try fm.removeItem(at: recovery.preservedDirectory)
}
try originalBackupsRemain()
try BackupImportTransaction.replace(current: latest, previous: older) { candidate in
    try write("new-current", dir: candidate)
}
check(try read(latest) == "new-current", "new backup not published")
check(try read(older) == "existing-current", "old current not preserved as previous")
let brandNew = backupRoot.appendingPathComponent("new")
try BackupImportTransaction.replace(current: brandNew, previous: older) { candidate in
    try write("first", dir: candidate)
}
check(try read(brandNew) == "first" && read(older) == "existing-current", "first import discarded older data")
var gate = BackupActionGate()
check(gate.begin("app.one"), "first backup operation")
check(!gate.begin("app.one"), "overlapping operation for same app")
check(gate.begin("app.two") && gate.isBusy("app.one"), "operations for distinct apps")
gate.finish("app.one")
check(gate.begin("app.one"), "gate did not release")
let archive1 = try BackupExportStaging.prepare(name: "Same/name", parent: parent) { try Data("one".utf8).write(to: $0) }
let archive2 = try BackupExportStaging.prepare(name: "Same/name", parent: parent) { try Data("two".utf8).write(to: $0) }
check(archive1 != archive2 && archive1.lastPathComponent == archive2.lastPathComponent, "export collisions")
check(try Data(contentsOf: archive1) == Data("one".utf8), "second export replaced first")
let directoryCount = try fm.contentsOfDirectory(atPath: parent.path).count
do {
    _ = try BackupExportStaging.prepare(name: "failure", parent: parent) { url in
        try Data("partial".utf8).write(to: url)
        throw CocoaError(.fileWriteOutOfSpace)
    }
    fatalError("export failure returned success")
} catch {}
check(try fm.contentsOfDirectory(atPath: parent.path).count == directoryCount, "failed export leaked staged archive")
print("backup import/export: partial writes, simulated storage/rotation failures, rollback retention, duplicate exports, and gate ownership passed")
