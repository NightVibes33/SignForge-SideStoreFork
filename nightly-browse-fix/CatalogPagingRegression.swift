import Foundation
import CoreData

// Synthetic persistent-store regression test. This exercises Core Data's
// managed-object-ID fetch, offset, sentinel, search and relationship predicate.
// Swift harness template; run test-catalog-query.py (do not run this file directly).
// These fixture types model the Core Data boundary, not the SideStore UIKit screen.
@objc(SSFixtureVersion) final class Version: NSManagedObject {
    @NSManaged var date: Date
}
@objc(SSFixtureStoreApp) final class StoreApp: NSManagedObject {
    @NSManaged var name: String
    @NSManaged var bundleIdentifier: String
    @NSManaged var sourceIdentifier: String
    @NSManaged var sortIndex: Int32
    @NSManaged var developerName: String
    @NSManaged @objc(category) var _category: String?
    @NSManaged @objc(source) var _source: NSManagedObject?
    @NSManaged @objc(latestVersion) var latestSupportedVersion: Version?
    static var visibleAppsPredicate: NSPredicate { NSPredicate(value: true) }
    static var otherCategoryPredicate: NSPredicate { NSPredicate(format: "category == nil") }
}
enum FixtureCategory: String { case games, other }
enum FixtureSorting {
    case `default`, name, developer, lastUpdated
    var isAscending: Bool { true }
}
struct FixtureController {
    let pageSize = /* @PRODUCTION_PAGE_SIZE@ */
    let pageIndex: Int
    var source: NSManagedObject?
    var category: FixtureCategory?
    var searchPredicate: NSPredicate?
    var inlineSearchPredicate: NSPredicate?
    var preferredAppSorting = FixtureSorting.name
    // @PRODUCTION_REQUEST_BUILDER@
}

// @PRODUCTION_SCROLL_CURSOR@
// @PRODUCTION_EXISTING_IDS@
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
app.name = "StoreApp"
app.managedObjectClassName = NSStringFromClass(StoreApp.self)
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
let category = attribute("category", .stringAttributeType)
category.isOptional = true
let version = NSEntityDescription()
version.name = "Version"
version.managedObjectClassName = NSStringFromClass(Version.self)
version.properties = [attribute("date", .dateAttributeType)]
let latest = NSRelationshipDescription()
latest.name = "latestVersion"
latest.destinationEntity = version
latest.minCount = 0
latest.maxCount = 1
latest.isOptional = true
app.properties.append(contentsOf: [category, attribute("developerName", .stringAttributeType),
                                   attribute("sortIndex", .integer32AttributeType), latest])
