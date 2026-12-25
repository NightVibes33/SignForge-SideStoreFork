//
//  PersistentContainer.swift
//  AltStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import CoreData

public enum DatabaseError: LocalizedError, CustomNSError, Sendable, Equatable {
    case databaseDowngradeDetected(reason: String)
    case migrationFailed(reason: String)
    case missingAppGroup(reason: String)
    
    public var errorDescription: String? {
        switch self {
        case .databaseDowngradeDetected:
            return NSLocalizedString("Database Downgrade Detected", comment: "")
        case .migrationFailed:
            return NSLocalizedString("Database Migration Failed", comment: "")
        case .missingAppGroup:
            return NSLocalizedString("App Group Container Inaccessible", comment: "")
        }
    }
    
    public var failureReason: String? {
        switch self {
        case .databaseDowngradeDetected(let reason),
             .migrationFailed(let reason),
             .missingAppGroup(let reason):
            return reason
        }
    }
    
    public static var errorDomain: String {
        return "io.sidestore.DatabaseError"
    }
    
    public var errorCode: Int {
        switch self {
        case .databaseDowngradeDetected:
            return -1001
        case .migrationFailed:
            return -1002
        case .missingAppGroup:
            return -1003
        }
    }
}

open class PersistentContainer: NSPersistentContainer, @unchecked Sendable {
    open var isMigrationRequired: Bool {
        #if !os(tvOS)
        guard FileManager.default.altstoreSharedDirectory != nil else {
            return false
        }
        #endif
        for description in self.persistentStoreDescriptions {
            guard let url = description.url,
                  let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: description.type, at: url, options: description.options) else {
                continue
            }
            if !self.managedObjectModel.isConfiguration(withName: description.configuration, compatibleWithStoreMetadata: metadata) {
                return true
            }
        }
        return false
    }
    
    open var shouldAddStoresAsynchronously = false
    open var preferredMergePolicy: NSMergePolicy = RelationshipPreservingMergePolicy()
    
    private let contextRegistryLock = NSLock()
    private let parentBackgroundContexts = NSHashTable<NSManagedObjectContext>.weakObjects()
    private let pendingSaveParentBackgroundContexts = NSHashTable<NSManagedObjectContext>.weakObjects()
    
    open override class func defaultDirectoryURL() -> URL {
        #if os(tvOS)
        return FileManager.default.cachesDirectory
        #else
        guard let sharedDirectoryURL = FileManager.default.altstoreSharedDirectory else {
            return FileManager.default.temporaryDirectory.appendingPathComponent("MissingAppGroupContainer")
        }
        
        let databaseDirectoryURL = sharedDirectoryURL.appendingPathComponent("Database")
        try? FileManager.default.createDirectory(at: databaseDirectoryURL, withIntermediateDirectories: true, attributes: nil)

        return databaseDirectoryURL
        #endif
    }
    
    public init(name: String, bundle: Bundle) {
        let models = [bundle]
        let managedObjectModel = NSManagedObjectModel.mergedModel(from: models)!
        super.init(name: name, managedObjectModel: managedObjectModel)
        initialize()
    }
    
    public override init(name: String, managedObjectModel model: NSManagedObjectModel) {
        super.init(name: name, managedObjectModel: model)
        initialize()
    }
    
    private func initialize() {
        shouldAddStoresAsynchronously = false
        preferredMergePolicy = RelationshipPreservingMergePolicy()
        
        NotificationCenter.default.addObserver(self, selector: #selector(managedObjectContextWillSave(_:)), name: .NSManagedObjectContextWillSave, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(managedObjectContextObjectsDidChange(_:)), name: .NSManagedObjectContextObjectsDidChange, object: nil)
    }
    
    open func loadPersistentStores() async throws {
        #if !os(tvOS)
        guard FileManager.default.altstoreSharedDirectory != nil else {
            throw DatabaseError.missingAppGroup(
                reason: NSLocalizedString("Unable to access the shared App Group container. Refusing to create or use a private sandbox fallback database.", comment: "")
            )
        }
        #endif

        for description in self.persistentStoreDescriptions {
            guard let url = description.url,
                  let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: description.type, at: url, options: description.options) else {
                continue
            }
            
            if !self.managedObjectModel.isConfiguration(withName: description.configuration, compatibleWithStoreMetadata: metadata) {
                try self.validateMigrationCompatibility(metadata: metadata, configuration: description.configuration)
                
                if description.shouldMigrateStoreAutomatically {
                    try await self.progressivelyMigratePersistentStore(description, to: self.managedObjectModel)
                }
            }
        }
        
        let count = self.persistentStoreDescriptions.count
        guard count > 0 else {
            throw DatabaseError.migrationFailed(reason: NSLocalizedString("No persistent store was configured.", comment: ""))
        }
        let coordinator = self.persistentStoreCoordinator
        let previouslyAttached = Set(coordinator.persistentStores.map { ObjectIdentifier($0) })
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Core Data calls back once per description, including failed loads.
                let completions = LoadCompletions(count: count)
                super.loadPersistentStores { _, error in
                    if let result = completions.record(error) {
                        continuation.resume(with: result)
                    }
                }
            }
        } catch let loadError {
            // A failed sibling does not detach the successful stores. Undo only the
            // attachments made by this start, never the files or pre-existing stores.
            // Wait until every callback above has settled before preparing for retry.
            do {
                try await coordinator.perform {
                    for store in coordinator.persistentStores where !previouslyAttached.contains(ObjectIdentifier(store)) {
                        try coordinator.remove(store)
                    }
                }
            } catch {
                throw NSError(domain: "io.sidestore.DatabaseStartup", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: NSLocalizedString("Database startup and cleanup both failed.", comment: ""),
                    NSUnderlyingErrorKey: loadError, NSDetailedErrorsKey: [loadError, error]
                ])
            }
            throw loadError
        }
        let context = self.viewContext
        await context.perform { self.configure(context, parent: nil) }
    }

    private final class LoadCompletions: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining: Int
        private var firstError: Error?

        init(count: Int) { remaining = count }

        func record(_ error: Error?) -> Result<Void, Error>? {
            lock.lock()
            defer { lock.unlock() }
            guard remaining > 0 else { return nil }
            if firstError == nil { firstError = error }
            remaining -= 1
            guard remaining == 0 else { return nil }
            if let firstError { return .failure(firstError) }
            return .success(())
        }
    }

    private func validateMigrationCompatibility(metadata: [String: Any], configuration: String?) throws {
        guard let sourceModel = NSManagedObjectModel.mergedModel(from: Bundle.allBundles, forStoreMetadata: metadata) else {
            throw DatabaseError.databaseDowngradeDetected(
                reason: NSLocalizedString("The database on disk was created with a newer version of SideStore. Downgrading the database schema is not supported. Please update SideStore or reset your database.", comment: "")
            )
        }
        
        var mappingModel: NSMappingModel?
        guard self.progressiveMigrationManager(forSourceModel: sourceModel, destinationModel: self.managedObjectModel, configuration: configuration, mappingModel: &mappingModel) != nil, mappingModel != nil else {
            throw DatabaseError.databaseDowngradeDetected(
                reason: NSLocalizedString("No valid migration path exists to downgrade this database. Please update SideStore or reset your database.", comment: "")
            )
        }
    }
    
    open override func newBackgroundContext() -> NSManagedObjectContext {
        let context = super.newBackgroundContext()
        self.configure(context, parent: nil)
        return context
    }
    
    open func newBackgroundSavingViewContext() -> NSManagedObjectContext {
        let parentBackgroundContext = self.newBackgroundContext()
        self.contextRegistryLock.withLock { self.parentBackgroundContexts.add(parentBackgroundContext) }
        
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        self.configure(context, parent: parentBackgroundContext)
        return context
    }
    
    open func newViewContext(parent parentContext: NSManagedObjectContext?) -> NSManagedObjectContext {
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        self.configure(context, parent: parentContext)
        
        if parentContext == nil {
            context.persistentStoreCoordinator = self.persistentStoreCoordinator
        }
        
        return context
    }
    
    open func newBackgroundContext(parent parentContext: NSManagedObjectContext) -> NSManagedObjectContext {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        self.configure(context, parent: parentContext)
        return context
    }
    
    private func configure(_ context: NSManagedObjectContext, parent: NSManagedObjectContext?) {
        if let parent = parent {
            context.parent = parent
        }
        context.automaticallyMergesChangesFromParent = true
        context.mergePolicy = self.preferredMergePolicy
    }
    
    private func progressivelyMigratePersistentStore(_ description: NSPersistentStoreDescription, to model: NSManagedObjectModel) async throws {
        try await Task.detached(priority: .userInitiated) {
            try self._progressivelyMigratePersistentStore(description, to: model)
        }.value
    }
    
    private func _progressivelyMigratePersistentStore(_ description: NSPersistentStoreDescription, to model: NSManagedObjectModel) throws {
        let configuration = description.configuration
        guard let url = description.url else {
            throw DatabaseError.migrationFailed(reason: "Unable to find a persistent store.")
        }
        
        let sourceMetadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: description.type, at: url, options: description.options)
        
        if model.isConfiguration(withName: configuration, compatibleWithStoreMetadata: sourceMetadata) {
            return
        }
        
        guard let sourceModel = NSManagedObjectModel.mergedModel(from: Bundle.allBundles, forStoreMetadata: sourceMetadata) else {
            throw DatabaseError.databaseDowngradeDetected(
                reason: NSLocalizedString("The database on disk was created with a newer version of SideStore. Downgrading the database schema is not supported. Please update SideStore or reset your database.", comment: "")
            )
        }
        
        var mappingModel: NSMappingModel?
        guard let migrationManager = self.progressiveMigrationManager(forSourceModel: sourceModel, destinationModel: model, configuration: configuration, mappingModel: &mappingModel), let finalMappingModel = mappingModel else {
            throw DatabaseError.migrationFailed(
                reason: NSLocalizedString("Unable to find a valid migration path for the database.", comment: "")
            )
        }
        
        let temporaryFilename = UUID().uuidString + "." + url.pathExtension
        let temporaryDestinationURL = FileManager.default.temporaryDirectory.appendingPathComponent(temporaryFilename)
        
        try migrationManager.migrateStore(from: url, sourceType: description.type, options: description.options, with: finalMappingModel, toDestinationURL: temporaryDestinationURL, destinationType: description.type, destinationOptions: description.options)
        
        try self.persistentStoreCoordinator.replacePersistentStore(at: url, destinationOptions: description.options, withPersistentStoreFrom: temporaryDestinationURL, sourceOptions: description.options, ofType: description.type)
        
        do {
            try self.persistentStoreCoordinator.destroyPersistentStore(at: temporaryDestinationURL, ofType: description.type, options: description.options)
        } catch {
            debugLog("Error destroying temporary store: \(error)")
        }
        
        try self._progressivelyMigratePersistentStore(description, to: model)
    }
    
    private func progressiveMigrationManager(forSourceModel sourceModel: NSManagedObjectModel, destinationModel: NSManagedObjectModel, configuration: String?, mappingModel: inout NSMappingModel?) -> NSMigrationManager? {
        if let explicit = self.explicitMappingModel(forSourceModel: sourceModel, destinationModel: destinationModel, configuration: configuration) {
            mappingModel = explicit
            return NSMigrationManager(sourceModel: sourceModel, destinationModel: destinationModel)
        }
        
        let managedObjectModelURLs = self.managedObjectModelURLs()
        for modelURL in managedObjectModelURLs {
            guard let model = NSManagedObjectModel(contentsOf: modelURL) else { continue }
            if let mapping = self.explicitMappingModel(forSourceModel: sourceModel, destinationModel: model, configuration: configuration) {
                mappingModel = mapping
                return NSMigrationManager(sourceModel: sourceModel, destinationModel: model)
            }
        }
        
        if let inferred = try? NSMappingModel.inferredMappingModel(forSourceModel: sourceModel, destinationModel: destinationModel) {
            mappingModel = inferred
            return NSMigrationManager(sourceModel: sourceModel, destinationModel: destinationModel)
        }
        
        return nil
    }
    
    private func managedObjectModelURLs() -> [URL] {
        var modelURLs = [URL]()
        for bundle in Bundle.allBundles {
            if let momdURLs = bundle.urls(forResourcesWithExtension: "momd", subdirectory: nil) {
                for url in momdURLs {
                    let resourceDirectory = url.lastPathComponent
                    if let momURLs = bundle.urls(forResourcesWithExtension: "mom", subdirectory: resourceDirectory) {
                        modelURLs.append(contentsOf: momURLs)
                    }
                }
            }
            if let momURLs = bundle.urls(forResourcesWithExtension: "mom", subdirectory: nil) {
                modelURLs.append(contentsOf: momURLs)
            }
        }
        return modelURLs
    }
    
    private func explicitMappingModel(forSourceModel sourceModel: NSManagedObjectModel, destinationModel: NSManagedObjectModel, configuration: String?) -> NSMappingModel? {
        guard let mappingModel = NSMappingModel(from: Bundle.allBundles, forSourceModel: sourceModel, destinationModel: destinationModel) else {
            return nil
        }
        
        let entities = self.managedObjectModel.entities(forConfigurationName: configuration) ?? []
        for entityDescription in entities {
            guard let entityName = entityDescription.name else { continue }
            if destinationModel.entitiesByName[entityName] == nil {
                continue
            }
            
            for mapping in mappingModel.entityMappings {
                if mapping.destinationEntityName == entityName {
                    return mappingModel
                }
            }
        }
        
        return nil
    }
    
    @objc private func managedObjectContextWillSave(_ notification: Notification) {
        guard let context = notification.object as? NSManagedObjectContext else { return }
        guard let parent = context.parent else { return }
        self.contextRegistryLock.withLock {
            if self.parentBackgroundContexts.contains(parent) {
                self.pendingSaveParentBackgroundContexts.add(parent)
            }
        }
    }
    
    @objc private func managedObjectContextObjectsDidChange(_ notification: Notification) {
        guard let context = notification.object as? NSManagedObjectContext else { return }
        let pending = self.contextRegistryLock.withLock {
            guard self.pendingSaveParentBackgroundContexts.contains(context) else { return false }
            // Consume before saving; save can synchronously post nested notifications.
            self.pendingSaveParentBackgroundContexts.remove(context)
            return true
        }
        if pending {
            do {
                try context.save()
            } catch {
                debugLog("Context save error: \(error)")
            }
        }
    }
}

/// All callers share one database start. Only the producer changes state, so a late
/// waiter for a previously failed attempt cannot clear a newer in-flight retry.
final class DatabaseStartupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var storesLoaded = false
    private var current: Task<Void, Error>?
    var isStarted: Bool { self.lock.withLock { self.ready } }

    func start(loadStores: @escaping @Sendable () async throws -> Void,
               prepare: @escaping @Sendable () async throws -> Void) async throws {
        try await self.run {
            // If preparation fails after opening the database, retry preparation rather
            // than opening/migrating the same store again. A failed load remains retryable.
            if !self.lock.withLock({ self.storesLoaded }) {
                try await loadStores()
                self.lock.withLock { self.storesLoaded = true }
            }
            try await prepare()
        }
    }

    private func run(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        let task: Task<Void, Error>? = self.lock.withLock {
            if self.ready { return nil }
            if let current = self.current { return current }
            let task = Task<Void, Error>.detached(priority: .userInitiated) {
                do {
                    try await operation()
                    self.lock.withLock { self.ready = true; self.current = nil }
                } catch {
                    self.lock.withLock { self.current = nil }
                    throw error
                }
            }
            self.current = task
            return task
        }
        if let task { try await task.value }
    }

}
