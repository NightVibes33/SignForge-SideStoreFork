import Foundation
import Combine
import CoreData

public extension FavoriteKey {
    /// Call from the managed object's own context queue; return a value snapshot
    /// only, not the object or an object ID. A transient app without its source
    /// identity cannot be bookmarked against an invented fallback key.
    init?(storeApp: StoreApp) {
        guard !storeApp.isDeleted, let sourceIdentifier = storeApp.sourceIdentifier,
              let source = storeApp.source, !source.isDeleted,
              sourceIdentifier.utf8.elementsEqual(source.identifier.utf8)
        else { return nil }
        self.init(sourceIdentifier:sourceIdentifier, bundleIdentifier:storeApp.bundleIdentifier)
        guard FavoriteValidation.canUseKey(self) else { return nil }
    }
}

public extension FavoriteRecord {
    /// Same context requirement as FavoriteKey; metadata is display-only.
    init?(storeApp: StoreApp) {
        guard let key = FavoriteKey(storeApp:storeApp), let source = storeApp.source else { return nil }
        let latest = storeApp.latestAvailableVersion
        let date = latest?.date ?? storeApp.versionDate
        let updated = date.flatMap { FavoriteValidation.isDateValid($0) ? $0 : nil }
        self.init(id:key,
                  name: FavoriteValidation.snapshotText(storeApp.name,maxBytes:512) ??
                        FavoriteValidation.snapshotText(key.bundleIdentifier,maxBytes:512) ?? "App",
                  sourceName: FavoriteValidation.snapshotText(source.name,maxBytes:512) ??
                              FavoriteValidation.snapshotText(key.sourceIdentifier,maxBytes:512) ?? "Source",
                  version: FavoriteValidation.snapshotText(latest?.version ?? storeApp.version,maxBytes:256),
                  iconURL: FavoriteValidation.safeLocalIcon(storeApp.iconURL),
                  savedAt:Date(), updatedAt:updated)
    }
}

@MainActor
public final class FavoritesManager: ObservableObject {
    public static let shared = FavoritesManager()
    public nonisolated static let maximumFileBytes = FavoritesCollection.maxBytes
    public nonisolated static let changedNotification = Notification.Name("SideStoreFavoritesDidChange")

    @Published public private(set) var records: [FavoriteRecord] = []
    @Published public private(set) var loadError: FavoritesError?
    private var keys = Set<FavoriteKey>()
    private var store: FavoritesStore?

    private init() { reload() }

    /// Retry a failed load without deleting or resetting the existing file.
    public func reload() {
        do {
            let folder = try FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask,
                                                     appropriateFor:nil, create:true)
                .appendingPathComponent("SideStoreFavorites", isDirectory:true)
            let resolved = FavoritesStore(url: folder.appendingPathComponent("Favorites-v1.json", isDirectory:false))
            let loaded = try resolved.load()
            store = resolved
            loadError = nil
            publish(loaded)
        } catch let error as FavoritesError {
            loadError = error
        } catch {
            loadError = .unavailableStorage
        }
    }

    public func contains(_ key: FavoriteKey) -> Bool { keys.contains(key) }

    /// The heart toggles only the exact composite identity.
    public func toggle(_ record: FavoriteRecord) throws {
        try requireStorage()
        if contains(record.id) { try remove(record.id); return }
        try FavoriteValidation.validate(record)
        var entry = record
        entry.iconURL = FavoriteValidation.safeLocalIcon(record.iconURL)
        try replace(records + [entry])
    }

    public func remove(_ key: FavoriteKey) throws {
        try requireStorage()
        guard contains(key) else { return }
        try replace(records.filter { $0.id != key })
    }

    public func filteredRecords(query: String, sort: FavoriteSort) -> [FavoriteRecord] {
        FavoritesCollection.filtered(records,query:query,sort:sort)
    }

    /// Preview validates the full merge, including limits, without changing data.
    public func previewImport(_ data: Data) throws -> Int {
        try requireStorage()
        return try FavoritesCollection.merging(data,with:records).count - records.count
    }

    public func importFavorites(_ data: Data) throws {
        try requireStorage()
        let next = try FavoritesCollection.merging(data,with:records)
        try replace(next)
    }

    public func exportFavorites() throws -> Data {
        try requireStorage()
        return try FavoritesCollection.encode(records,portable:true)
    }

    /// Refresh metadata for existing exact matches only. Source removal, empty
    /// results, or refresh races never remove bookmarks or change saved dates.
    public func refreshMetadata(_ snapshots: [FavoriteRecord]) throws {
        try requireStorage()
        let next = try FavoritesCollection.refreshed(records,with:snapshots)
        try replace(next)
    }

    private func requireStorage() throws {
        if let error = loadError { throw error }
        guard store != nil else { throw FavoritesError.unavailableStorage }
    }

    private func replace(_ next: [FavoriteRecord]) throws {
        guard next != records else { return }
        guard let store else { throw FavoritesError.unavailableStorage }
        try store.save(next) // publish only after the atomic write succeeds
        publish(next)
    }

    private func publish(_ next: [FavoriteRecord]) {
        keys = Set(next.map(\.id))
        records = next
        NotificationCenter.default.post(name:Self.changedNotification, object:self)
    }
}
