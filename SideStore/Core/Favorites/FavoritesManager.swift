import Foundation
import Combine

@MainActor
public final class FavoritesManager: ObservableObject {
    public static let shared = FavoritesManager()
    public nonisolated static let maximumFileBytes = FavoritesCollection.maxBytes
    public nonisolated static let changedNotification = Notification.Name("SideStoreFavoritesDidChange")

    @Published public private(set) var records: [FavoriteRecord] = []
    @Published public private(set) var loadError: FavoritesError?
    private var keys = Set<FavoriteKey>()
    private var store: FavoritesStore?
    private let resolveStore: () throws -> FavoritesStore

    private convenience init() {
        self.init(storeResolver: Self.resolveDefaultStore)
    }

    /// The actual initial-load path is also exercised with isolated storage
    /// in regression tests. Never broadcast while the static shared accessor
    /// is constructing its singleton; NotificationCenter delivery is synchronous.
    init(storeResolver: @escaping () throws -> FavoritesStore) {
        self.resolveStore = storeResolver
        self.load(notifyObservers: false)
    }

    private nonisolated static func resolveDefaultStore() throws -> FavoritesStore {
        let folder = try FileManager.default.url(for:.applicationSupportDirectory, in:.userDomainMask,
                                                 appropriateFor:nil, create:true)
            .appendingPathComponent("SideStoreFavorites", isDirectory:true)
        return FavoritesStore(url: folder.appendingPathComponent("Favorites-v1.json", isDirectory:false))
    }

    /// Retry a failed load without deleting or resetting the existing file.
    public func reload() {
        self.load(notifyObservers: true)
    }

    private func load(notifyObservers: Bool) {
        do {
            let resolved = try resolveStore()
            let loaded = try resolved.load()
            store = resolved
            loadError = nil
            publish(loaded, notifyObservers: notifyObservers)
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

    private func publish(_ next: [FavoriteRecord], notifyObservers: Bool = true) {
        keys = Set(next.map(\.id))
        records = next
        if notifyObservers {
            NotificationCenter.default.post(name:Self.changedNotification, object:self)
        }
    }
}
