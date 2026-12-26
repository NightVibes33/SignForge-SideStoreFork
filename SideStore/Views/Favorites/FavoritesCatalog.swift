//
// FavoritesCatalog.swift
// SideStore
//
// Resolve saved identities against the currently installed source catalog.
// No imported favorite metadata can authorize an install or supply a download URL.
//

@preconcurrency import CoreData
import Foundation
import Combine

enum FavoriteAvailability: Sendable, Equatable {
    case available, missingSource, unavailableApp
}

enum FavoriteInstallation: Sendable, Equatable {
    case notInstalled, active, inactive, unknown

    var isInstalled: Bool { self == .active || self == .inactive }
    var title: String {
        switch self {
        case .notInstalled: return "Not installed"
        case .active: return "Installed"
        case .inactive: return "Installed · Inactive"
        case .unknown: return "Installation status unavailable"
        }
    }
}

struct FavoriteCatalogSnapshot: Sendable {
    let record: FavoriteRecord?
    let availability: FavoriteAvailability
    let sourceName: String?
    let sourceHasError: Bool
    let installation: FavoriteInstallation
    let releaseDate: Date?
}

/// All managed-object reads stay on the supplied Core Data queue. Only
/// Sendable values escape. Batches use exact (source, bundle) predicates;
/// separate IN clauses on both axes would also select unintended cross-pairs.
fileprivate final class FavoriteLookupCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock()
        let value = cancelled
        lock.unlock()
        if value { throw CancellationError() }
    }
}

enum FavoriteCatalogReader {
    static let keysPerQuery = 48

    static func predicate(for keys: [FavoriteKey]) -> NSPredicate {
        guard !keys.isEmpty else { return NSPredicate(value: false) }
        let pairs = keys.map { key in
            NSPredicate(format: "%K == %@ AND %K == %@",
                        #keyPath(StoreApp.sourceIdentifier), key.sourceIdentifier,
                        #keyPath(StoreApp.bundleIdentifier), key.bundleIdentifier)
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSCompoundPredicate(orPredicateWithSubpredicates: pairs),
            StoreApp.visibleAppsPredicate,
            NSPredicate(format: "%K != nil", "source")
        ])
    }

    static func matches(_ app: StoreApp, _ key: FavoriteKey) -> Bool {
        FavoriteKey(storeApp: app) == key
    }

    fileprivate static func resolve(_ keys: [FavoriteKey], in context: NSManagedObjectContext,
                                     cancellation: FavoriteLookupCancellation) throws -> [FavoriteKey: FavoriteCatalogSnapshot] {
        var result: [FavoriteKey: FavoriteCatalogSnapshot] = [:]
        for start in stride(from: 0, to: keys.count, by: keysPerQuery) {
            try cancellation.check()
            let batch = Array(keys[start..<min(start + keysPerQuery, keys.count)])
            let wanted = Set(batch)
            let sourceRequest = Source.fetchRequest()
            sourceRequest.predicate = NSPredicate(format: "%K IN %@", #keyPath(Source.identifier),
                                                  batch.map(\.sourceIdentifier))
            // Source.lastUpdatedDate traverses every app/news item, so do not
            // call that catalog-wide getter here. Use checked-source status
            // and the selected app's actual release date instead.
            let sources = try context.fetch(sourceRequest)
            var sourceInfo: [Data: (name: String, failed: Bool)] = [:]
            for source in sources where !source.isDeleted {
                let name = FavoriteValidation.snapshotText(source.name, maxBytes: 512) ?? "Source"
                sourceInfo[Data(source.identifier.utf8)] = (name, source.error != nil)
            }

            let request = StoreApp.fetchRequest()
            request.predicate = predicate(for: batch)
            request.fetchBatchSize = keysPerQuery
            request.relationshipKeyPathsForPrefetching = ["source", "installedApp", "latestVersion"]
            let apps = try context.fetch(request)
            try cancellation.check()
            var snapshots: [FavoriteKey: FavoriteCatalogSnapshot] = [:]
            var ambiguous = Set<FavoriteKey>()
            for app in apps {
                guard let key = FavoriteKey(storeApp: app), wanted.contains(key),
                      matches(app, key), let record = FavoriteRecord(storeApp: app),
                      let source = sourceInfo[Data(key.sourceIdentifier.utf8)] else { continue }
                if snapshots[key] != nil { ambiguous.insert(key); continue }
                let installed = app.installedApp
                let installation: FavoriteInstallation = installed.map { $0.isActive ? .active : .inactive } ?? .notInstalled
                snapshots[key] = FavoriteCatalogSnapshot(record: record, availability: .available,
                    sourceName: source.name, sourceHasError: source.failed, installation: installation,
                    releaseDate: record.updatedAt)
            }
            for key in batch {
                let info = sourceInfo[Data(key.sourceIdentifier.utf8)]
                if !ambiguous.contains(key), let live = snapshots[key] {
                    result[key] = live
                } else {
                    result[key] = FavoriteCatalogSnapshot(record: nil,
                        availability: info == nil ? .missingSource : .unavailableApp,
                        sourceName: info?.name, sourceHasError: info?.failed ?? false,
                        installation: .unknown, releaseDate: nil)
                }
            }
            // The values are independent of Core Data; bound memory between
            // batches even for large favorite libraries.
            context.reset()
        }
        return result
    }

