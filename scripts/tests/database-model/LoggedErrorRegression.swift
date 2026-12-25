import CoreData
import Foundation

// The production model error class and BaseEntity are compiled unmodified. The
// test-only types are the narrow app identity/UI dependencies, not persistence.
public protocol Fetchable {}
func debugLog(_ message: @autoclosure () -> String) {}
func verboseLog(_ message: @autoclosure () -> String) {}

public protocol AppProtocol {
    var name: String { get }
    var bundleIdentifier: String { get }
}
@objc(ArchiveTestStoreApp)
public class StoreApp: BaseEntity, AppProtocol {
    public var name: String { "StoreApp" }
    public var bundleIdentifier: String { "fixture.store" }
    var installedApp: InstalledApp? { nil }
}
@objc(ArchiveTestInstalledApp)
public class InstalledApp: BaseEntity, AppProtocol {
    public var name: String { "InstalledApp" }
    public var bundleIdentifier: String { "fixture.installed" }
}
@objc(ArchiveTestAppVersion)
public class AppVersion: BaseEntity, AppProtocol {
    public var name: String { "AppVersion" }
    public var bundleIdentifier: String { "fixture.version" }
    var app: StoreApp? { nil }
}
public struct AnyApp: AppProtocol {
    public let name: String
    public let bundleIdentifier: String
    let url: URL?
    let storeApp: StoreApp?
}

func attribute(_ name: String, _ type: NSAttributeType, optional: Bool = false) -> NSAttributeDescription {
    let a = NSAttributeDescription(); a.name = name; a.attributeType = type; a.isOptional = optional
    return a
}

@main struct LoggedErrorRegression {
    static func main() throws {
        let entity = NSEntityDescription()
        entity.name = "LoggedError"; entity.managedObjectClassName = NSStringFromClass(LoggedError.self)
        let userInfo = attribute("userInfo", .transformableAttributeType)
        // Uses the system secure transformer to persist a dictionary of Foundation values,
        // the same types allowed by SideStore's extended secure transformer on iOS.
        userInfo.valueTransformerName = NSValueTransformerName.secureUnarchiveFromDataTransformerName.rawValue
        userInfo.attributeValueClassName = NSStringFromClass(NSDictionary.self)
        entity.properties = [
            attribute("date", .dateAttributeType), attribute("operation", .stringAttributeType, optional: true),
            attribute("domain", .stringAttributeType), attribute("code", .integer32AttributeType),
            userInfo, attribute("appName", .stringAttributeType), attribute("appBundleID", .stringAttributeType)
        ]
        let model = NSManagedObjectModel(); model.entities = [entity]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        _ = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                               at: dir.appendingPathComponent("logs.sqlite"), options: nil)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let app = AnyApp(name: "Fixture", bundleIdentifier: "test.fixture", url: nil, storeApp: nil)
        let key = LoggedErrorCodeStorage.metadataKey
        let codes: [Int] = [Int.min, Int(Int32.min) - 1, Int(Int32.min), -5, 0, 42,
                            Int(Int32.max), Int(Int32.max) + 1, Int.max]
        var cases: [(id: NSManagedObjectID, code: Int, info: [String: Any])] = []
        for code in codes {
            for collision in [false, true] {
                var info: [String: Any] = [NSLocalizedDescriptionKey: "Fixture error", "vendor": ["key": "value"]]
                if collision {
                    info[key] = ["format": "SideStore.LoggedErrorCode/v1", "nativeCode": String(code)]
                }
                let input = NSError(domain: "FixtureVendor", code: code, userInfo: info)
                let row = LoggedError(error: input, app: app, operation: .refresh, context: context)
                try context.obtainPermanentIDs(for: [row])
                cases.append((row.objectID, code, info))
                precondition(row.code == Int32(clamping: code))
                if !collision && Int32(exactly: code) != nil {
                    precondition(NSDictionary(dictionary: row.userInfo).isEqual(to: info),
                                 "normal-sized codes must retain the existing on-disk metadata shape")
                }
            }
        }
        // Legacy rows with no storage marker or a malformed reserved key must still read.
        let legacy = NSEntityDescription.insertNewObject(forEntityName: "LoggedError", into: context) as! LoggedError
        let legacyInfo: [String: Any] = [key: ["format": "unknown", "nativeCode": "42"], "legacy": true]
        legacy.setValue("Legacy", forKey: "appName"); legacy.setValue("legacy.example", forKey: "appBundleID")
        legacy.setValue("FixtureVendor", forKey: "domain"); legacy.setValue(Date(), forKey: "date")
        legacy.setValue(Int32(23), forKey: "code"); legacy.setValue(legacyInfo, forKey: "userInfo")
        try context.obtainPermanentIDs(for: [legacy]); let legacyID = legacy.objectID
        try context.save(); context.reset()

        for item in cases {
            let row = try context.existingObject(with: item.id) as! LoggedError
            let error = row.error
            precondition(error.domain == "FixtureVendor" && error.code == item.code)
            precondition(NSDictionary(dictionary: error.userInfo).isEqual(to: item.info))
        }
        let old = try context.existingObject(with: legacyID) as! LoggedError
        precondition(old.error.code == 23)
        precondition(NSDictionary(dictionary: old.error.userInfo).isEqual(to: legacyInfo))
        print("PASS: actual production LoggedError persisted through SQLite and context reset; 18 native-width/collision cases and one legacy case")
    }
}
