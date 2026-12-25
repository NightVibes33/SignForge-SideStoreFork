//
//  LoggedError.swift
//  AltStore
//
//  Created by Riley Testut on 9/6/22.
//  Copyright © 2022 Riley Testut. All rights reserved.
//

import CoreData

extension LoggedError
{
    public enum Operation: String
    {
        case install
        case resign
        case update
        case refresh
        case activate
        case deactivate
        case backup
        case restore
        case remove
        case enableJIT
    }
}

@objc(LoggedError)
public class LoggedError: BaseEntity
{
    /* Properties */
    @NSManaged public private(set) var date: Date
    
    @nonobjc public var operation: Operation? {
        guard let rawOperation = self._operation else { return nil }
        
        let operation = Operation(rawValue: rawOperation)
        return operation
    }
    @NSManaged @objc(operation) private var _operation: String?
    
    @NSManaged public private(set) var domain: String
    @NSManaged public private(set) var code: Int32
    @NSManaged public private(set) var userInfo: [String: Any]
    
    @NSManaged public private(set) var appName: String
    @NSManaged public private(set) var appBundleID: String
    
    /* Relationships */
    @NSManaged public private(set) var storeApp: StoreApp?
    @NSManaged public private(set) var installedApp: InstalledApp?
    
    private static let dateFormatter: DateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .long
        dateFormatter.timeStyle = .none
        return dateFormatter
    }()
    
    private override init(entity: NSEntityDescription, insertInto context: NSManagedObjectContext?)
    {
        super.init(entity: entity, insertInto: context)
    }
    
    public init(error: Error, app: AppProtocol, date: Date = Date(), operation: Operation? = nil, context: NSManagedObjectContext)
    {
        super.init(entity: LoggedError.entity(), insertInto: context)
        
        self.date = date
        self._operation = operation?.rawValue
        
        let nsError = error as NSError
        
        self.domain = nsError.domain
        let storage = LoggedErrorCodeStorage.encode(code: nsError.code, userInfo: nsError.userInfo)
        self.code = storage.code
        self.userInfo = storage.userInfo
        
        self.appName = app.name
        self.appBundleID = app.bundleIdentifier
        
        switch app
        {
        case let storeApp as StoreApp: self.storeApp = storeApp
        case let installedApp as InstalledApp: self.installedApp = installedApp
        case let appVersion as AppVersion:
            if let installedApp = appVersion.app?.installedApp
            {
                self.installedApp = installedApp
            }
            else
            {
                self.storeApp = appVersion.app
            }
        
        default: break
        }
    }
}

public extension LoggedError
{
    var app: AppProtocol {
        // `as AppProtocol` needed to fix "cannot convert AnyApp to StoreApp" compiler error with Xcode 14.
        let app = self.installedApp ?? self.storeApp ?? AnyApp(name: self.appName, bundleIdentifier: self.appBundleID, url: nil, storeApp: nil) as AppProtocol
        return app
    }
    
    var error: NSError {
        let storage = LoggedErrorCodeStorage.decode(code: self.code, userInfo: self.userInfo)
        let nsError = NSError(domain: self.domain, code: storage.code, userInfo: storage.userInfo)
        return nsError
    }
    
    @objc
    var localizedDateString: String {
        let localizedDateString = LoggedError.dateFormatter.string(from: self.date)
        return localizedDateString
    }
    
    var localizedFailure: String? {
        guard let operation = self.operation else { return nil }
        switch operation
        {
        case .install: return String(format: NSLocalizedString("Install %@ Failed", comment: ""), self.appName)
        case .resign: return String(format: NSLocalizedString("Resign %@ Failed", comment: ""), self.appName)
        case .update: return String(format: NSLocalizedString("Update %@ Failed", comment: ""), self.appName)
        case .refresh: return String(format: NSLocalizedString("Refresh %@ Failed", comment: ""), self.appName)
        case .activate: return String(format: NSLocalizedString("Activate %@ Failed", comment: ""), self.appName)
        case .deactivate: return String(format: NSLocalizedString("Deactivate %@ Failed", comment: ""), self.appName)
        case .backup: return String(format: NSLocalizedString("Backup %@ Failed", comment: ""), self.appName)
        case .restore: return String(format: NSLocalizedString("Restore %@ Failed", comment: ""), self.appName)
        case .remove: return String(format: NSLocalizedString("Remove %@ Failed", comment: ""), self.appName)
        case .enableJIT: return String(format: NSLocalizedString("Enable JIT for %@ Failed", comment: ""), self.appName)
        }
    }
}

public extension LoggedError
{
    @nonobjc class func fetchRequest() -> NSFetchRequest<LoggedError>
    {
        return NSFetchRequest<LoggedError>(entityName: "LoggedError")
    }
}

// The existing Core Data model stores a signed 32-bit integer, but NSError uses Int.
// Keep the old column compatible and store the exact native value as decimal text
// in the already-present secure userInfo dictionary. Ordinary error metadata is
// unchanged; preserve any value that occupied our reserved key.
enum LoggedErrorCodeStorage {
    static let metadataKey = "io.sidestore.loggedError.codeStorage"
    private static let format = "SideStore.LoggedErrorCode/v1"

    static func encode(code: Int, userInfo: [String: Any]) -> (code: Int32, userInfo: [String: Any]) {
        let storedCode = Int32(clamping: code)
        guard Int32(exactly: code) == nil || userInfo[metadataKey] != nil else {
            return (storedCode, userInfo)
        }

        var info = userInfo
        var metadata: [String: Any] = ["format": format, "nativeCode": String(code)]
        if let previousValue = info[metadataKey] {
            metadata["previousValue"] = previousValue
        }
        info[metadataKey] = metadata
        return (storedCode, info)
    }

    static func decode(code: Int32, userInfo: [String: Any]) -> (code: Int, userInfo: [String: Any]) {
        let fallback = (Int(code), userInfo)
        guard let metadata = userInfo[metadataKey] as? [String: Any],
              metadata["format"] as? String == format,
              let nativeCode = metadata["nativeCode"] as? String,
              let exactCode = Int(nativeCode), String(exactCode) == nativeCode,
              Int32(clamping: exactCode) == code else { return fallback }
        let previousValue = metadata["previousValue"]
        guard metadata.count == (previousValue == nil ? 2 : 3),
              Int32(exactly: exactCode) == nil || previousValue != nil else { return fallback }

        var info = userInfo
        info[metadataKey] = previousValue
        return (exactCode, info)
    }
}
