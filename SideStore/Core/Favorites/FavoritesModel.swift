import Foundation

/// Identity uses the exact identifiers already persisted by SideStore's catalog.
/// Do not normalize URLs here or join strings with a delimiter: each component
/// is independent, including when two sources publish the same bundle ID.
public struct FavoriteKey: Hashable, Codable, Sendable {
    public let sourceIdentifier: String
    public let bundleIdentifier: String

    public init(sourceIdentifier: String, bundleIdentifier: String) {
        self.sourceIdentifier = sourceIdentifier
        self.bundleIdentifier = bundleIdentifier
    }

    // Swift String equality folds canonical Unicode equivalents; the catalog
    // identity is two exact stored strings, not display-name equivalence.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sourceIdentifier.utf8.elementsEqual(rhs.sourceIdentifier.utf8) &&
            lhs.bundleIdentifier.utf8.elementsEqual(rhs.bundleIdentifier.utf8)
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(sourceIdentifier.utf8.count)
        for byte in sourceIdentifier.utf8 { hasher.combine(byte) }
        hasher.combine(bundleIdentifier.utf8.count)
        for byte in bundleIdentifier.utf8 { hasher.combine(byte) }
    }

    fileprivate func sortsBefore(_ other: Self) -> Bool {
        if !sourceIdentifier.utf8.elementsEqual(other.sourceIdentifier.utf8) {
            return sourceIdentifier.utf8.lexicographicallyPrecedes(other.sourceIdentifier.utf8)
        }
        return bundleIdentifier.utf8.lexicographicallyPrecedes(other.bundleIdentifier.utf8)
    }
}

public struct FavoriteRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: FavoriteKey
    public var name: String
    public var sourceName: String
    public var version: String?
    public var iconURL: URL?
    public let savedAt: Date
    public var updatedAt: Date?

    public init(id: FavoriteKey, name: String, sourceName: String, version: String? = nil,
                iconURL: URL? = nil, savedAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.sourceName = sourceName
        self.version = version
        self.iconURL = iconURL
        self.savedAt = savedAt
        self.updatedAt = updatedAt
    }

    fileprivate var portable: Self {
        var copy = self
        // An icon URL in a backup is not authority to perform a request, and
        // even query-free URLs can contain sensitive path components.
        copy.iconURL = nil
        return copy
    }
}

public enum FavoriteSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case recent, name, updated, source
    public var id: Self { self }
    public var title: String {
        switch self {
        case .recent: return "Recently saved"
        case .name: return "Name"
        case .updated: return "Recently updated"
        case .source: return "Source"
        }
    }
}

public enum FavoritesError: LocalizedError {
    case invalidIdentity, invalidMetadata, invalidDocument, unsupportedVersion, tooLarge, limitReached, duplicateIdentity
    case unreadableStorage, unavailableStorage
    public var errorDescription: String? {
        switch self {
        case .invalidIdentity: return "A favorite has a missing or invalid source or app identifier."
        case .invalidMetadata: return "A favorite contains invalid display metadata."
        case .invalidDocument: return "This is not a valid SideStore favorites file. Your favorites were not changed."
        case .unsupportedVersion: return "This favorites file uses an unsupported format version."
        case .tooLarge: return "The favorites file exceeds the 4 MB limit. Your favorites were not changed."
        case .limitReached: return "Favorites can hold up to 4,096 apps. Remove some favorites before adding more."
        case .duplicateIdentity: return "The saved favorites file contains conflicting identities."
        case .unreadableStorage: return "Your existing favorites could not be opened. The file has been preserved."
        case .unavailableStorage: return "Favorites storage is unavailable. Try again later."
        }
    }
}

enum FavoriteValidation {
    static func canUseKey(_ key: FavoriteKey) -> Bool {
        validIdentifier(key.sourceIdentifier, bytes: 4096) && validIdentifier(key.bundleIdentifier, bytes: 1024)
    }

