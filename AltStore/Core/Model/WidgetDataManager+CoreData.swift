//
//  WidgetDataManager+CoreData.swift
//  AltStore
//
//  Created by Magesh K on 8/8/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

@preconcurrency import UIKit
import CoreData
import SideSign

extension WidgetDataManager {
    public static func publishCurrentInstalledAppsIfNeeded(in context: NSManagedObjectContext) async {
        let ticket = WidgetDataManager.shared.publicationOrder.issue()
        // This launch/foreground check compares committed data only. Avoid decoding icons and
        // comparing PNGs on the view context (and therefore on the UI thread).
        let checkContext = await context.performAsync { () -> NSManagedObjectContext in
            guard context.concurrencyType == .mainQueueConcurrencyType,
                  let coordinator = context.persistentStoreCoordinator else { return context }
            let reader = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            reader.persistentStoreCoordinator = coordinator
            return reader
        }
        await publish(in: checkContext, onlyIfChanged: true, ticket: ticket)
    }

    private static func currentIcon(for app: InstalledApp) -> UIImage? {
        if app.bundleIdentifier == StoreApp.altstoreAppID {
            return ALTApplication(fileURL: Bundle.Info.activeBundleURL)?.icon ?? UIImage(named: "SideStore")
        }
        return ALTApplication(fileURL: app.fileURL)?.icon
    }

    public static func publishCurrentInstalledApps(in context: NSManagedObjectContext) async {
        let ticket = WidgetDataManager.shared.publicationOrder.issue()
        await publish(in: context, onlyIfChanged: false, ticket: ticket)
    }

    private static func publish(in context: NSManagedObjectContext, onlyIfChanged: Bool, ticket: UInt64) async {
        await context.performAsync {
            let activeFetch = InstalledApp.activeAppsFetchRequest()
            activeFetch.returnsObjectsAsFaults = false

            let allFetch = InstalledApp.fetchRequest()
            allFetch.returnsObjectsAsFaults = false
            let activeApps: [InstalledApp]
            let allApps: [InstalledApp]
            do {
                activeApps = try context.fetch(activeFetch)
                allApps = try context.fetch(allFetch)
            } catch {
                // Do not overwrite the last good snapshot with a failed fetch represented as [].
                print("[WidgetDataManager] Could not fetch widget apps; preserving previous snapshot")
                return
            }

            let sortedActiveApps = activeApps.sorted { ($0.name, $0.bundleIdentifier) < ($1.name, $1.bundleIdentifier) }
            let sortedAllApps = allApps.sorted { ($0.name, $0.bundleIdentifier) < ($1.name, $1.bundleIdentifier) }

            let activeItems = sortedActiveApps.map { app in
                WidgetAppItem(
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    expirationDate: app.expirationDate,
                    refreshedDate: app.refreshedDate,
                    tintColorHex: app.storeApp?.tintColor?.hexString
                )
            }

            let allItems = sortedAllApps.map { app in
                WidgetAppItem(
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    expirationDate: app.expirationDate,
                    refreshedDate: app.refreshedDate,
                    tintColorHex: app.storeApp?.tintColor?.hexString
                )
            }

            let manager = WidgetDataManager.shared
            manager.publicationOrder.commit(ticket) {
                let cached = onlyIfChanged ? manager.readSnapshot() : nil
                let metadataMatches = cached?.activeApps == activeItems && cached?.allApps == allItems
                var icons: [String: UIImage] = [:]
                for app in sortedAllApps {
                    if let icon = currentIcon(for: app),
                       !metadataMatches || manager.isCachedIconStale(icon, for: app.bundleIdentifier) {
                        icons[app.bundleIdentifier] = icon
                    }
                }
                if metadataMatches && icons.isEmpty { return true }
                return manager.publishWidgetData(activeItems: activeItems, allItems: allItems, icons: icons)
            }
        }
    }
}
