import CoreData
import Foundation

// Compile with the unmodified-from-production BaseEntity.swift. Only the application's
// logging and its unused convenience fetch protocol are stubbed for the macOS executable.
public protocol Fetchable {}
func verboseLog(_ message: @autoclosure () -> String) {}
func debugLog(_ message: @autoclosure () -> String) {}

@objc(SSArchiveAlbum) private final class Album: BaseEntity {}
@objc(SSArchiveEntry) private final class Entry: BaseEntity {}

func attr(_ name: String, _ type: NSAttributeType, optional: Bool = false) -> NSAttributeDescription {
    let a = NSAttributeDescription(); a.name = name; a.attributeType = type; a.isOptional = optional
    return a
}
func rel(_ name: String, _ dest: NSEntityDescription, many: Bool = false,
         ordered: Bool = false, cascade: Bool = false) -> NSRelationshipDescription {
    let r = NSRelationshipDescription(); r.name = name; r.destinationEntity = dest
    r.isOptional = true; r.minCount = 0; r.maxCount = many ? 0 : 1; r.isOrdered = ordered
    r.deleteRule = cascade ? .cascadeDeleteRule : .nullifyDeleteRule
    return r
}

@main struct Regression {
    static func main() throws {
        let a = NSEntityDescription(), b = NSEntityDescription()
        a.name = "Album"; a.managedObjectClassName = NSStringFromClass(Album.self)
        b.name = "Entry"; b.managedObjectClassName = NSStringFromClass(Entry.self)
        let entries = rel("entries", b, many: true, ordered: true, cascade: true), album = rel("album", a)
        let selected = rel("selected", b, many: true, ordered: true), featuredBy = rel("featuredBy", a)
        entries.inverseRelationship = album; album.inverseRelationship = entries
        selected.inverseRelationship = featuredBy; featuredBy.inverseRelationship = selected
        a.properties = [attr("identifier", .stringAttributeType), attr("homepage", .URIAttributeType),
                        attr("date", .dateAttributeType), attr("payload", .binaryDataAttributeType),
                        attr("uuid", .UUIDAttributeType), entries, selected]
        b.properties = [attr("identifier", .stringAttributeType), attr("partition", .stringAttributeType, optional: true),
                        attr("number", .integer16AttributeType), album, featuredBy]
        a.uniquenessConstraints = [["identifier"]]; b.uniquenessConstraints = [["identifier", "partition"]]
        let model = NSManagedObjectModel(); model.entities = [a,b]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) } // fixture only
        let psc = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try psc.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                       at: folder.appendingPathComponent("fixture.sqlite"), options: nil)
        let c = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        c.persistentStoreCoordinator = psc
        let fixedDate = Date(timeIntervalSince1970: 1_600_000_000)
        let url = URL(string: "https://example.invalid/a%20b/")!, uuid = UUID(), bytes = Data([0, 127, 255])
        for format in [SerializationFormat.json, .plist] {
            c.reset()
            func insert(_ entity: NSEntityDescription) -> NSManagedObject {
                NSEntityDescription.insertNewObject(forEntityName: entity.name!, into: c)
            }
            let root = insert(a) as! Album
            root.setValue("a", forKey: "identifier"); root.setValue(url, forKey: "homepage")
            root.setValue(fixedDate, forKey: "date"); root.setValue(bytes, forKey: "payload"); root.setValue(uuid, forKey: "uuid")
            let rows = ["z", "a", "m"].enumerated().map { i, id -> NSManagedObject in
                let row = insert(b); row.setValue(id, forKey: "identifier"); row.setValue(i, forKey: "number"); return row
            }
            root.setValue(NSOrderedSet(array: rows), forKey: "entries")
            root.setValue(NSOrderedSet(array: [rows[2], rows[0]]), forKey: "selected")
            let archive = root.serialize(format: format)!
            c.rollback() // discard fixture objects to test restoration into an empty context
            let wrong = insert(b); wrong.setValue("z", forKey: "identifier"); wrong.setValue("other", forKey: "partition")
            wrong.setValue(123, forKey: "number"); c.processPendingChanges()
            let restored = Album.deserialize(from: archive, format: format, context: c)!
            func ids(_ key: String) -> [String] {
                (restored.value(forKey: key) as! NSOrderedSet).array.map { ($0 as! NSManagedObject).value(forKey: "identifier") as! String }
            }
            precondition(ids("entries") == ["z", "a", "m"])
            precondition(ids("selected") == ["m", "z"])
            precondition(wrong.value(forKey: "number") as? Int == 123)
            precondition(restored.value(forKey: "homepage") as? URL == url)
            precondition(restored.value(forKey: "date") as? Date == fixedDate)
            precondition(restored.value(forKey: "uuid") as? UUID == uuid)
            precondition(restored.value(forKey: "payload") as? Data == bytes)
            // Bad nested int must not truncate or clear an otherwise valid prior ordering.
            let bad = Data(#"{"identifier":"a","entries":[{"identifier":"z","number":65536}]}"#.utf8)
            precondition(Album.deserialize(from: bad, format: .json, context: c) == nil)
            precondition(ids("entries") == ["z", "a", "m"])
            c.rollback()
        }
        print("PASS: production BaseEntity, SQLite: JSON/plist, ordering, optional composite identity, association resolution, typed attributes and no partial updates on invalid nested integer")
    }
}
