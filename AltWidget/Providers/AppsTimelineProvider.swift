//
//  AppsTimelineProvider.swift
//  AltWidgetExtension
//
//  Created by Riley Testut on 8/23/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

import WidgetKit

struct AppsEntry<T>: TimelineEntry
{
    var date: Date
    var relevance: TimelineEntryRelevance?
    
    var apps: [AppSnapshot]
    var isPlaceholder: Bool = false
    
    var context: T?
}

class AppsTimelineProviderBase<T>
{
    typealias Entry = AppsEntry<T>
    
    func placeholder(in context: TimelineProviderContext) -> AppsEntry<T>
    {
        debugLog("[AppsTimelineProviderBase] placeholder requested (isPreview: \(context.isPreview))")
        return Entry(date: Date(), apps: [], isPlaceholder: true)
    }
    
    func snapshot(for selection: WidgetAppSelection, in context: T? = nil) async -> AppsEntry<T>
    {
        debugLog("[AppsTimelineProvider] Snapshot requested")
        do
        {
            try await self.prepare()
            
            let apps = self.fetchApps(for: selection, in: context)
            
            verboseLog("[AppsTimelineProvider] Prepared snapshot entry with \(apps.count) app(s)")
            let entry = Entry(date: Date(), apps: apps, context: context)
            return entry
        }
        catch
        {
            debugLog("Failed to prepare widget snapshot: \(error)")
            
            let entry = Entry(date: Date(), apps: [], context: context)
            return entry
        }
    }
    
    func timeline(for selection: WidgetAppSelection, in context: T? = nil) async -> Timeline<AppsEntry<T>>
    {
        debugLog("[AppsTimelineProvider] Timeline requested")
        do
        {
            try await self.prepare()
            
            let apps = self.fetchApps(for: selection, in: context)

            let entries = self.makeEntries(for: apps, in: context)
            verboseLog("[AppsTimelineProvider] Generated timeline with \(entries.count) entries")
            // A single empty or fully expired entry has no future transition.
            // Back off instead of immediately asking WidgetKit for the same entry.
            let policy: TimelineReloadPolicy = entries.count > 1 ? .atEnd : .after(Date().addingTimeInterval(3600))
            let timeline = Timeline(entries: entries, policy: policy)
            return timeline
        }
        catch
        {
            debugLog("Failed to prepare widget timeline: \(error)")
            
            let entry = Entry(date: Date(), apps: [], context: context)
            let timeline = Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(3600)))
            return timeline
        }
    }
    
    func visibleItems(_ apps: [WidgetAppItem], _ context: T?) -> [WidgetAppItem]{
        // override in subclasses as required
        return apps
    }
}

extension AppsTimelineProviderBase
{
    private func prepare() async throws
    {
        // No-op in push-pull architecture: widget snapshot JSON is read directly from App Group container.
    }
    
    private func fetchApps(for selection: WidgetAppSelection, in context: T?) -> [AppSnapshot]
    {
        let snapshot = WidgetDataManager.shared.fetchSnapshot()
        let items = selection.items(in: snapshot, fallback: Bundle.Info.storeAppBundleIdentifier)
        // AppSnapshot.init(item:) opens the cached icon. Never open off-page images.
        return visibleItems(items, context).map { AppSnapshot(item: $0) }
    }
    
    func makeEntries(for snapshots: [AppSnapshot], in context: T? = nil) -> [AppsEntry<T>]
    {
        let sortedAppsByExpirationDate = snapshots.sorted { $0.expirationDate < $1.expirationDate }
        guard let firstExpiringApp = sortedAppsByExpirationDate.first, let lastExpiringApp = sortedAppsByExpirationDate.last else {
            return [Entry(date: Date(), apps: [], context: context)]
        }
        
        let dates = WidgetTimelineClock.entryDates(expirations: snapshots.map(\.expirationDate), now: Date())
        return dates.map { date in
            let score = WidgetRelevancePolicy.score(on: date,
                firstRefresh: firstExpiringApp.refreshedDate,
                firstExpiry: firstExpiringApp.expirationDate,
                lastExpiry: lastExpiringApp.expirationDate)
            return Entry(date: date, relevance: TimelineEntryRelevance(score: score), apps: snapshots, context: context)
        }
    }
    
}

typealias Intent = ViewAppIntent

class AppsTimelineProvider: AppsTimelineProviderBase<Intent>, IntentTimelineProvider
{
    private let defaultToStore: Bool

    init(defaultToStore: Bool = false) {
        self.defaultToStore = defaultToStore
        super.init()
    }

    private func selection(for intent: Intent) -> WidgetAppSelection {
        defaultToStore ? .hostUnlessSelected(intent.app?.identifier) : .selected(intent.app?.identifier)
    }

