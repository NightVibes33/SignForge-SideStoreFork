//
//  PaginationIntent.swift
//  AltStore
//
//  Created by Magesh K on 08/01/25.
//  Copyright © 2025 SideStore. All rights reserved.
//

import AppIntents
import Intents
import WidgetKit

@available(iOS 17, *)
class PaginationIntent: AppIntent, @unchecked Sendable {
        
    static var title: LocalizedStringResource = "Page Navigation Intent"
    static var isDiscoverable: Bool = false
    
    @Parameter(title: "widgetID")
    var widgetID: Int

    @Parameter(title: "Direction")
    var direction: String

    @Parameter(title: "widgetKind")
    var widgetKind: String

    required init(){}
    
    // NOTE: widgetID here means the configurable value using edit widget button
    //       but widgetKind is the kind set in when instantiating the widget configuration
    init(_ widgetID: Int?, _ direction: Direction,  _ widgetKind: String){
        // if id was not passed in, then we assume the widget isn't customized yet
        // hence we use the common ID, if this is not present in registry of PageInfoManager
        // then it will return nil, triggering to show first page in the provider
        self.widgetID = widgetID ?? WidgetUpdateIntent.COMMON_WIDGET_ID
        self.direction = direction.rawValue
        self.widgetKind = widgetKind
        debugLog("[PaginationIntent] Initialized with widgetID: \(self.widgetID), direction: \(self.direction), widgetKind: \(self.widgetKind)")
    }
    
    func perform() async throws -> some IntentResult {
        debugLog("[PaginationIntent] Performing pagination intent: widgetKind=\(widgetKind), widgetID=\(widgetID), direction=\(direction)")
        if let direction = Direction(rawValue: direction) {
            PageInfoManager.shared.navigate(kind: widgetKind, id: widgetID, forward: direction == .down)
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        }
        return .result()
    }
}
