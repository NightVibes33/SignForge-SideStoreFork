
// Joined in the test target with the production copy and transaction implementations.
final class CopyFaultManager: FileManager, @unchecked Sendable {
    var failure: NSError?
    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        if let failure, srcURL.lastPathComponent == "fault" {
            try Data("partial".utf8).write(to: dstURL)
            throw failure
        }
        try super.copyItem(at: srcURL, to: dstURL)
    }
}
func ensure(_ condition: Bool, _ message: String) { if !condition { fatalError(message) } }
let fm = CopyFaultManager()
let root = fm.temporaryDirectory.appendingPathComponent("sidestore-storage-v7-" + UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
let old = root.appendingPathComponent("current")
let prev = root.appendingPathComponent("previous")
let good = Data("last-known-good".utf8)
let older = Data("older".utf8)
for (folder, data) in [(old, good), (prev, older)] {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try data.write(to: folder.appendingPathComponent("record"))
}
func unchanged() throws {
    ensure(try Data(contentsOf: old.appendingPathComponent("record")) == good, "live snapshot changed")
    ensure(try Data(contentsOf: prev.appendingPathComponent("record")) == older, "older snapshot changed")
}
let source = root.appendingPathComponent("Documents/Inbox")
try fm.createDirectory(at: source, withIntermediateDirectories: true)
try good.write(to: source.appendingPathComponent("fault"))
for error in [NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
              NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)),
              NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT)),
              NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue,
                      userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])] {
    for skip in [false, true] {
        fm.failure = error
        let stage = root.appendingPathComponent(UUID().uuidString)
        do {
            try fm.copyDirectoryContents(at: source.deletingLastPathComponent(), to: stage, skipNonCopyable: skip, tracker: nil, logger: ConsoleLog())
            try CompletedBackup.publish(staged: stage, destination: old)
            fatalError("disk failure reported as a completed backup")
        } catch { try unchanged() }
        try? fm.removeItem(at: stage)
    }
}
fm.failure = CocoaError(.fileReadNoPermission) as NSError
let stage = root.appendingPathComponent("allowed-omission")
try fm.copyDirectoryContents(at: source, to: stage, skipNonCopyable: true, tracker: nil, logger: ConsoleLog())
ensure(!fm.fileExists(atPath: stage.appendingPathComponent("fault").path), "truncated skipped file left behind")
fm.failure = nil
do {
    try fm.copyDirectoryContents(at: root.appendingPathComponent("absent"), to: stage, tracker: nil, logger: ConsoleLog())
    fatalError("missing root accepted")
} catch { try unchanged() }
print("PASS: injected disk-full, I/O and quota errors aborted strict/best-effort backups, including Inbox; old bytes preserved and partial locked file omitted")
for kind in 0..<3 {
    do {
        try BackupImportTransaction.replace(current: old, previous: prev) { candidate in
            let docs = candidate.appendingPathComponent("App/Documents")
            if kind > 0 { try fm.createDirectory(at: docs, withIntermediateDirectories: true) }
            if kind == 2 { try good.write(to: candidate.appendingPathComponent("App/Library")) }
            try BackupImportTransaction.validateAppLayout(at: candidate)
        }
        fatalError("invalid backup layout rotated snapshots")
    } catch { try unchanged() }
}
try BackupImportTransaction.replace(current: old, previous: prev) { candidate in
    for name in ["Documents", "Library"] {
        try fm.createDirectory(at: candidate.appendingPathComponent("App/" + name), withIntermediateDirectories: true)
    }
    try BackupImportTransaction.validateAppLayout(at: candidate)
}
try BackupImportTransaction.validateAppLayout(at: old)
ensure(try Data(contentsOf: prev.appendingPathComponent("record")) == good, "valid empty roots failed to preserve prior snapshot")
print("PASS: empty, missing-root and file-instead-of-directory imports kept both snapshots untouched; valid empty app roots accepted")