model.entities = [source, app, version]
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
            let item = NSEntityDescription.insertNewObject(forEntityName: "StoreApp", into: writer)
            let identifier = String(format: "%03d-%03d", i, j)
            item.setValue("App-" + identifier, forKey: "name")
            item.setValue("com.test." + identifier, forKey: "bundleIdentifier")
            item.setValue("S\(i)", forKey: "sourceIdentifier")
            item.setValue(s, forKey: "source")
            item.setValue("Fixture", forKey: "developerName")
            item.setValue(j, forKey: "sortIndex")
            if j == 119 { item.setValue("games", forKey: "category") }
        }
        if i % 10 == 9 { try writer.save() }
    }
    try writer.save()
    return first!.objectID
}
let reader = container.newBackgroundContext()
let liveVerifier = container.newBackgroundContext()
func fetchPage(_ index: Int, predicate: NSPredicate? = nil, filteredSource: NSManagedObjectID? = nil,
               category: FixtureCategory? = nil, inline: NSPredicate? = nil, sorting: FixtureSorting = .name) throws -> [NSManagedObjectID] {
    try reader.performAndWait {
        let sourceRow = try filteredSource.map { try reader.existingObject(with: $0) }
        let fixture = FixtureController(pageIndex: index, source: sourceRow, category: category,
                                        searchPredicate: predicate, inlineSearchPredicate: inline,
                                        preferredAppSorting: sorting)
        let request = fixture.makeFetchRequest(/* @PRODUCTION_REQUEST_ARGS@ */)
        precondition(request.resultType == .managedObjectIDResultType && !request.includesPendingChanges)
        precondition(request.fetchLimit == 49 && request.fetchOffset == index * 48)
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
let filtered = try fetchPage(0, filteredSource: sourceID)
precondition(filtered.count == 49, "Managed-object-ID source predicate should work")
let filteredTail = try fetchPage(2, filteredSource: sourceID)
precondition(filteredTail.count == 24)
let inCategory = try fetchPage(0, filteredSource: nil, category: .games, inline: NSPredicate(format: "name == %@", "App-119-119"))
precondition(inCategory == matching)
let excludedCategory = try fetchPage(0, category: .other, inline: NSPredicate(format: "name == %@", "App-119-119"))
precondition(excludedCategory.isEmpty)
let outsideSource = try fetchPage(0, filteredSource: sourceID, inline: NSPredicate(format: "name == %@", "App-119-119"))
precondition(outsideSource.isEmpty)
for sorting in [FixtureSorting.default, .developer, .lastUpdated] {
    let page = try fetchPage(0, sorting: sorting)
    precondition(page.count == 49)
}
let item = try container.viewContext.existingObject(with: matching[0])
precondition(item.value(forKey: "name") as? String == "App-119-119")

// Pin the production reader to a catalog snapshot and exercise every append.
// An earlier deletion must not shift later offset reads within the same session.
try reader.performAndWait {
    reader.reset()
    try reader.setQueryGenerationFrom(.current)
}
var cursor = CatalogScrollCursor<NSManagedObjectID>()
var seen = Set<NSManagedObjectID>()
var total = 0
var pages = 0
while let token = cursor.begin() {
    let index = cursor.nextPage
    // Fast repeated scroll callbacks cannot begin a parallel query.
    precondition(cursor.begin() == nil)
    let fetched = try fetchPage(index)
    if index == 1 {
        precondition(cursor.reject(token))
        precondition(cursor.nextPage == 1 && total == 48)
        let retry = cursor.begin()!
        precondition(cursor.accept(token, ids: fetched, hasMore: false) == nil)
        let added = cursor.accept(retry, ids: Array(fetched.prefix(48)), hasMore: fetched.count > 48)!
        precondition(added.count == 48 && seen.isDisjoint(with: added))
        seen.formUnion(added)
        total += added.count
        pages += 1
        continue
    }
    let added = cursor.accept(token, ids: Array(fetched.prefix(48)), hasMore: fetched.count > 48)!
    precondition(added.count <= 48 && seen.isDisjoint(with: added))
    seen.formUnion(added)
    total += added.count
    pages += 1
    if index == 0 {
        try writer.performAndWait {
            writer.delete(try writer.existingObject(with: added[0]))
            try writer.save()
        }
        let filtered = try liveVerifier.performAndWait {
            try existingCatalogIDs([added[2], added[0], added[1], added[2]], in: liveVerifier)
        }
        precondition(filtered == [added[2], added[1], added[2]],
                     "A fresh bounded ID query skips a deleted row without changing pinned order.")
        let noIDs = try liveVerifier.performAndWait { try existingCatalogIDs([], in: liveVerifier) }
        precondition(noIDs.isEmpty)
    }
}
precondition(total == 14_400 && pages == 300 && seen.count == 14_400)
precondition(!cursor.hasMore && cursor.begin() == nil)
try reader.performAndWait {
    reader.reset()
    try reader.setQueryGenerationFrom(.current)
}
var filteredCursor = CatalogScrollCursor<NSManagedObjectID>()
let filteredToken = filteredCursor.begin()!
let changed = try fetchPage(0, predicate: NSPredicate(format: "name == %@", "App-119-119"))
precondition(filteredCursor.accept(filteredToken, ids: changed, hasMore: false) == matching)
precondition(!filteredCursor.hasMore)
let deletedRecord = try fetchPage(0, predicate: NSPredicate(format: "name == %@", "App-000-000"))
precondition(deletedRecord.isEmpty, "Next query generation must see the committed deletion")
print("PASS: 300 actual bounded app appends through production cursor, repeated trigger, failed/retried append, stable query generation over deletion, refreshed filter, end-of-list")
print("PASS: 120 sources, 14,400 apps; bounded pages, disjoint records, last page, full-catalog search and source filtering")
