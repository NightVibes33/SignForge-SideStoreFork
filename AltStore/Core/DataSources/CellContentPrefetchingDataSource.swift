//
//  CellContentPrefetchingDataSource.swift
//  AltStore
//
//  Created by Magesh K on 8/9/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

@preconcurrency import UIKit

public protocol CellContentPrefetchingDataSource: AnyObject {
    associatedtype ContentType
    associatedtype CellType: UIView & CellContentCell
    associatedtype PrefetchContentType
    
    var prefetchItemCache: NSCache<AnyObject, AnyObject> { get }
    var prefetchHandler: ((ContentType, IndexPath) async throws -> PrefetchContentType?)? { get set }
    var prefetchCompletionHandler: ((CellType, PrefetchContentType?, IndexPath, Error?) -> Void)? { get set }
}

// MARK: - Displayed prefetch outcome (Foundation only)
@MainActor
func visiblePrefetchResult<Value>(_ load: @MainActor () async throws -> Value?) async -> Result<Value?, Error> {
    do { return .success(try await load()) }
    catch { return .failure(error) }
}
// MARK: - End displayed prefetch outcome

// Request ownership is changed only by UIKit callbacks or main-actor continuations.
// Distinct dictionaries keep UIKit's cancellation of speculative work from
// cancelling the load attached to an actual reusable cell.
final class CellPrefetchRequests<Key: Hashable> {
    private var active: [Key: (UUID, Task<Void, Never>)] = [:]

    func contains(_ key: Key) -> Bool { active[key] != nil }
    func owns(_ id: UUID, for key: Key) -> Bool { active[key]?.0 == id }

    func cancel(_ key: Key) {
        active.removeValue(forKey: key)?.1.cancel()
    }

    @discardableResult
    func start(_ key: Key, work: @escaping @MainActor (UUID) async -> Void) -> Task<Void, Never> {
        cancel(key)
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            guard self?.owns(id, for: key) == true, !Task.isCancelled else { return }
            await work(id)
            if self?.owns(id, for: key) == true {
                self?.active.removeValue(forKey: key)
            }
        }
        active[key] = (id, task)
        return task
    }

    deinit { for (_, task) in active.values { task.cancel() } }
}

// Arrays may contain Swift values; a second bridge to AnyObject is not a
// stable identity for those values. Never consider a matching index sufficient.
func cellPrefetchItemsMatch<T>(_ lhs: T, _ rhs: T) -> Bool {
    if (lhs as AnyObject) === (rhs as AnyObject) { return true }
    guard let a = lhs as? AnyHashable, let b = rhs as? AnyHashable else { return false }
    return a == b
}
