import CoreData
import Foundation

// Investigation, not a claim about all Core Data versions. Log only shape/count
// of callbacks from a disposable store. No production records or identifiers.
private final class ProbePolicy: NSMergePolicy {
    var batches: [(pending: Int, existing: Int)] = []

    override func resolve(constraintConflicts conflicts: [NSConstraintConflict]) throws {
        let pending = conflicts.filter { $0.databaseObject == nil }.count
        batches.append((pending, conflicts.count - pending))
        try super.resolve(constraintConflicts: conflicts)
    }
}

func insert(_ id: String, into context: NSManagedObjectContext, entity: String = "Item") {
    let row = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
    row.setValue(id, forKey: "id")
}

@main struct Probe {
    static func main() throws {
        let model = NSManagedObjectModel()
        model.entities = ["Item", "Other"].map { name in
            let e = NSEntityDescription()
            e.name = name; e.managedObjectClassName = "NSManagedObject"
            let a = NSAttributeDescription(); a.name = "id"; a.attributeType = .stringAttributeType
            e.properties = [a]; e.uniquenessConstraints = [["id"]]
            return e
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for scenario in 0..<3 {
            let psc = NSPersistentStoreCoordinator(managedObjectModel: model)
            _ = try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                          at: dir.appendingPathComponent("\(scenario).sqlite"), options: nil)
            let seed = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            seed.persistentStoreCoordinator = psc
            insert("saved", into: seed)
            try seed.save(); seed.reset()

            let writer = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
            writer.persistentStoreCoordinator = psc
            let policy = ProbePolicy(merge: .mergeByPropertyObjectTrumpMergePolicyType)
            writer.mergePolicy = policy

            switch scenario {
            case 0:
                // Separate identity conflicts, within one entity.
                insert("saved", into: writer)
                insert("pending", into: writer); insert("pending", into: writer)
            case 1:
                // Two inserted objects both collide with the same persisted identity.
                insert("saved", into: writer); insert("saved", into: writer)
            default:
                // Separate pending and persisted conflicts across two entities.
                insert("saved", into: writer)
                insert("pending", into: writer, entity: "Other"); insert("pending", into: writer, entity: "Other")
            }
            try writer.save()
            let observedPending = policy.batches.reduce(0) { $0 + $1.pending }
            let observedExisting = policy.batches.reduce(0) { $0 + $1.existing }
            let mixed = policy.batches.filter { $0.pending > 0 && $0.existing > 0 }.count
            print("Core Data callback probe \(scenario): batches=\(policy.batches.count), pending=\(observedPending), existing=\(observedExisting), mixed=\(mixed)")
            let items = try writer.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: "Item"))
            let others = try writer.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: "Other"))
            precondition(items == (scenario == 0 ? 2 : 1) && others == (scenario == 2 ? 1 : 0),
                         "fixture save did not consolidate duplicate identities")
            if observedPending == 0 || observedExisting == 0 {
                print("Probe: not both conflict kinds were exposed in scenario \(scenario); no grouping conclusion for it.")
            }
            writer.reset()
        }
        print("Probe completed; observed mixed counts apply only to this toolchain and these save scenarios.")
    }
}
