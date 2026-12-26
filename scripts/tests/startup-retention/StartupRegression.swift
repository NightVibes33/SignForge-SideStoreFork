import Foundation
import CoreData

enum DatabaseError: Error {
    case migrationFailed(reason: String)
}

private enum Injected: Error { case failed }
private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func inc() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

@objc(InstalledApp)
final class InstalledApp: NSManagedObject {
    @nonobjc static func fetchRequest() -> NSFetchRequest<InstalledApp> {
        NSFetchRequest<InstalledApp>(entityName: "InstalledApp")
    }
}

private final class FailingContext: NSManagedObjectContext {
    override func fetch<T>(_ request: NSFetchRequest<T>) throws -> [T] where T : NSFetchRequestResult {
        throw Injected.failed
    }
}

@main struct StartupRegression {
    static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("sidestore-startup-regression-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let model = makeModel()

        let legacy = temp.appendingPathComponent("AltStore.sqlite")
        let target = temp.appendingPathComponent("SideStore.sqlite")
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: legacy,
                                                    options: [NSSQLitePragmasOption: ["journal_mode": "WAL", "wal_autocheckpoint": "0"]])
        let original = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        original.persistentStoreCoordinator = coordinator
        try original.performAndWait {
            for n in 0..<15 {
                let row = NSEntityDescription.insertNewObject(forEntityName: "InstalledApp", into: original)
                row.setValue("existing-\(n)", forKey: "label")
            }
            try original.save()
        }
        precondition(fm.fileExists(atPath: legacy.path+"-wal"), "fixture did not create WAL")
        // Inject failure AFTER creating an actual copy of the production store.
        do {
            try LegacyDatabasePreparation.prepare(directory: temp, legacyName: "AltStore.sqlite", targetName: "SideStore.sqlite", model: model) { old, new in
                let copy = NSPersistentStoreCoordinator(managedObjectModel: model)
                try copy.replacePersistentStore(at: new, destinationOptions: nil, withPersistentStoreFrom: old, sourceOptions: nil, ofType: NSSQLiteStoreType)
                throw Injected.failed
            }
            fatalError("copy error was swallowed")
        } catch Injected.failed {}
        precondition(fm.fileExists(atPath: legacy.path) && !fm.fileExists(atPath: target.path))
        let originals = try original.performAndWait { try original.fetch(InstalledApp.fetchRequest()).count }
        precondition(originals == 15)

        // Start attempts race the delayed preflight: a single producer must finish
        // the snapshot before any caller creates/loads the new target store.
        let gate = DatabaseStartupGate()
        let preflights = Count(), loads = Count(), prepares = Count()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    try await gate.start(loadStores: {
                        preflights.inc()
                        try await Task.sleep(nanoseconds: 15_000_000)
                        precondition(!fm.fileExists(atPath: target.path))
                        try LegacyDatabasePreparation.prepare(directory: temp, legacyName: "AltStore.sqlite", targetName: "SideStore.sqlite", model: model)
                        precondition(fm.fileExists(atPath: target.path))
                        loads.inc()
                    }, prepare: {
                        prepares.inc()
                    })
                }
            }
            try await group.waitForAll()
        }
        precondition(preflights.value == 1 && loads.value == 1 && prepares.value == 1 && gate.isStarted)
        let copied = NSPersistentStoreCoordinator(managedObjectModel: model)
        let copyStore = try copied.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: target, options: nil)
        let read = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        read.persistentStoreCoordinator = copied
        let copyCount = try read.performAndWait { try read.fetch(InstalledApp.fetchRequest()).count }
        precondition(copyCount == 15)
        precondition(fm.fileExists(atPath: legacy.path))

        // A committed receipt must prevent re-importing old rows on later launches,
        // even if the previous legacy database was subsequently modified.
        try original.performAndWait {
            let row = NSEntityDescription.insertNewObject(forEntityName: "InstalledApp", into: original)
            row.setValue("legacy-later", forKey: "label")
            try original.save()
        }
        try LegacyDatabasePreparation.prepare(directory: temp, legacyName: "AltStore.sqlite", targetName: "SideStore.sqlite", model: model, copyOverride: { _,_ in fatalError("repeated old copy") })
        let unchanged = try read.performAndWait { try read.fetch(InstalledApp.fetchRequest()).count }
        precondition(unchanged == 15)
        try copied.remove(copyStore)
        try coordinator.remove(store)

        let conflict = temp.appendingPathComponent("Conflict")
        try fm.createDirectory(at: conflict, withIntermediateDirectories: false)
        let conflictingOld = conflict.appendingPathComponent("AltStore.sqlite"), conflictingNew = conflict.appendingPathComponent("SideStore.sqlite")
        try Data("old".utf8).write(to: conflictingOld)
        try Data("new".utf8).write(to: conflictingNew)
        do {
            try LegacyDatabasePreparation.prepare(directory: conflict, legacyName: "AltStore.sqlite", targetName:"SideStore.sqlite", model:model)
            fatalError("ambiguous store conflict accepted")
        } catch DatabaseError.migrationFailed {}
        let oldBytes = try Data(contentsOf: conflictingOld), newBytes = try Data(contentsOf: conflictingNew)
        precondition(oldBytes == Data("old".utf8) && newBytes == Data("new".utf8))
        print("PASS: legacy WAL records retained and copied; injected post-copy failure preserved legacy and allowed retry; 50 callers share preflight; ambiguous conflict unchanged; committed receipt prevents repeat")

        var launch = LaunchAttemptState()
        for _ in 0..<12 {
            precondition(launch.begin())
            precondition(!launch.begin())
            launch.finish(success: false)
        }
        precondition(launch.begin())
        launch.finish(success: true)
        precondition(!launch.begin())
        print("PASS: twelve consecutive visible Retry attempts run; duplicate in-flight and post-success attempts rejected")

        // Exercise the exact production installed-app throwing fetch expression
        // with an injected Core Data fetch failure and a synthetic cache sentinel.
        let cache = temp.appendingPathComponent("CachedApp")
        try Data("cache data".utf8).write(to: cache)
        let failure = FailingContext(concurrencyType: .privateQueueConcurrencyType)
        var calledPrune = false
        do {
            try failure.performAndWait {
                try exerciseReconciliationRead(failure) { _ in
                    calledPrune = true
                    try fm.removeItem(at: cache)
                }
            }
            fatalError("failed fetch produced an authoritative empty inventory")
        } catch Injected.failed {}
        let cacheBytes = try Data(contentsOf: cache)
        precondition(!calledPrune && cacheBytes == Data("cache data".utf8))
        print("PASS: failed installed-app fetch escapes before synthetic cache prune")
    }

    private static func makeModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel(), entity = NSEntityDescription(), label = NSAttributeDescription()
        entity.name = "InstalledApp"
        entity.managedObjectClassName = NSStringFromClass(InstalledApp.self)
        label.name = "label"; label.attributeType = .stringAttributeType; label.isOptional = false
        entity.properties = [label]; model.entities = [entity]
        return model
    }
}
