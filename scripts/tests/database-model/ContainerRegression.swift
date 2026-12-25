import CoreData
import Foundation

// A real NSPersistentContainer, no user databases, no app-group entitlement or device dependencies.
extension FileManager { var altstoreSharedDirectory: URL? { temporaryDirectory } }
func debugLog(_ message: @autoclosure () -> String) {}
func descriptor(_ url: URL) -> NSPersistentStoreDescription {
    let d = NSPersistentStoreDescription(url: url); d.type = NSSQLiteStoreType; return d
}
func container() -> PersistentContainer {
    let m = NSManagedObjectModel()
    let row = NSEntityDescription(); row.name = "Counter"; row.managedObjectClassName = "NSManagedObject"
    let a = NSAttributeDescription(); a.name = "value"; a.attributeType = .integer16AttributeType
    row.properties = [a]; m.entities = [row]
    return PersistentContainer(name: "DatabaseAudit", managedObjectModel: m)
}
private actor Counter {
    var value = 0
    func increment() { value += 1 }
}
private enum ExpectedFailure: Error { case failed }

@main struct Regression {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = container()
        let one = descriptor(dir.appendingPathComponent("one.sqlite")), two = descriptor(dir.appendingPathComponent("two.sqlite"))
        one.shouldAddStoreAsynchronously = true; two.shouldAddStoreAsynchronously = true
        first.persistentStoreDescriptions = [one, two]
        try await first.loadPersistentStores()
        precondition(first.persistentStoreCoordinator.persistentStores.count == 2)
        let invalid = container(); invalid.persistentStoreDescriptions = []
        do {
            try await invalid.loadPersistentStores()
            fatalError("empty store configuration falsely succeeded")
        } catch DatabaseError.migrationFailed { /* expected */ }
        let mixed = container()
        let readable = descriptor(dir.appendingPathComponent("valid.sqlite"))
        let file = dir.appendingPathComponent("not-a-directory")
        try Data([1]).write(to: file)
        let invalidStore = descriptor(file.appendingPathComponent("cannot-create.sqlite"))
        mixed.persistentStoreDescriptions = [readable, invalidStore]
        var rejected = false
        do { try await mixed.loadPersistentStores() } catch { rejected = true }
        precondition(rejected, "a partially loaded stack must report an error")
        let gate = DatabaseStartupGate(), counter = Counter()
        do {
            try await gate.start { throw ExpectedFailure.failed }
            fatalError("first start must fail")
        } catch ExpectedFailure.failed {}
        precondition(!gate.isStarted)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<100 {
                group.addTask {
                    try await gate.start {
                        await counter.increment()
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                }
            }
            try await group.waitForAll()
        }
        try await gate.start { fatalError("a successful start must not run again") }
        let attempts = await counter.value
        precondition(attempts == 1 && gate.isStarted)
        print("PASS: failed start can be retried; 100 concurrent callers share one successful retry")
        print("PASS: real SQLite two-store async load, explicit empty configuration error, mixed success/failure propagates once")
    }
}