    func getSnapshot(for intent: Intent, in context: Context, completion: @escaping (AppsEntry<Intent>) -> Void)
    {
        debugLog("[AppsTimelineProvider] Legacy getSnapshot for app: \(intent.app?.identifier ?? "default")")
        Task {
            let snapshot = await self.snapshot(for: self.selection(for: intent), in: intent)
            completion(snapshot)
        }
    }
    
    func getTimeline(for intent: Intent, in context: Context, completion: @escaping (Timeline<AppsEntry<Intent>>) -> Void)
    {
        debugLog("[AppsTimelineProvider] Legacy getTimeline for app: \(intent.app?.identifier ?? "default")")
        Task {
            let timeline = await self.timeline(for: self.selection(for: intent), in: intent)
            completion(timeline)
        }
    }
    
}

// Modern AppIntents-based provider for AppDetailWidget on iOS 17+.
// Replaces AppsTimelineProvider (IntentTimelineProvider) which uses the legacy
// SiriKit Intents framework that breaks containerBackground on iOS 17+.
@available(iOS 17.0, *)
class SelectAppTimelineProvider: AppsTimelineProviderBase<SelectAppIntent>, AppIntentTimelineProvider
{
    typealias Intent = SelectAppIntent

    func snapshot(for intent: SelectAppIntent, in context: Context) async -> AppsEntry<SelectAppIntent>
    {
        debugLog("[SelectAppTimelineProvider] AppIntent snapshot for app: \(intent.app?.id ?? "none") (isPreview: \(context.isPreview))")
        return await self.snapshot(for: .selected(intent.app?.id), in: intent)
    }

    func timeline(for intent: SelectAppIntent, in context: Context) async -> Timeline<AppsEntry<SelectAppIntent>>
    {
        debugLog("[SelectAppTimelineProvider] AppIntent timeline for app: \(intent.app?.id ?? "none") (isPreview: \(context.isPreview))")
        return await self.timeline(for: .selected(intent.app?.id), in: intent)
    }

}

// MARK: - WidgetRelevancePolicy
enum WidgetRelevancePolicy {
    static func score(on day: Date, firstRefresh: Date, firstExpiry: Date, lastExpiry: Date, calendar: Calendar = .current) -> Float {
        let entryDay = calendar.startOfDay(for: day)
        let refreshDay = calendar.startOfDay(for: firstRefresh)
        let expiryDay = calendar.startOfDay(for: firstExpiry)
        guard day < lastExpiry else { return 0 }
        guard entryDay < expiryDay else { return 1 }
        let lifetime = calendar.dateComponents([.day], from: refreshDay, to: expiryDay).day ?? 0
        let elapsed = calendar.dateComponents([.day], from: refreshDay, to: entryDay).day ?? 0
        guard lifetime > 0 else { return 0 }
        return Float(min(max(0, elapsed + 1), lifetime + 1)) / Float(lifetime + 1)
    }
}

// Resolve active IDs, defaults and displayed metadata from the same atomic JSON read.
enum WidgetAppSelection {
    case active
    case selected(String?)
    case hostUnlessSelected(String?)

    func items(in snapshot: WidgetDataSnapshot, fallback: String) -> [WidgetAppItem] {
        switch self {
        case .selected(let explicit):
            let id = explicit ?? snapshot.activeApps.first?.bundleIdentifier ?? fallback
            return snapshot.allApps.first { $0.bundleIdentifier == id }.map { [$0] } ?? []
        case .hostUnlessSelected(let explicit):
            let id = explicit ?? fallback
            return snapshot.allApps.first { $0.bundleIdentifier == id }.map { [$0] } ?? []
        case .active:
            guard !snapshot.activeApps.isEmpty else {
                return snapshot.allApps.first { $0.bundleIdentifier == fallback }.map { [$0] } ?? []
            }
            return snapshot.activeApps.sorted {
                ($0.name, $0.bundleIdentifier) < ($1.name, $1.bundleIdentifier)
            }
        }
    }
}

enum WidgetTimelineClock {
    /// Start with the actual request time; midnight is too early for today's expired apps.
    /// Include both civil-day countdown boundaries and each visible app's exact expiry.
    static func entryDates(expirations: [Date], now: Date, calendar: Calendar = .current) -> [Date] {
        guard let latest = expirations.max(), latest > now else { return [now] }
        let today = calendar.startOfDay(for: now)
        guard let horizon = calendar.date(byAdding: .day, value: 7, to: today) else { return [now] }
        let end = min(latest, horizon)
        var entries: Set<Date> = [now]
        for offset in 1...7 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today), date <= end else { break }
            if date > now { entries.insert(date) }
        }
        for expiry in expirations where expiry > now && expiry <= end { entries.insert(expiry) }
        return entries.sorted()
    }
}
