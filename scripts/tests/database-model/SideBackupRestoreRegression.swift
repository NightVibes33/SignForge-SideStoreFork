import Foundation

@main struct RestoreRegression {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sidebackup-fixture-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let user = root.appendingPathComponent("live"), restored = root.appendingPathComponent("snapshot")
        try fm.createDirectory(at: user, withIntermediateDirectories: true)
        try fm.createDirectory(at: restored, withIntermediateDirectories: true)
        let file = user.appendingPathComponent("state")
        let existing = Data("last known good data".utf8)
        try existing.write(to: file)
        let missing = restored.appendingPathComponent("missing")
        do {
            try RestoredBackupItem.validate([restored, missing])
            fatalError("missing backup root passed preflight")
        } catch {}
        do {
            try RestoredBackupItem.validate([file])
            fatalError("a file passed directory preflight")
        } catch {}
        let absent = restored.appendingPathComponent("removed-during-restore")
        do {
            try RestoredBackupItem.install(source: absent, destination: file)
            fatalError("missing input appeared to restore")
        } catch {}
        let contentsAfterFailure = try Data(contentsOf: file)
        precondition(contentsAfterFailure == existing)
        let inputs = restored.appendingPathComponent("subdir")
        let destination = user.appendingPathComponent("subdir")
        try fm.createDirectory(at: inputs, withIntermediateDirectories: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try existing.write(to: destination.appendingPathComponent("old"))
        let recovered = Data("restored state".utf8)
        try recovered.write(to: inputs.appendingPathComponent("new"))
        try RestoredBackupItem.validate([restored, inputs])
        try RestoredBackupItem.install(source: inputs, destination: destination)
        let bytes = try Data(contentsOf: destination.appendingPathComponent("new"))
        precondition(bytes == recovered && !fm.fileExists(atPath: destination.appendingPathComponent("old").path))
        try RestoredBackupItem.install(source: inputs.appendingPathComponent("new"), destination: file)
        let replaced = try Data(contentsOf: file)
        precondition(replaced == recovered)
        let newFile = user.appendingPathComponent("previously-absent")
        try RestoredBackupItem.install(source: file, destination: newFile)
        let newBytes = try Data(contentsOf: newFile)
        let names = try fm.contentsOfDirectory(atPath: user.path)
        precondition(newBytes == recovered && !names.contains { $0.hasPrefix(".sidestore-restore-") })
        print("PASS: missing backup preflight, failed copy preserves existing bytes, atomic folder/file replacement, exclusive first install and stage cleanup")
    }
}
