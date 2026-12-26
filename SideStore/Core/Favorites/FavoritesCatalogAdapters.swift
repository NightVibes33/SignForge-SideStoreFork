import Foundation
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

