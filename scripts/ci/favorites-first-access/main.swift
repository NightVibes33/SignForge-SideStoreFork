import Foundation

// This is the same synchronous notification ordering as the Banner observer.
// If shared emits from its static initializer, reaccessing it here recursively
// enters dispatch_once and the process traps (the reported Browse crash).
@MainActor
final class ObserverProbe {
    var notifications = 0
}

@main
struct FavoritesFirstAccessRegression {
    @MainActor
    static func main() throws {
        let probe = ObserverProbe()
        let key = FavoriteKey(sourceIdentifier: "test.source", bundleIdentifier: "test.app")
        let record = FavoriteRecord(id: key, name: "Fixture", sourceName: "Fixture Source",
                                    savedAt: Date(timeIntervalSince1970: 1_700_000_000))

        let center = NotificationCenter.default
        let observer = center.addObserver(forName: FavoritesManager.changedNotification,
                                          object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                // This callback MUST remain synchronous and access the real
                // singleton: a deferred callback would conceal the regression.
                _ = FavoritesManager.shared.contains(key)
                probe.notifications += 1
            }
        }
        defer { center.removeObserver(observer) }

        // No mutation of the real shared storage is performed here. On the
        // disposable CI runner its first load must succeed so this cannot
        // become a false pass through the load-error path.
        let shared = FavoritesManager.shared
        precondition(shared.loadError == nil, "Shared first load did not succeed")
        precondition(probe.notifications == 0, "Shared initializer notified before construction completed")
        _ = shared.contains(key)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FavoritesFirstAccess-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Actual production storage/load paths, not recreated manager logic.
        let emptyStore = FavoritesStore(url: dir.appendingPathComponent("empty.json"))
        let empty = FavoritesManager(storeResolver: { emptyStore })
        precondition(empty.records.isEmpty && !empty.contains(key) && empty.loadError == nil)
        precondition(probe.notifications == 0)
        precondition(!FileManager.default.fileExists(atPath: emptyStore.url.path))

        let populatedStore = FavoritesStore(url: dir.appendingPathComponent("populated.json"))
        try populatedStore.save([record])
        let originalBytes = try Data(contentsOf: populatedStore.url)
        let populated = FavoritesManager(storeResolver: { populatedStore })
        precondition(populated.records == [record] && populated.contains(key) && populated.loadError == nil)
        precondition(probe.notifications == 0)
        let initialBytes = try Data(contentsOf: populatedStore.url)
        precondition(initialBytes == originalBytes, "Initialization rewrote persisted favorites")

        // Once initialized, explicit reload and mutations still synchronously
        // notify; the observer can safely access shared in response.
        populated.reload()
        precondition(probe.notifications == 1)
        try populated.toggle(record)
        precondition(probe.notifications == 2 && populated.records.isEmpty && !populated.contains(key))
        let afterRemoval = try populatedStore.load()
        precondition(afterRemoval.isEmpty)
        try populated.toggle(record)
        precondition(probe.notifications == 3 && populated.records == [record] && populated.contains(key))
        let afterToggle = try populatedStore.load()
        precondition(afterToggle == [record])

        let invalidStore = FavoritesStore(url: dir.appendingPathComponent("corrupt.json"))
        let invalidBytes = Data("invalid fixture".utf8)
        try invalidBytes.write(to: invalidStore.url)
        let corrupt = FavoritesManager(storeResolver: { invalidStore })
        guard case .unreadableStorage? = corrupt.loadError else { preconditionFailure("Expected preserved load error") }
        precondition(probe.notifications == 3 && corrupt.records.isEmpty && !corrupt.contains(key))
        do {
            try corrupt.toggle(record)
            preconditionFailure("Corrupt storage unexpectedly accepted a write")
        } catch FavoritesError.unreadableStorage {}
        let retainedBytes = try Data(contentsOf: invalidStore.url)
        precondition(retainedBytes == invalidBytes, "Corrupt file was modified")

        var fail = true
        let recovering = FavoritesManager(storeResolver: {
            if fail { throw FavoritesError.unavailableStorage }
            return populatedStore
        })
        guard case .unavailableStorage? = recovering.loadError else { preconditionFailure("Expected storage error") }
        precondition(probe.notifications == 3)
        fail = false
        recovering.reload()
        precondition(probe.notifications == 4 && recovering.loadError == nil)
        precondition(recovering.contains(key) && recovering.records == [record])

        // Make sure shipping Banner observers cannot bind before the singleton
        // is fully initialized, even independently of the silent load.
        let banner = try String(contentsOfFile: "AltStore/Components/AppBannerView.swift", encoding: .utf8)
        guard let initialize = banner.range(of: "let manager = FavoritesManager.shared"),
              let bind = banner.range(of: "name: FavoritesManager.changedNotification, object: manager") else {
            preconditionFailure("Expected guarded favorite observer setup")
        }
        precondition(initialize.lowerBound < bind.lowerBound)
        print("PASS: first shared access with synchronous reentrant observer, silent empty/populated/error initialization, preserved storage and working post-init notifications.")
    }
}