    /// User actions re-resolve exactly one FavoriteKey in the main context.
    /// Never accept cached object IDs, snapshot URLs, or another source's app.
    @MainActor static func liveApp(_ key: FavoriteKey, in context: NSManagedObjectContext) throws -> StoreApp? {
        let request = StoreApp.fetchRequest()
        request.predicate = predicate(for: [key])
        request.fetchLimit = 2
        let apps = try context.fetch(request)
        guard apps.count == 1, let app = apps.first, matches(app, key) else { return nil }
        return app
    }
}

@MainActor
final class FavoritesCatalog: ObservableObject {
    @Published private(set) var snapshots: [FavoriteKey: FavoriteCatalogSnapshot] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var errorMessage: String?
    private var requestedKeys: Set<FavoriteKey>?
    private var task: Task<Void, Never>?
    private var cancellation: FavoriteLookupCancellation?
    private(set) var isActive = false

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            refresh(force: true)
        } else {
            cancellation?.cancel()
            task?.cancel()
            task = nil
            cancellation = nil
            requestedKeys = nil
            isRefreshing = false
        }
    }

    func refresh(force: Bool = false) {
        guard isActive else { return }
        let manager = FavoritesManager.shared
        let keys = manager.records.map(\.id)
        let identities = Set(keys)
        guard force || identities != requestedKeys else { return }
        // Do not cancel an in-progress refresh on a metadata-only update.
        requestedKeys = identities
        cancellation?.cancel()
        task?.cancel()
        task = nil
        cancellation = nil
        snapshots = snapshots.filter { identities.contains($0.key) }

        guard !keys.isEmpty else {
            errorMessage = nil
            isRefreshing = false
            return
        }
        isRefreshing = true
        errorMessage = nil
        let cancellation = FavoriteLookupCancellation()
        self.cancellation = cancellation
        task = Task { @MainActor [weak self] in
            do {
                // Source sync can emit many change notifications at once.
                try await Task.sleep(nanoseconds: 300_000_000)
                try Task.checkCancellation()
                guard DatabaseManager.shared.isStarted else {
                    if let self {
                        self.errorMessage = "The source catalog is still starting. Try again shortly."
                        self.isRefreshing = false
                        self.requestedKeys = nil
                    }
                    return
                }
                let values = try await DatabaseManager.shared.persistentContainer.performBackgroundTask { context in
                    try FavoriteCatalogReader.resolve(keys, in: context, cancellation: cancellation)
                }
                try Task.checkCancellation()
                guard let self, self.isActive, Set(manager.records.map(\.id)) == identities else { return }
                self.snapshots = values
                self.lastChecked = Date()
                self.isRefreshing = false
                do {
                    try manager.refreshMetadata(values.values.compactMap(\.record))
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            } catch is CancellationError {
                // A later scheduled refresh or leaving the screen owns the state.
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
                self.isRefreshing = false
                self.requestedKeys = nil
            }
        }
    }
}
