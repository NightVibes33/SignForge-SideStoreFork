import Foundation
#if canImport(CoreData)
import CoreData
#endif

func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
    if try !condition() { fatalError(message) }
}
let epoch = Date(timeIntervalSince1970: 1_700_000_000)
func sample(_ id: String, _ name: String, _ index: Int, added: Int? = nil,
            updated: Int? = nil, count: Int? = nil) -> SourceSortSnapshot {
    SourceSortSnapshot(identifier:id,name:name,defaultIndex:index,
                       addedDate:added.map { epoch.addingTimeInterval(Double($0)) },
                       updatedDate:updated.map { epoch.addingTimeInterval(Double($0)) },
                       visibleCount:count)
}
let rows = [
    sample("d","Zeta",0,updated:90),
    sample("b","Beta",1,added:40,updated:10,count:0),
    sample("e","Alpha",2,added:10,count:-1),
    sample("c","Gamma",3,added:20,updated:50,count:15),
    sample("a","Beta",4,added:40,updated:10,count:15),
    sample("f","Omega",5,added:10,updated:50,count:5)
]
func IDs(_ option: SourceSortOption) -> [String] {
    SourceSortSnapshot.sorted(rows,by:option).map(\.identifier)
}
check(IDs(.defaultOrder) == ["d","b","e","c","a","f"], "Default modified FRC order.")
check(IDs(.nameAsc) == ["e","a","b","c","f","d"], "Ascending name order.")
check(IDs(.nameDesc) == ["d","f","c","a","b","e"], "Descending name order/ties.")
check(IDs(.added) == ["a","b","c","e","f","d"], "Added order and unknown last.")
check(IDs(.updated) == ["d","c","f","a","b","e"], "Updated order and unknown last.")
check(IDs(.mostApps) == ["a","c","f","b","e","d"], "Most apps, zero valid, invalid+nil last.")
check(IDs(.fewestApps) == ["b","f","a","c","e","d"], "Fewest apps, zero valid, invalid+nil last.")
let stress = (0..<12_000).map { i in
    sample("id.\(i)","Source \(i % 80)",i,
           added:i % 3 == 0 ? nil : i % 5,updated:i % 4 == 0 ? nil : i % 13,
           count:i % 6 == 0 ? nil : i % 11)
}
for option in SourceSortOption.allCases {
    let ordered = SourceSortSnapshot.sorted(stress,by:option)
    check(ordered.count == stress.count && Set(ordered.map(\.identifier)).count == stress.count, "Stress sort lost rows.")
    if option == .defaultOrder { check(ordered == stress, "Default order changed."); continue }
    check(ordered == SourceSortSnapshot.sorted(Array(stress.reversed()),by:option), "Sort ties depend on traversal order.")
}
let suite = "SideStore.SourceSorting.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName:suite)!
defer { defaults.removePersistentDomain(forName:suite) }
check(SourceSortOption.load(from:defaults) == .defaultOrder, "New install preference.")
for option in SourceSortOption.allCases {
    option.save(to:defaults)
    check(SourceSortOption.load(from:UserDefaults(suiteName:suite)!) == option, "Preference did not persist.")
}
defaults.set("unsupported",forKey:SourceSortOption.defaultsKey)
check(SourceSortOption.load(from:defaults) == .defaultOrder, "Invalid preference fallback.")
let ledger = SourceAddedDateLedger(defaults:defaults)
check(ledger.snapshot().isEmpty && ledger.snapshot()["legacy"] == nil, "Fabricated preexisting date.")
check(ledger.recordCommittedAdd("new",at:epoch), "New source date not recorded.")
check(SourceAddedDateLedger(defaults:UserDefaults(suiteName:suite)!).snapshot()["new"] == epoch, "Date lost after relaunch.")
check(!ledger.recordCommittedAdd("new",at:epoch), "Repeated same event not idempotent.")
check(!ledger.recordCommittedRemoval("untracked"), "Unknown removal should be no-op.")
check(ledger.recordCommittedRemoval("new") && ledger.snapshot()["new"] == nil, "Removed source date retained.")
let readd = epoch.addingTimeInterval(60)
check(ledger.recordCommittedAdd("new",at:readd) && ledger.snapshot()["new"] == readd, "Re-add did not use real new date.")
_ = ledger.recordCommittedAdd("old",at:epoch)
check(ledger.prune(toIdentifiers:["new","legacy"]) && ledger.snapshot() == ["new":readd],
      "Pruning stale records invented or discarded wrong dates.")