    private static func validIdentifier(_ value: String, bytes: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= bytes &&
            value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
            !value.unicodeScalars.contains { scalar in
                scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
            }
    }

    // Preserve joiners in legitimate display strings but remove control and
    // direction overrides. Identifiers are never sanitized to a different key.
    private static func permittedDisplayScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return false
        case .format: return scalar.value == 0x200C || scalar.value == 0x200D
        default: return true
        }
    }

    private static func validMetadata(_ value: String, bytes: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= bytes &&
            value.unicodeScalars.allSatisfy(permittedDisplayScalar) &&
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func snapshotText(_ value: String?, maxBytes: Int) -> String? {
        guard let value else { return nil }
        var text = ""
        var size = 0
        for scalar in value.unicodeScalars where permittedDisplayScalar(scalar) {
            let bytes = String(scalar).utf8.count
            if size + bytes > maxBytes { break }
            text.unicodeScalars.append(scalar)
            size += bytes
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func isDateValid(_ value: Date) -> Bool {
        let time = value.timeIntervalSince1970
        // Safe finite milliseconds and sane calendar range through year 9999.
        return time.isFinite && time >= 0 && time <= 253_402_300_799
    }

    // Optional local catalog snapshot. Never perform a request using imported
    // URL metadata; UI can use a freshly resolved live catalog app.
    static func safeLocalIcon(_ candidate: URL?) -> URL? {
        guard let candidate, candidate.absoluteString.utf8.count <= 2048,
              let c = URLComponents(url: candidate, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "https", let host = c.host?.lowercased(),
              !host.isEmpty, host.contains("."), c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, c.port == nil || c.port == 443,
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !host.hasSuffix(".internal"), !host.hasSuffix(".home.arpa"),
              host.range(of: "[a-z]", options: .regularExpression) != nil,
              !["ipa", "zip", "mobileprovision"].contains(candidate.pathExtension.lowercased())
        else { return nil }
        return candidate
    }

    static func validate(_ record: FavoriteRecord) throws {
        guard canUseKey(record.id) else { throw FavoritesError.invalidIdentity }
        guard validMetadata(record.name, bytes: 512), validMetadata(record.sourceName, bytes: 512),
              record.version.map({ validMetadata($0, bytes: 256) }) ?? true,
              isDateValid(record.savedAt), record.updatedAt.map(isDateValid) ?? true
        else { throw FavoritesError.invalidMetadata }
    }
}

/// The persisted collection is independent of Core Data and source lifecycle.
/// Live metadata may be refreshed only for identities already in this collection.
struct FavoritesCollection {
    static let maxRecords = 4096
    static let maxBytes = 4 * 1024 * 1024

    private struct Document: Codable {
        let version: Int
        let records: [FavoriteRecord]
    }

    static func encode(_ records: [FavoriteRecord], portable: Bool = false) throws -> Data {
        guard records.count <= maxRecords else { throw FavoritesError.limitReached }
        var keys = Set<FavoriteKey>()
        for record in records {
            try FavoriteValidation.validate(record)
            guard keys.insert(record.id).inserted else { throw FavoritesError.duplicateIdentity }
        }
        let normalized = records.map { record -> FavoriteRecord in
            if portable { return record.portable }
            var copy = record
            copy.iconURL = FavoriteValidation.safeLocalIcon(copy.iconURL)
            return copy
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Document(version: 1, records: normalized))
        guard data.count <= maxBytes else { throw FavoritesError.tooLarge }
        return data
    }

    static func decode(_ data: Data, imported: Bool) throws -> [FavoriteRecord] {
        guard data.count <= maxBytes else { throw FavoritesError.tooLarge }
        struct Header: Decodable { let version: Int }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            guard try decoder.decode(Header.self, from: data).version == 1 else { throw FavoritesError.unsupportedVersion }
            let doc = try decoder.decode(Document.self, from: data)
            guard doc.records.count <= maxRecords else { throw FavoritesError.limitReached }
            var result: [FavoriteRecord] = []
            var keys = Set<FavoriteKey>()
            for var entry in doc.records {
                // Validate every row including duplicates before committing.
                try FavoriteValidation.validate(entry)
                if !keys.insert(entry.id).inserted {
                    if imported { continue }
                    throw FavoritesError.duplicateIdentity
                }
                entry.iconURL = imported ? nil : FavoriteValidation.safeLocalIcon(entry.iconURL)
                result.append(entry)
            }
            return result
        } catch let error as FavoritesError { throw error }
        catch { throw FavoritesError.invalidDocument }
    }

    static func merging(_ data: Data, with existing: [FavoriteRecord]) throws -> [FavoriteRecord] {
        let incoming = try decode(data, imported: true)
        var keys = Set(existing.map(\.id))
        var merged = existing
        for record in incoming where keys.insert(record.id).inserted {
            merged.append(record)
        }
        // Validate the full merged set and bound its byte size before touching disk.
        _ = try encode(merged)
        return merged
    }

    static func refreshed(_ existing: [FavoriteRecord], with snapshots: [FavoriteRecord]) throws -> [FavoriteRecord] {
        let existingKeys = Set(existing.map(\.id))
        var snapshotByKey: [FavoriteKey:FavoriteRecord] = [:]
        for var snapshot in snapshots where existingKeys.contains(snapshot.id) {
            try FavoriteValidation.validate(snapshot)
            snapshot.iconURL = FavoriteValidation.safeLocalIcon(snapshot.iconURL)
            snapshotByKey[snapshot.id] = snapshot
        }
        return existing.map { record in
            guard let live = snapshotByKey[record.id] else { return record }
            return FavoriteRecord(id:record.id, name:live.name, sourceName:live.sourceName,
                                  version:live.version, iconURL:live.iconURL,
                                  savedAt:record.savedAt, updatedAt:live.updatedAt)
        }
    }

    static func filtered(_ records: [FavoriteRecord], query: String, sort: FavoriteSort) -> [FavoriteRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let values = records.filter { record in
            if needle.isEmpty { return true }
            return [record.name, record.sourceName, record.id.sourceIdentifier, record.id.bundleIdentifier, record.version ?? ""]
                .contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
        }
        return values.sorted { a,b in
            switch sort {
            case .recent:
                if a.savedAt != b.savedAt { return a.savedAt > b.savedAt }
            case .updated:
                let left = a.updatedAt ?? a.savedAt, right = b.updatedAt ?? b.savedAt
                if left != right { return left > right }
            case .source:
                let comparison = a.sourceName.localizedStandardCompare(b.sourceName)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            case .name: break
            }
            let names = a.name.localizedStandardCompare(b.name)
            if names != .orderedSame { return names == .orderedAscending }
            return a.id.sortsBefore(b.id)
        }
    }
}

/// Atomic file storage; load failures are not equivalent to an empty collection.
struct FavoritesStore {
    let url: URL

    func load() throws -> [FavoriteRecord] {
        do {
            // Avoid allocating an unbounded file before checking its length;
            // also check actual read size in decode.
            let info = try url.resourceValues(forKeys:[.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= FavoritesCollection.maxBytes
            else { throw FavoritesError.unreadableStorage }
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            var data = Data()
            while data.count <= FavoritesCollection.maxBytes {
                let remaining = FavoritesCollection.maxBytes + 1 - data.count
                guard let chunk = try file.read(upToCount:min(64 * 1024, remaining)), !chunk.isEmpty else { break }
                data.append(chunk)
            }
            return try FavoritesCollection.decode(data, imported:false)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                    (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            return []
        } catch { throw FavoritesError.unreadableStorage }
    }

    func save(_ records: [FavoriteRecord]) throws {
        let data = try FavoritesCollection.encode(records)
        do {
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(), withIntermediateDirectories:true)
            try data.write(to:url, options:.atomic)
        } catch { throw FavoritesError.unavailableStorage }
    }
}
