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
        // An existing user store must survive a failed multi-store load and retry.
        let seed = NSPersistentStoreCoordinator(managedObjectModel: mixed.managedObjectModel)
        let preexisting = try seed.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                                     at: readable.url!, options: nil)
        let writer = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        writer.persistentStoreCoordinator = seed
        try writer.performAndWait {
            let row = NSEntityDescription.insertNewObject(forEntityName: "Counter", into: writer)
            row.setValue(Int16(42), forKey: "value")
            try writer.save()
            writer.reset()
        }
        try seed.remove(preexisting)
        mixed.persistentStoreDescriptions = [readable, invalidStore]
        var rejected = false
        do { try await mixed.loadPersistentStores() } catch { rejected = true }
        precondition(rejected, "a partially loaded stack must report an error")
        precondition(mixed.persistentStoreCoordinator.persistentStores.isEmpty, "failed load left half-open coordinator")
        // Repair only the deliberately broken fixture path, not the successful store.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        try await mixed.loadPersistentStores()
        precondition(mixed.persistentStoreCoordinator.persistentStores.count == 2)
        let count = try await mixed.performBackgroundTask { context in
            try context.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: "Counter"))
        }
        precondition(count == 1, "retry lost or duplicated existing rows")
        let gate = DatabaseStartupGate(), loadAttempts = Counter(), prepareAttempts = Counter()
        let retryContainer = container()
        retryContainer.persistentStoreDescriptions = [descriptor(dir.appendingPathComponent("retry.sqlite"))]
        do {
            try await gate.start(loadStores: {
                await loadAttempts.increment()
                throw ExpectedFailure.failed
            }, prepare: {
                fatalError("preparation must not run after a load failure")
            })
            fatalError("first load must fail")
        } catch ExpectedFailure.failed {}
        precondition(!gate.isStarted)
        do {
            try await gate.start(loadStores: {
                await loadAttempts.increment()
                try await retryContainer.loadPersistentStores()
            }, prepare: {
                await prepareAttempts.increment()
                throw ExpectedFailure.failed
            })
            fatalError("first preparation must fail")
        } catch ExpectedFailure.failed {}
        precondition(!gate.isStarted && retryContainer.persistentStoreCoordinator.persistentStores.count == 1)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<100 {
                group.addTask {
                    try await gate.start(loadStores: {
                        fatalError("already-open database must not be reopened on preparation retry")
                    }, prepare: {
                        await prepareAttempts.increment()
                        try await Task.sleep(nanoseconds: 50_000_000)
                    })
                }
            }
            try await group.waitForAll()
        }
        try await gate.start(loadStores: {
            fatalError("successful start must not open again")
        }, prepare: {
            fatalError("successful start must not prepare again")
        })
        let loads = await loadAttempts.value, preparations = await prepareAttempts.value
        precondition(loads == 2 && preparations == 2 && gate.isStarted)
        precondition(retryContainer.persistentStoreCoordinator.persistentStores.count == 1)
        print("PASS: failed load retries, failed preparation keeps SQLite store open, 100 concurrent retries share one preparation")
        print("PASS: real SQLite two-store async load, explicit empty configuration error, mixed success/failure propagates once")
    }
}
