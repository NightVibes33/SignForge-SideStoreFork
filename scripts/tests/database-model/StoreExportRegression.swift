import CoreData
import Foundation

// The shipping export implementation is linked verbatim. Only its app singleton is stubbed.
final class DatabaseManager {
    static let shared = DatabaseManager()
    var persistentContainer: NSPersistentContainer { fatalError("test must use its disposable fixture") }
}

private func makeModel() -> NSManagedObjectModel {
    let entity = NSEntityDescription()
    entity.name = "Mark"; entity.managedObjectClassName = "NSManagedObject"
    let pair = NSAttributeDescription()
    pair.name = "pair"; pair.attributeType = .integer32AttributeType; pair.isOptional = false
    entity.properties = [pair]
    let model = NSManagedObjectModel(); model.entities = [entity]
    return model
}

private func addPair(_ pair: Int, in writer: NSManagedObjectContext) async throws {
    try await writer.perform {
        for _ in 0..<2 {
            NSEntityDescription.insertNewObject(forEntityName: "Mark", into: writer).setValue(pair, forKey: "pair")
        }
        try writer.save()
        writer.reset()
    }
}

private func pairs(at url: URL, model: NSManagedObjectModel) throws -> [Int:Int] {
    let reader = NSPersistentStoreCoordinator(managedObjectModel: model)
    let store = try reader.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url,
                                              options: [NSReadOnlyPersistentStoreOption:true])
    let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    context.persistentStoreCoordinator = reader
    let result = try context.performAndWait {
        let rows = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Mark"))
        return rows.reduce(into: [Int:Int]()) { $0[($1.value(forKey: "pair") as! NSNumber).intValue, default: 0] += 1 }
    }
    try reader.remove(store)
    return result
}

@main struct StoreExportRegression {
    static func main() async throws {
        let fm = FileManager.default, temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let model = makeModel()
        let source = temp.appendingPathComponent("live.sqlite")
        let container = NSPersistentContainer(name: "ExportFixture", managedObjectModel: model)
        let live = try container.persistentStoreCoordinator.addPersistentStore(ofType: NSSQLiteStoreType,
                 configurationName: nil, at: source, options: [NSSQLitePragmasOption:["journal_mode":"WAL"]])
        let writer = container.newBackgroundContext(), output = temp.appendingPathComponent("exports")
        try await addPair(0, in: writer)
        let original = try await CoreDataHelper.export(container: container, to: output)
        let originalRows = try pairs(at: original, model: model)
        precondition(originalRows == [0:2])

        async let writes: Void = {
            for i in 1...80 { try await addPair(i, in: writer) }
        }()
        var outputs = Set<URL>([original])
        for _ in 0..<5 {
            let copy = try await CoreDataHelper.export(container: container, to: output)
            precondition(outputs.insert(copy).inserted)
            let rows = try pairs(at: copy, model: model)
            precondition(rows[0] == 2 && rows.values.allSatisfy { $0 == 2 }, "torn transaction in snapshot")
        }
        try await writes
        let last = try await CoreDataHelper.export(container: container, to: output)
        let finalRows = try pairs(at: last, model: model)
        let oldRows = try pairs(at: original, model: model)
        precondition(finalRows.count == 81 && finalRows.values.allSatisfy { $0 == 2 } && oldRows == originalRows)
        precondition(live.url == source && container.persistentStoreCoordinator.persistentStore(for: source) === live)

        // An unwriteable destination (ordinary file used as parent) cannot damage a prior export.
        let invalid = temp.appendingPathComponent("ordinary-file"); try Data().write(to: invalid)
        var failed = false
        do { _ = try await CoreDataHelper.export(container: container, to: invalid.appendingPathComponent("no-directory")) }
        catch { failed = true }
        precondition(failed)
        let names = try fm.contentsOfDirectory(atPath: output.path)
        precondition(names.count == 7 && !names.contains { $0.hasPrefix(".pending-") })
        let preserved = try pairs(at: original, model: model)
        precondition(preserved == originalRows)
        print("PASS: production database export; live WAL writer, complete commits, distinct frozen snapshots, original store and previous exports preserved")
    }
}
