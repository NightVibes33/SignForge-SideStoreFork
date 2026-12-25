//
//  PageInfoManager.swift
//  AltStore
//
//  Created by Magesh K on 11/01/25.
//  Copyright © 2025 SideStore. All rights reserved.
//

import Foundation

/// Value-only per-widget state. Navigation may arrive before the first timeline;
/// consume ordered presses once, and always clamp against the *current* app count.
final class PageInfoManager: @unchecked Sendable {
    static let shared = PageInfoManager()
    private struct Key: Hashable { let kind: String; let id: Int }
    private struct State { var page = 0; var pending: [Bool] = [] }
    private var states: [Key: State] = [:]
    private let lock = NSLock()

    func navigate(kind: String, id: Int, forward: Bool) {
        lock.lock(); defer { lock.unlock() }
        states[Key(kind: kind, id: id), default: State()].pending.append(forward)
    }

    func range(kind: String, id: Int, count: Int, perPage: Int) -> Range<Int> {
        guard perPage > 0, count >= 0 else { return 0..<0 }
        lock.lock(); defer { lock.unlock() }
        let key = Key(kind: kind, id: id)
        var state = states[key] ?? State()
        let last = count == 0 ? 0 : (count - 1) / perPage
        state.page = min(state.page, last)
        for forward in state.pending {
            if forward && state.page < last { state.page += 1 }
            if !forward && state.page > 0 { state.page -= 1 }
        }
        state.pending.removeAll(keepingCapacity: false)
        states[key] = state
        let first = state.page * perPage
        return first..<(first + min(perPage, count - first))
    }
}
