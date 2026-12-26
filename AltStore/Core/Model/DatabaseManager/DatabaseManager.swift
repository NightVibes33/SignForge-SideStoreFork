//
//  DatabaseManager.swift
//  AltStore
//
//  Created by Riley Testut on 5/20/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

import CoreData

import SideSign

extension CFNotificationName
{
    fileprivate static let willMigrateDatabase = CFNotificationName("com.rileytestut.AltStore.WillMigrateDatabase" as CFString)
}

private let ReceivedWillMigrateDatabaseNotification: @convention(c) (CFNotificationCenter?, UnsafeMutableRawPointer?, CFNotificationName?, UnsafeRawPointer?, CFDictionary?) -> Void = { (center, observer, name, object, userInfo) in
    DatabaseManager.shared.receivedWillMigrateDatabaseNotification()
}

public class DatabaseManager: @unchecked Sendable
{
    public static private(set) var shared = DatabaseManager()
    
    public let persistentContainer: PersistentContainer
    
    private let startupGate = DatabaseStartupGate()
    public var isStarted: Bool { self.startupGate.isStarted }

    private let coordinator = NSFileCoordinator()
    private let coordinatorQueue = OperationQueue()
    
    private var ignoreWillMigrateDatabaseNotification = false

    // This Darwin callback addresses DatabaseManager.shared, not a particular
    // instance. Database recreation must not register another callback that
    // consumes the same self-migration suppression flag a second time.
    private static let migrationObserverToken: NSObject = {
        let token = NSObject()
        let observer = Unmanaged.passUnretained(token).toOpaque()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), observer, ReceivedWillMigrateDatabaseNotification, CFNotificationName.willMigrateDatabase.rawValue, nil, .deliverImmediately)
        return token
    }()

    private init()
    {
        self.persistentContainer = PersistentContainer(name: AppConstants.Database.name, bundle: Bundle(for: DatabaseManager.self))
        self.persistentContainer.preferredMergePolicy = MergePolicy()
        
        _ = Self.migrationObserverToken
    }
    
    public class func deleteDatabase() -> Bool
    {
        // delete existing database and start fresh if required
        do {
            let container = Self.shared.persistentContainer
            
            var databaseStore = container.persistentStoreCoordinator.persistentStores.first
            let databaseStoreURL = databaseStore?.url ?? PersistentContainer.defaultDirectoryURL().appendingPathComponent(AppConstants.Database.fileName)
            
            // Reset the managed object context
            Self.shared.persistentContainer.viewContext.reset()

            // Remove all existing persistent stores
            for store in Self.shared.persistentContainer.persistentStoreCoordinator.persistentStores {
                try? Self.shared.persistentContainer.persistentStoreCoordinator.remove(store)
            }

            // Now destroy the persistent store
            if FileManager.default.fileExists(atPath: databaseStoreURL.path) {
                try Self.shared.persistentContainer.persistentStoreCoordinator.destroyPersistentStore(
                    at: databaseStoreURL,
                    ofType: NSSQLiteStoreType,
                    options: nil
                )
                try? FileManager.default.removeItem(at: databaseStoreURL)
            }
                
            debugLog("\nDatabase Delete: SUCCEEDED\n")
            return true
        } catch {
            debugLog("\nDatabase Delete request FAILED: \(error)\n")
            return false
        }
    }
    
    public class func recreateDatabase() {
        // Try to perform delete if one exists
        _ = Self.deleteDatabase()
        
        // create new instance and load persistence store
        Self.shared = DatabaseManager()
    }

    public func start() async throws
    {
        try await self.startupGate.start(
            loadStores: { try await self.loadDatabaseStores() },
            prepare: { try await self.prepareDatabase() }
        )
    }


    private func loadDatabaseStores() async throws
    {
        // Every caller (launch UI, background fetch, extensions and retries) must
        // finish the filename preflight before Core Data can create a new store.
        #if !os(tvOS)
        if FileManager.default.altstoreSharedDirectory != nil {
            try LegacyDatabasePreparation.prepare(directory: PersistentContainer.defaultDirectoryURL(),
                                                   legacyName: AppConstants.Database.legacyFileName,
                                                   targetName: AppConstants.Database.fileName,
                                                   model: self.persistentContainer.managedObjectModel)
        }
        #else
        try LegacyDatabasePreparation.prepare(directory: PersistentContainer.defaultDirectoryURL(),
                                               legacyName: AppConstants.Database.legacyFileName,
                                               targetName: AppConstants.Database.fileName,
                                               model: self.persistentContainer.managedObjectModel)
        #endif

        if self.persistentContainer.isMigrationRequired
        {
            // Quit any other running AltStore processes to prevent concurrent database access during and after migration.
            self.ignoreWillMigrateDatabaseNotification = true
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), .willMigrateDatabase, nil, nil, true)
        }

        try await self.persistentContainer.loadPersistentStores()
    }

    public func purgeLoggedErrors(before date: Date? = nil) async throws
    {
        try await self.persistentContainer.performBackgroundTask { context in
            let predicate = date.map { NSPredicate(format: "%K <= %@", #keyPath(LoggedError.date), $0 as NSDate) }
            let loggedErrors = LoggedError.all(satisfying: predicate, in: context, requestProperties: [\.returnsObjectsAsFaults: true])
            loggedErrors.forEach { context.delete($0) }
            try context.save()
        }
    }

    
    public func updateFeaturedSortIDs() async
    {
        // The order is still freshly randomized on every explicit shuffle and startup.
        // Only IDs span the full catalog; no save dirties more than one bounded page.
        let context = self.persistentContainer.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context.undoManager = nil
        // A disposable writer doesn't consume incoming change notifications.
        context.automaticallyMergesChangesFromParent = false
        await context.performAsync {
            for entity in ["Source", "StoreApp"] {
                do {
                    try FeaturedOrderWriter.randomize(entity: entity, in: context)
                } catch {
                    context.reset()
                    debugLog("Failed to update featured order for \(entity). \(error.localizedDescription)")
                }
            }
        }
    }


    public var viewContext: NSManagedObjectContext {
        return self.persistentContainer.viewContext
    }
    
    public func activeAccount(in context: NSManagedObjectContext) -> Account?
    {
        let predicate = NSPredicate(format: "%K == YES", #keyPath(Account.isActiveAccount))
        
        let activeAccount = Account.first(satisfying: predicate, in: context)
        return activeAccount
    }
    
    public func activeTeam(in context: NSManagedObjectContext) -> Team?
    {
        let predicate = NSPredicate(format: "%K == YES", #keyPath(Team.isActiveTeam))
        
        let activeTeam = Team.first(satisfying: predicate, in: context)
        return activeTeam
    }

    private func prepareDatabase() async throws
    {
        guard !Bundle.isAppExtension() else { return }
        
        let context = self.persistentContainer.newBackgroundContext()
        try await context.perform {
            guard let localAppBundle = ALTApplication(fileURL: Bundle.Info.activeBundleURL) else { throw ALTError(.invalidApp) }
            
            #if !targetEnvironment(simulator)
            guard localAppBundle.provisioningProfile != nil else {
                throw ALTError(.invalidApp)
            }
            #endif
            
            let altStoreSource: Source
            
            if let source = Source.first(satisfying: NSPredicate(format: "%K == %@", #keyPath(Source.identifier), Source.altStoreIdentifier), in: context)
            {
                altStoreSource = source
            }
            else
            {
                altStoreSource = Source.makeAltStoreSource(in: context)
            }
            
            // Make sure to always update source URL to be current.
            try altStoreSource.setSourceURL(Source.altStoreSourceURL)
            
            let storeApp: StoreApp
            
            if let app = StoreApp.first(satisfying: NSPredicate(format: "%K == %@ AND %K == %@", #keyPath(StoreApp.bundleIdentifier), StoreApp.altstoreAppID, #keyPath(StoreApp.sourceIdentifier), altStoreSource.identifier), in: context)
            {
                storeApp = app
            }
            else
            {
                storeApp = StoreApp.makeAltStoreApp(version: localAppBundle.version, buildVersion: nil, in: context)
                storeApp.source = altStoreSource
            }
                        
            let serialNumber = CertificateManager.shared.getSigningCertificate(at: Bundle.Info.activeBundleURL)?.serialNumber
            
            let installedApp: InstalledApp
            
            if let app = storeApp.installedApp
            {
                installedApp = app
            }
            else
            {
                //TODO: Support build versions.
                // For backwards compatibility reasons, we cannot use localApp's buildVersion as storeBuildVersion,
                // or else the latest update will _always_ be considered new because we don't use buildVersions in our source (yet).
                installedApp = try InstalledApp(
                    resignedAppBundle: localAppBundle,
                    originalBundleIdentifier: StoreApp.altstoreAppID,
                    certificateSerialNumber: serialNumber,
                    storeBuildVersion: nil,
                    context: context
                )
                
                // figure out if the current AltStoreApp is signed with "Use Main Profie" option
                // by checking if the first extension's entitlement's application-identifier matches current one
                repeat {
                    guard let pluginURL = Bundle.main.builtInPlugInsURL else {
                        installedApp.useMainProfile = true
                        break
                    }
                    guard let pluginFolders = try? FileManager.default.contentsOfDirectory(at: pluginURL, includingPropertiesForKeys: nil) else {
                        installedApp.useMainProfile = true
                        break
                    }
                    
                    guard let pluginFolder = pluginFolders.first, let altPluginAppBundle = ALTApplication(fileURL: pluginFolder) else {
                        installedApp.useMainProfile = true
                        break
                    }
                    
                    let entitlements = altPluginAppBundle.entitlements
                    guard let appId = entitlements[ALTEntitlement.applicationIdentifier] as? String else {
                        installedApp.useMainProfile = false
                        debugLog("no ALTEntitlementApplicationIdentifier???")
                        break
                    }
                    
                    if appId.hasSuffix(Bundle.Info.activeBundleIdentifier) {
                        installedApp.useMainProfile = true
                    } else {
                        installedApp.useMainProfile = false
                    }
                    
                    
                } while(false)
                
                installedApp.storeApp = storeApp
                // Persist the release track for newly created self-app entries
                if installedApp.releaseTrack == nil,
                   let trackEntity = storeApp.latestSupportedVersion?.releaseTrack {
                    installedApp.releaseTrack = trackEntity
                }
            }
            
            /* App Extensions */
            var installedExtensions = Set<InstalledExtension>()
            
            for appExtension in localAppBundle.appExtensions
            {
                let resignedBundleID = appExtension.bundleIdentifier
                let originalBundleID = resignedBundleID.replacingOccurrences(of: localAppBundle.bundleIdentifier, with: StoreApp.altstoreAppID)
                
                let installedExtension: InstalledExtension
                
                if let appExtension = installedApp.appExtensions.first(where: { $0.bundleIdentifier == originalBundleID })
                {
                    installedExtension = appExtension
                }
                else
                {
                    installedExtension = try InstalledExtension(resignedAppExtensionBundle: appExtension, originalBundleIdentifier: originalBundleID, context: context)
                }
                
                installedExtension.update(resignedAppExtensionBundle: appExtension)
                
                installedExtensions.insert(installedExtension)
            }
            
            installedApp.appExtensions = installedExtensions
            
            let bundleURL = Bundle.Info.activeBundleURL
            let altstoreAppID = StoreApp.altstoreAppID
            let extensionBundleIDMap = installedExtensions.reduce(into: [String: String]()) { dict, ext in
                dict[ext.resignedBundleIdentifier] = ext.bundleIdentifier
            }
            
            FileManager.default.prepareTemporaryURL { temporaryFileURL in
                do {
                    try FileManager.default.copyItem(at: bundleURL, to: temporaryFileURL)
                    
                    guard let tempAppBundle = ALTApplication(fileURL: temporaryFileURL) else { throw ALTError(.invalidApp) }
                    try tempAppBundle.updateInfoPlist(with: [kCFBundleIdentifierKey as String: altstoreAppID])
                    
                    for appExtension in tempAppBundle.appExtensions {
                        guard let originalBundleID = extensionBundleIDMap[appExtension.bundleIdentifier] else { throw ALTError(.invalidApp) }
                        try appExtension.updateInfoPlist(with: [kCFBundleIdentifierKey as String: originalBundleID])
                    }
                    
                    let (signature, _) = try CacheAppOperation.cachePayload(for: temporaryFileURL)
                    installedApp.appBundleFingerprint = signature
                } catch {
                    debugLog("Failed to cache SideStore app bundle: \(error)")
                }
            }
            
            let cachedRefreshedDate = installedApp.refreshedDate
            let cachedExpirationDate = installedApp.expirationDate
                        
            // Must go after comparing versions to see if we need to update our cached AltStore app bundle.
            self.reconcileSelfFromSelfBinary(installedApp: installedApp, localAppBundle: localAppBundle, serialNumber: serialNumber)
            
            if installedApp.refreshedDate < cachedRefreshedDate
            {
                // Embedded provisioning profile has a creation date older than our refreshed date.
                // This most likely means we've refreshed the app since then, and profile is now outdated,
                // so use cached dates instead (i.e. not the dates updated from provisioning profile).
                
                installedApp.refreshedDate = cachedRefreshedDate
                installedApp.expirationDate = cachedExpirationDate
            }
            
            try context.save()
        }
        
        await self.updateFeaturedSortIDs()
    }
    
    private func reconcileSelfFromSelfBinary(installedApp: InstalledApp, localAppBundle: ALTApplication, serialNumber: String?) {
        debugLog("[DatabaseManager] reconcileSelfFromSelfBinary: Started for '\(localAppBundle.name)' (\(localAppBundle.bundleIdentifier)).")
        var binaryCertSerial: String? = nil
        defer {
            debugLog("""
            [DatabaseManager] reconcileSelfFromSelfBinary: Completed
              • name: '\(installedApp.name)'
              • bundleID: '\(installedApp.bundleIdentifier)'
              • version: '\(installedApp.version)'
              • buildVersion: '\(installedApp.buildVersion)'
              • refreshedDate: \(installedApp.refreshedDate)
              • expirationDate: \(installedApp.expirationDate)
              • installCertSerial: '\(installedApp.certificateSerialNumber ?? "nil")'
              • binaryCertSerial: '\(binaryCertSerial ?? "nil")'
              • binaryCertStatus: \(installedApp.certificateStatus)
            
            """)
        }
        
        installedApp.name = localAppBundle.name
        installedApp.resignedBundleIdentifier = localAppBundle.bundleIdentifier
        installedApp.version = localAppBundle.version
        installedApp.buildVersion = localAppBundle.buildVersion
        
        var status: CertificateStatus = .valid(isCrossSigned: false)
        if let binaryCert = CertificateManager.shared.getSigningCertificate(at: localAppBundle.fileURL) {
            binaryCertSerial = binaryCert.serialNumber
            CertificateManager.shared.saveX509Certificate(binaryCert)
            if binaryCert.expiryDate <= Date() {
                status = .expired
            }
        }
        
        let effectiveSerial = binaryCertSerial ?? serialNumber
        installedApp.certificateSerialNumber = effectiveSerial
        
        let activeKeychainSerial = CertificateManager.shared.activeCertificate?.serialNumber
        let isCross = (activeKeychainSerial != nil && !activeKeychainSerial!.isEmpty && effectiveSerial != nil && effectiveSerial != activeKeychainSerial)
        if case .valid = status {
            status = .valid(isCrossSigned: isCross)
        }
        installedApp.certificateStatus = status
        
        if let provisioningProfile = localAppBundle.provisioningProfile {
            installedApp.refreshedDate = provisioningProfile.creationDate
            installedApp.expirationDate = provisioningProfile.expirationDate
        }
    }
    
    fileprivate func receivedWillMigrateDatabaseNotification()
    {
        defer { self.ignoreWillMigrateDatabaseNotification = false }

        // Ignore notifications sent by the current process.
        guard !self.ignoreWillMigrateDatabaseNotification else { return }

        exit(104)
    }
}

// MARK: - Featured order writer
/// Run only on the queue of a dedicated disposable context; resetting is intentional.
enum FeaturedOrderWriter {
    static let pageSize = 384

    static func randomize(entity: String, in context: NSManagedObjectContext) throws {
        precondition(!context.hasChanges)
        let snapshot = NSFetchRequest<NSManagedObjectID>(entityName: entity)
        snapshot.resultType = .managedObjectIDResultType
        snapshot.includesPropertyValues = false
        snapshot.includesPendingChanges = false
        let ids = try context.fetch(snapshot)
        for offset in stride(from: 0, to: ids.count, by: pageSize) {
            try autoreleasepool {
                let end = min(offset + pageSize, ids.count)
                let page = NSFetchRequest<NSManagedObject>(entityName: entity)
                // Resolve live IDs together; rows removed after the snapshot are skipped.
                page.predicate = NSPredicate(format: "SELF IN %@", Array(ids[offset..<end]))
                page.returnsObjectsAsFaults = false
                for row in try context.fetch(page) {
                    row.setValue(UUID().uuidString, forKey: "featuredSortID")
                }
                if context.hasChanges { try context.save() }
                context.reset()
            }
        }
    }
}
// MARK: - End featured order writer

// MARK: - Legacy database preflight
enum LegacyDatabasePreparation {
    private static let receiptBytes = Data("SideStore legacy database snapshot complete v1\n".utf8)

    /// Copy the legacy store using Core Data's WAL-aware snapshot API. Keep its
    /// original path and sidecars intact for recovery, and commit a small receipt
    /// only after validating the destination. Return errors before opening a store.
    static func prepare(directory: URL, legacyName: String, targetName: String, model: NSManagedObjectModel,
                        copyOverride: ((URL, URL) throws -> Void)? = nil) throws {
        let destination = directory.appendingPathComponent(targetName)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var outcome: Result<Void, Error>?
        // Every process running preflight uses the same directory coordination.
        // This also serializes the initial probe of a not-yet-existing destination.
        coordinator.coordinate(writingItemAt: directory, options: .forMerging, error: &coordinationError) { coordinatedDirectory in
            outcome = Result {
                let fm = FileManager.default
                let old = coordinatedDirectory.appendingPathComponent(legacyName)
                let new = coordinatedDirectory.appendingPathComponent(targetName)
                let receipt = coordinatedDirectory.appendingPathComponent(".legacy-database-snapshot-" + targetName)
                if fm.fileExists(atPath: receipt.path) {
                    guard try Data(contentsOf: receipt) == receiptBytes else {
                        throw DatabaseError.migrationFailed(reason: "Legacy database migration receipt is unreadable. Both database paths have been left untouched.")
                    }
                    // A completed migration is never repeated, including after an
                    // explicit database reset; the retained old snapshot is historical.
                    return
                }

                let hasLegacy = fm.fileExists(atPath: old.path)
                let legacyWAL = old.path + "-wal"
                if !hasLegacy {
                    guard !fm.fileExists(atPath: legacyWAL) else {
                        throw DatabaseError.migrationFailed(reason: "A legacy database WAL exists without its main file. The database files have been left untouched for recovery.")
                    }
                    return
                }

                // If both exist without our receipt, either could contain later
                // data. Never guess or overwrite the destination.
                let targetComponents = [new.path, new.path + "-wal", new.path + "-shm",
                                         new.path + "_SUPPORT",
                                         new.deletingLastPathComponent().appendingPathComponent("." + new.lastPathComponent + "_SUPPORT").path]
                guard !targetComponents.contains(where: { fm.fileExists(atPath: $0) }) else {
                    throw DatabaseError.migrationFailed(reason: "Both legacy and current database files exist. Neither was modified; backup and recovery are required before migration.")
                }

                let snapshot = NSPersistentStoreCoordinator(managedObjectModel: model)
                do {
                    if let copyOverride {
                        try copyOverride(old, new)
                    } else {
                        try snapshot.replacePersistentStore(at: new, destinationOptions: nil,
                                                            withPersistentStoreFrom: old, sourceOptions: nil,
                                                            ofType: NSSQLiteStoreType)
                    }
                    // A legacy store may require a later schema migration. Check
                    // metadata without opening it against the current schema.
                    let oldMetadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: old, options: nil)
                    let newMetadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: new, options: nil)
                    guard let oldHashes = oldMetadata[NSStoreModelVersionHashesKey] as? [String: Data],
                          let newHashes = newMetadata[NSStoreModelVersionHashesKey] as? [String: Data],
                          oldHashes == newHashes else {
                        throw DatabaseError.migrationFailed(reason: "The legacy snapshot model metadata did not match.")
                    }
                    try receiptBytes.write(to: receipt, options: .atomic)
                } catch let copyError {
                    // The target was absent under the coordination lock. Only
                    // remove that newly-created snapshot, not the legacy files.
                    if fm.fileExists(atPath: new.path) {
                        do {
                            try snapshot.destroyPersistentStore(at: new, ofType: NSSQLiteStoreType, options: nil)
                        } catch {
                            throw DatabaseError.migrationFailed(reason: "Legacy database snapshot failed and its partial destination could not be removed. Original legacy files were retained. \(copyError.localizedDescription); \(error.localizedDescription)")
                        }
                    }
                    throw copyError
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else {
            throw DatabaseError.migrationFailed(reason: "Could not coordinate legacy database preparation at \(destination.lastPathComponent).")
        }
        try outcome.get()
    }
}
// MARK: - End legacy database preflight
