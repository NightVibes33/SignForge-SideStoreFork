import Foundation
import CoreData

// Synthetic persistent-store regression test. This exercises Core Data's
// managed-object-ID fetch, offset, sentinel, search and relationship predicate.
let model = NSManagedObjectModel()
func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let property = NSAttributeDescription()
    property.name = name
    property.attributeType = type
    property.isOptional = false
    return property
}
let source = NSEntityDescription()
source.name = "TestSource"
source.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
source.properties = [attribute("identifier", .stringAttributeType)]
let app = NSEntityDescription()
app.name = "TestApp"
app.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
let relationship = NSRelationshipDescription()
relationship.name = "source"
relationship.destinationEntity = source
relationship.minCount = 0
relationship.maxCount = 1
relationship.deleteRule = .nullifyDeleteRule
let inverse = NSRelationshipDescription()
inverse.name = "apps"
inverse.destinationEntity = app
inverse.minCount = 0
inverse.maxCount = 0
inverse.deleteRule = .nullifyDeleteRule
inverse.inverseRelationship = relationship
relationship.inverseRelationship = inverse
source.properties.append(inverse)
app.properties = [attribute("name", .stringAttributeType), attribute("bundleIdentifier", .stringAttributeType), attribute("sourceIdentifier", .stringAttributeType), relationship]
model.entities = [source, app]
let container = NSPersistentContainer(name: "SyntheticCatalog", managedObjectModel: model)
let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
let description = NSPersistentStoreDescription(url: url)
description.shouldAddStoreAsynchronously = false
container.persistentStoreDescriptions = [description]
var loadError: Error?
container.loadPersistentStores { _, error in loadError = error }
if let error = loadError { throw error }
let writer = container.newBackgroundContext()
let sourceID: NSManagedObjectID = try writer.performAndWait {
    var first: NSManagedObject?
    for i in 0..<120 {
        let s = NSEntityDescription.insertNewObject(forEntityName: "TestSource", into: writer)
        s.setValue("S\(i)", forKey: "identifier")
        if i == 0 { first = s }
        for j in 0..<120 {
            let item = NSEntityDescription.insertNewObject(forEntityName: "TestApp", into: writer)
            let identifier = String(format: "%03d-%03d", i, j)
            item.setValue("App-" + identifier, forKey: "name")
            item.setValue("com.test." + identifier, forKey: "bundleIdentifier")
            item.setValue("S\(i)", forKey: "sourceIdentifier")
            item.setValue(s, forKey: "source")
        }
        if i % 10 == 9 { try writer.save() }
    }
    try writer.save()
    return first!.objectID
}
let reader = container.newBackgroundContext()
let pageSize = 48
func fetchPage(_ index: Int, predicate: NSPredicate? = nil) throws -> [NSManagedObjectID] {
    try reader.performAndWait {
        let request = NSFetchRequest<NSManagedObjectID>(entityName: "TestApp")
        request.resultType = .managedObjectIDResultType
        request.includesPendingChanges = false
        request.fetchLimit = pageSize + 1
        request.fetchOffset = index * pageSize
        request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true), NSSortDescriptor(key: "bundleIdentifier", ascending: true), NSSortDescriptor(key: "sourceIdentifier", ascending: true)]
        request.predicate = predicate
        return try reader.fetch(request)
    }
}
let first = try fetchPage(0)
let second = try fetchPage(1)
precondition(first.count == 49 && second.count == 49)
precondition(Set(first.prefix(48)).isDisjoint(with: Set(second.prefix(48))))
let last = try fetchPage(299)
precondition(last.count == 48)
let empty = try fetchPage(300)
precondition(empty.isEmpty)
let matching = try fetchPage(0, predicate: NSPredicate(format: "name CONTAINS[cd] %@", "119-119"))
precondition(matching.count == 1, "Search must cover catalog records beyond initial page")
let filtered = try fetchPage(0, predicate: NSPredicate(format: "source == %@", sourceID))
precondition(filtered.count == 49, "Managed-object-ID source predicate should work")
let filteredTail = try fetchPage(2, predicate: NSPredicate(format: "source == %@", sourceID))
precondition(filteredTail.count == 24)
let item = try container.viewContext.existingObject(with: matching[0])
precondition(item.value(forKey: "name") as? String == "App-119-119")
print("PASS: 120 sources, 14,400 apps; bounded pages, disjoint records, last page, full-catalog search and source filtering")
