import Foundation

/// User-selected order is a local presentation preference, not a feed field.
enum SourceSortOption: String, CaseIterable, Identifiable, Sendable {
    case defaultOrder, nameAsc, nameDesc, added, updated, mostApps, fewestApps

    var id: Self { self }
    var title: String {
        switch self {
        case .defaultOrder: return NSLocalizedString("Default", comment: "Sources sort option")
        case .nameAsc: return NSLocalizedString("Name A–Z", comment: "Sources sort option")
        case .nameDesc: return NSLocalizedString("Name Z–A", comment: "Sources sort option")
        case .added: return NSLocalizedString("Recently Added", comment: "Sources sort option")
        case .updated: return NSLocalizedString("Recently Updated", comment: "Sources sort option")
        case .mostApps: return NSLocalizedString("Most Apps", comment: "Sources sort option")
        case .fewestApps: return NSLocalizedString("Fewest Apps", comment: "Sources sort option")
        }
    }

    static let defaultsKey = "SideStore.Sources.SortOrder.v1"
    static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .defaultOrder
    }
    func save(to defaults: UserDefaults) { defaults.set(rawValue, forKey: Self.defaultsKey) }

    static var current: Self {
        get { load(from: .standard) }
        set { newValue.save(to: .standard) }
    }
}

/// Immutable values obtained from the actual committed source and a single
/// background summary pass. No managed objects, SQL lookups, or faults here.
struct SourceSortSnapshot: Equatable, Sendable {
    let identifier: String
    let name: String
    let defaultIndex: Int
    let addedDate: Date?
    let updatedDate: Date?
    let visibleCount: Int?

    static func sorted(_ input: [Self], by option: SourceSortOption) -> [Self] {
        // The caller supplies the existing FRC order for Default. Preserve it
        // verbatim instead of emulating the database's collation in Swift.
        guard option != .defaultOrder else { return input }
        return input.sorted { a,b in
            switch option {
            case .defaultOrder: break
            case .nameAsc, .nameDesc:
                let order = a.name.localizedStandardCompare(b.name)
                if order != .orderedSame {
                    return option == .nameAsc ? order == .orderedAscending : order == .orderedDescending
                }
            case .added:
                if let result = compare(knownDate(a.addedDate), knownDate(b.addedDate), descending:true) { return result }
            case .updated:
                if let result = compare(knownDate(a.updatedDate), knownDate(b.updatedDate), descending:true) { return result }
            case .mostApps, .fewestApps:
                if let result = compare(knownCount(a.visibleCount), knownCount(b.visibleCount), descending:option == .mostApps) { return result }
            }

            // Stable ties: same name then exact source identifier, independent
            // of metric direction. A final original index handles malformed
            // duplicate identity input without nondeterministic reordering.
            let names = a.name.localizedStandardCompare(b.name)
            if names != .orderedSame { return names == .orderedAscending }
            if !a.identifier.utf8.elementsEqual(b.identifier.utf8) {
                return a.identifier.utf8.lexicographicallyPrecedes(b.identifier.utf8)
            }
            return a.defaultIndex < b.defaultIndex
        }
    }

    private static func knownDate(_ date: Date?) -> Date? {
        date.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil }
    }
    private static func knownCount(_ count: Int?) -> Int? {
        count.flatMap { $0 >= 0 ? $0 : nil }
    }
    /// Unknown is always last, even when reversing the known metric order.
    /// Return nil for an equal metric so the deterministic tie-break applies.
    private static func compare<T: Comparable>(_ lhs: T?, _ rhs: T?, descending: Bool) -> Bool? {
        switch (lhs,rhs) {
        case (nil,nil): return nil
        case (.some,nil): return true
        case (nil,.some): return false
        case let (.some(a),.some(b)):
            guard a != b else { return nil }
            return descending ? a > b : a < b
        }
    }
}

/// Source's Core Data model intentionally contains no creation date. This
/// ledger records only successful, explicit local Add actions from now on.
/// Existing sources and older backups therefore have unknown dates.
final class SourceAddedDateLedger: @unchecked Sendable {
    static let defaultsKey = "SideStore.Sources.AddedDates.v1"
    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) { self.defaults = defaults }

    private func readLocked() -> [String:Date] {
        let raw = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        return raw.compactMapValues { value in
            guard let date = value as? Date, date.timeIntervalSince1970.isFinite else { return nil }
            return date
        }
    }

    func snapshot() -> [String:Date] {
        lock.lock(); defer { lock.unlock() }
        return readLocked()
    }

    /// Call only after a new local Source insertion is committed (not on
    /// catalog fetch/refresh). Replace stale metadata if that identifier was
    /// previously removed outside this ledger and is now genuinely re-added.
    @discardableResult
    func recordCommittedAdd(_ identifier: String, at date: Date = Date()) -> Bool {
        guard !identifier.isEmpty, date.timeIntervalSince1970.isFinite else { return false }
        lock.lock(); defer { lock.unlock() }
        var dates = readLocked()
        guard dates[identifier] != date else { return false }
        dates[identifier] = date
        defaults.set(dates, forKey: Self.defaultsKey)
        return true
    }

    @discardableResult
    func recordCommittedRemoval(_ identifier: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var dates = readLocked()
        guard dates.removeValue(forKey: identifier) != nil else { return false }
        defaults.set(dates, forKey: Self.defaultsKey)
        return true
    }

    /// Only use with a complete successfully-read persisted source inventory,
    /// never with filtered search results, preview sources, or a failed fetch.
    @discardableResult
    func prune(toIdentifiers identifiers: Set<String>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let existing = readLocked()
        let remaining = existing.filter { identifiers.contains($0.key) }
        guard remaining.count != existing.count else { return false }
        defaults.set(remaining, forKey: Self.defaultsKey)
        return true
    }
}

enum SourceAddedDates {
    static let changedNotification = Notification.Name("SideStore.SourceAddedDatesDidChange")
    private static let ledger = SourceAddedDateLedger(defaults: .standard)

    static func snapshot() -> [String:Date] { ledger.snapshot() }
    static func recordCommittedAdd(_ identifier: String, at date: Date = Date()) {
        if ledger.recordCommittedAdd(identifier, at:date) { notify() }
    }
    static func recordCommittedRemoval(_ identifier: String) {
        if ledger.recordCommittedRemoval(identifier) { notify() }
    }
    static func prune(toIdentifiers identifiers: Set<String>) {
        if ledger.prune(toIdentifiers:identifiers) { notify() }
    }

    private static func notify() {
        // The store is already committed and the lock released. UIKit
        // observers may safely read the latest complete timestamp snapshot.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: changedNotification, object:nil)
        }
    }
}