check(!ledger.prune(toIdentifiers:["new","legacy"]), "Unchanged inventory should not rewrite.")
DispatchQueue.concurrentPerform(iterations:128) { i in
    _ = ledger.recordCommittedAdd("parallel.\(i)",at:epoch.addingTimeInterval(Double(i)))
}
check(ledger.snapshot().count == 129, "Concurrent timestamp changes lost records.")
defaults.set(["valid":epoch,"invalid":"not a date"],forKey:SourceAddedDateLedger.defaultsKey)
check(ledger.snapshot() == ["valid":epoch], "Invalid data became fabricated date.")

let app = try String(contentsOfFile:"AltStore/Managing Apps/AppManager.swift",encoding:.utf8)
guard let add = app.range(of:"func add(@AsyncManaged"), let remove = app.range(of:"func remove(@AsyncManaged"),
      let after = app.range(of:"@discardableResult",range:remove.upperBound..<app.endIndex)
else { fatalError("Missing source operation definitions.") }
let addBody = app[add.lowerBound..<remove.lowerBound], removeBody = app[remove.lowerBound..<after.lowerBound]
guard let insertGuard = addBody.range(of:"let wasInserted = resolvedSource.isInserted"),let addSave = addBody.range(of:"try context.save()"),
      let addRecord = addBody.range(of:"SourceAddedDates.recordCommittedAdd(sourceID)"),
      let removeSave = removeBody.range(of:"try context.save()"), let removeRecord = removeBody.range(of:"SourceAddedDates.recordCommittedRemoval(sourceID)")
else { fatalError("Missing committed-source lifecycle hook.") }
check(insertGuard.lowerBound < addSave.lowerBound && addSave.lowerBound < addRecord.lowerBound &&
      removeSave.lowerBound < removeRecord.lowerBound, "Timestamp must follow successful commit, never preview.")
check(app.components(separatedBy:"SourceAddedDates.recordCommittedAdd").count == 2 &&
      app.components(separatedBy:"SourceAddedDates.recordCommittedRemoval").count == 2, "Unexpected refresh timestamp hook.")

#if canImport(CoreData)
// Test the production Core Data child->parent path's insertion guard with a
// minimal disposable model. A child save only stages a parent insertion;
// the parent save is the point at which the row becomes persisted.
let entity = NSEntityDescription()
entity.name = "FixtureSource"; entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
let identifier = NSAttributeDescription()
identifier.name = "identifier"; identifier.attributeType = .stringAttributeType; identifier.isOptional = false
entity.properties = [identifier]
let model = NSManagedObjectModel(); model.entities = [entity]
let coordinator = NSPersistentStoreCoordinator(managedObjectModel:model)
_ = try coordinator.addPersistentStore(ofType:NSInMemoryStoreType,configurationName:nil,at:nil,options:nil)
let parent = NSManagedObjectContext(concurrencyType:.privateQueueConcurrencyType); parent.persistentStoreCoordinator = coordinator
let child = NSManagedObjectContext(concurrencyType:.privateQueueConcurrencyType); child.parent = parent
let request = NSFetchRequest<NSManagedObject>(entityName:"FixtureSource")
func fixtureCount() throws -> Int {
    let reader = NSManagedObjectContext(concurrencyType:.privateQueueConcurrencyType)
    reader.persistentStoreCoordinator = coordinator
    return try reader.performAndWait { try reader.count(for:request) }
}
try child.performAndWait {
    let row = NSEntityDescription.insertNewObject(forEntityName:"FixtureSource",into:child)
    row.setValue("test-source",forKey:"identifier")
    try child.save()
}
try check(fixtureCount() == 0,"Preview child save unexpectedly persisted.")
try parent.performAndWait {
    let row = try parent.fetch(request).first!
    check(row.isInserted,"Parent insertion guard failed before commit.")
    try parent.save()
    check(!row.isInserted,"Persisted source still marked inserted.")
}
try check(fixtureCount() == 1,"Parent source save failed.")
#endif

print("PASS: all source sort options, nil-last and stable ties, 12,000-row stress, persistent preference and added ledger, committed add/remove hooks")
