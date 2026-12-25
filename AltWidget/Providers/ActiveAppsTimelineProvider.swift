//
//  ActiveAppsTimelineProvider.swift
//  AltStore
//
//  Created by Magesh K on 10/01/25.
//  Copyright © 2025 SideStore. All rights reserved.
//

import WidgetKit

protocol WidgetInfo{
    var ID: Int? { get }
}

@available(iOS 17, *)
class ActiveAppsTimelineProvider<T:  WidgetInfo>: AppsTimelineProviderBase<WidgetInfo> {
    public struct WidgetData: WidgetInfo {
        let ID: Int?
    }

    let widgetKind: String
    
    init(widgetKind: String){
        self.widgetKind = widgetKind
        debugLog("[ActiveAppsTimelineProvider] Initialized for widgetKind: \(widgetKind)")
    }
    
    override func getUpdatedData(_ apps: [AppSnapshot], _ context: WidgetInfo?) -> [AppSnapshot] {
        let perPage = Int(ActiveAppsWidget.Constants.MAX_ROWS_PER_PAGE)
        guard let context = context else { return Array(apps.prefix(perPage)) }
        let range = PageInfoManager.shared.range(kind: widgetKind,
            id: context.ID ?? WidgetUpdateIntent.COMMON_WIDGET_ID,
            count: apps.count, perPage: perPage)
        return Array(apps[range])
    }
}

/// TimelineProvider for WidgetAppIntentConfiguration widget type
@available(iOS 17, *)
extension ActiveAppsTimelineProvider: AppIntentTimelineProvider {
    
    typealias Intent = WidgetUpdateIntent

    func snapshot(for intent: Intent, in context: Context) async -> AppsEntry<WidgetInfo> {
        debugLog("[ActiveAppsTimelineProvider] AppIntent snapshot for intent ID: \(String(describing: intent.ID)) (context.isPreview: \(context.isPreview))")
        // system retains the previously configured ID value and posts the same here
        let widgetData = WidgetData(ID: intent.ID)
        
        let bundleIDs = await super.fetchActiveAppBundleIDs()
        let snapshot = await self.snapshot(for: bundleIDs, in: widgetData)
        
        return snapshot
    }
    
    func timeline(for intent: Intent, in context: Context) async -> Timeline<AppsEntry<WidgetInfo>> {
        debugLog("[ActiveAppsTimelineProvider] AppIntent timeline for intent ID: \(String(describing: intent.ID)) (context.isPreview: \(context.isPreview))")
        // system retains the previously configured ID value and posts the same here
        let widgetData = WidgetData(ID: intent.ID)

        let bundleIDs = await self.fetchActiveAppBundleIDs()
        let timeline = await self.timeline(for: bundleIDs, in: widgetData)

        return timeline
    }
}
