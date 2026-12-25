import CoreData
import Foundation

private func expect(_ ok: Bool, _ message: String) {
    if !ok { fatalError(message) }
}
private struct Marker { let value: String; let payload: String }
private final class SaveStats: @unchecked Sendable {
    var maxDirty = 0, saves = 0, changed = 0
}
private func read(_ entity: String, _ context: NSManagedObjectContext) throws -> [Int: Marker] {
    let q = NSFetchRequest<NSDictionary>(entityName: entity)
    q.resultType = .dictionaryResultType
    q.propertiesToFetch = ["rowID", "featuredSortID", "payload"]
    var result: [Int: Marker] = [:]
    for row in try context.fetch(q) {
        let id = (row["rowID"] as! NSNumber).intValue
        result[id] = Marker(value: row["featuredSortID"] as! String, payload: row["payload"] as! String)
    }
    return result
}
@main struct LaunchCatalogRegression {
    static func main() throws {
        let model = NSManagedObjectModel()
        model.entities = ["Source", "StoreApp"].map { name in
            let e = NSEntityDescription()
            e.name = name; e.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
            e.properties = [("rowID", NSAttributeType.integer64AttributeType),
                            ("featuredSortID", .stringAttributeType), ("payload", .stringAttributeType)].map { key, type in
                let a = NSAttributeDescription(); a.name = key; a.attributeType = type; a.isOptional = false; return a
            }
            return e
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: dir.appendingPathComponent("db.sqlite"), options: nil)
        let ctx = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        ctx.persistentStoreCoordinator = coordinator
        ctx.undoManager = nil
        try ctx.performAndWait {
            // Empty catalogs should not create transactions.
            try FeaturedOrderWriter.randomize(entity: "StoreApp", in: ctx)
            for (entity, count) in [("Source", 120), ("StoreApp", 14_400)] {
                for id in 0..<count {
                    let row = NSEntityDescription.insertNewObject(forEntityName: entity, into: ctx)
                    row.setValue(id, forKey:"rowID"); row.setValue("initial", forKey:"featuredSortID")
                    row.setValue("metadata-\(id)", forKey:"payload")
                    if id % 384 == 383 { try ctx.save(); ctx.reset() }
                }
                if ctx.hasChanges { try ctx.save(); ctx.reset() }
            }
            let stats = SaveStats()
            let token = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextWillSave, object: ctx, queue: nil) { _ in
                let count = ctx.updatedObjects.count
                stats.maxDirty = max(stats.maxDirty, count); stats.saves += 1; stats.changed += count
            }
            defer { NotificationCenter.default.removeObserver(token) }
            // Historical V6 operation: a single full object fetch/update/save per entity.
            let start = ProcessInfo.processInfo.systemUptime
            for entity in ["Source", "StoreApp"] {
                let q = NSFetchRequest<NSManagedObject>(entityName: entity)
                for row in try ctx.fetch(q) { row.setValue(UUID().uuidString, forKey:"featuredSortID") }
                try ctx.save(); ctx.reset()
            }
            let baseline = ProcessInfo.processInfo.systemUptime-start
            expect(stats.maxDirty == 14_400 && stats.changed == 14_520 && stats.saves == 2, "fixture failed to expose old transaction")
            let oldRows = try ["Source","StoreApp"].map { try read($0,ctx) }
            stats.maxDirty = 0; stats.saves = 0; stats.changed = 0
            let newStart = ProcessInfo.processInfo.systemUptime
            for entity in ["Source", "StoreApp"] { try FeaturedOrderWriter.randomize(entity: entity, in: ctx) }
            let revised = ProcessInfo.processInfo.systemUptime-newStart
            expect(stats.maxDirty <= FeaturedOrderWriter.pageSize && stats.maxDirty > 0 && stats.changed == 14_520, "unbounded write set or missing row")
            for (i, entity) in ["Source", "StoreApp"].enumerated() {
                let rows = try read(entity,ctx)
                expect(rows.keys == oldRows[i].keys, "row membership changed")
                expect(Set(rows.values.map(\.value)).count == rows.count, "nonunique output")
                for (id, row) in rows {
                    expect(UUID(uuidString: row.value) != nil && oldRows[i][id]?.value != row.value && row.payload == oldRows[i][id]?.payload, "shuffle/data regression")
                }
            }
            print("PASS: 120 sources / 14400 apps; fresh IDs for all 14520 unchanged records, 14400 -> \(stats.maxDirty) maximum dirty objects in one save, 2 -> \(stats.saves) transactions. Host elapsed seconds (informational, not iPhone startup timing): baseline=\(baseline), revised=\(revised)")
        }
    }
}
