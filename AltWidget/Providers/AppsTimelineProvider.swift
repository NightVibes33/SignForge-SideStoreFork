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
            let timeline = Timeline(entries: entries, policy: .atEnd)
            return timeline
        }
        catch
        {
            debugLog("Failed to prepare widget timeline: \(error)")
            
            let entry = Entry(date: Date(), apps: [], context: context)
            let timeline = Timeline(entries: [entry], policy: .atEnd)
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
        
        let currentDate = Calendar.current.startOfDay(for: Date())
        let numberOfDays = lastExpiringApp.expirationDate.numberOfCalendarDays(since: currentDate)
        
        // Generate a timeline consisting of one entry per day.
        var entries: [AppsEntry<T>] = []
        
        switch numberOfDays
        {
        case ..<0:
            let entry = Entry(date: currentDate, relevance: TimelineEntryRelevance(score: 0.0), apps: snapshots, context: context)
            entries.append(entry)
            
        default:
            // To reduce memory consumption, we only generate entries for the next week. This includes:
            // * 1 for each day the "least expired" app is valid (up to 7)
            // * 1 "0 days remaining"
            // * 1 "Expired"
            
            let numberOfEntries = min(numberOfDays, 7) + 2
            
            let appEntries = (0 ..< numberOfEntries).map { (dayOffset) -> Entry in
                let entryDate = Calendar.current.date(byAdding: .day, value: dayOffset, to: currentDate) ?? currentDate.addingTimeInterval(Double(dayOffset) * 60 * 60 * 24)
                                
                let score = WidgetRelevancePolicy.score(
                    on: entryDate,
                    firstRefresh: firstExpiringApp.refreshedDate,
                    firstExpiry: firstExpiringApp.expirationDate,
                    lastExpiry: lastExpiringApp.expirationDate
                )

                let entry = Entry(date: entryDate, relevance: TimelineEntryRelevance(score: score), apps: snapshots, context: context)
                return entry
            }
            
            entries.append(contentsOf: appEntries)
        }
        
        return entries
    }
    
}

typealias Intent = ViewAppIntent

class AppsTimelineProvider: AppsTimelineProviderBase<Intent>, IntentTimelineProvider
{
    func getSnapshot(for intent: Intent, in context: Context, completion: @escaping (AppsEntry<Intent>) -> Void)
    {
        debugLog("[AppsTimelineProvider] Legacy getSnapshot for app: \(intent.app?.identifier ?? "default")")
        Task {
            let snapshot = await self.snapshot(for: .selected(intent.app?.identifier), in: intent)
            completion(snapshot)
        }
    }
    
    func getTimeline(for intent: Intent, in context: Context, completion: @escaping (Timeline<AppsEntry<Intent>>) -> Void)
    {
        debugLog("[AppsTimelineProvider] Legacy getTimeline for app: \(intent.app?.identifier ?? "default")")
        Task {
            let timeline = await self.timeline(for: .selected(intent.app?.identifier), in: intent)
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
        guard entryDay <= calendar.startOfDay(for: lastExpiry) else { return 0 }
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

    func items(in snapshot: WidgetDataSnapshot, fallback: String) -> [WidgetAppItem] {
        switch self {
        case .selected(let explicit):
            let id = explicit ?? snapshot.activeApps.first?.bundleIdentifier ?? fallback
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
