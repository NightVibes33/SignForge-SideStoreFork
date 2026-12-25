//
//  RefreshAppOperation.swift
//  AltStore
//
//  Created by Riley Testut on 2/27/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//

import Foundation
import CoreData
import SideSign

final class RefreshAppOperation: BasePipelineOperation<InstallAppOperationContext, InstalledApp>, @unchecked Sendable {
    
    override func execute(parentProgress: Progress?) async throws -> InstalledApp {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[RefreshAppOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[RefreshAppOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        
        guard let profiles = self.context.provisioningProfiles else {
            throw OperationError.invalidParameters("RefreshAppOperation.execute: self.context.provisioningProfiles is nil")
        }
        
        guard let appBundle = self.context.targetAppBundle else {
            throw OperationError.invalidParameters("RefreshAppOperation: context.targetAppBundle is nil")
        }
        guard let dates = RefreshDates(profiles: profiles, targetID: self.context.targetBundleIdentifier,
                                       originalID: appBundle.bundleIdentifier) else {
            throw OperationError.invalidParameters("The main app profile is missing from the refresh result.")
        }
        self.setProgress(10)
        
        if self.context.isCellularRefreshGroup {
            debugLog("[RefreshAppOperation] Queueing \(self.context.bundleIdentifier) into batch profile injection (isCellularRefreshGroup = true)")
            guard let app = self.context.installedApp else {
                throw OperationError.invalidParameters("RefreshAppOperation: context.installedApp is nil")
            }
            self.context.sharedContext.addPendingProfileBatch(PendingProfileBatch(
                bundleID: self.context.bundleIdentifier,
                profiles: profiles.values.map { $0.data },
                app: app,
                dates: dates,
                certStatus: self.context.targetCertStatus
            ))
            self.setProgress(85)
            return app
        }
        
        do {
            await CellularRefreshManager.shared.turnOffDataIfNeeded()
            for p in profiles {
                try await installProvisioningProfiles(p.value.data)
            }
            await CellularRefreshManager.shared.turnOnDataIfNeeded()
        } catch {
            await CellularRefreshManager.shared.turnOnDataIfNeeded()
            throw error
        }
        
        self.setProgress(80)
        let dbContext = self.context.dbBackgroundContext
        
        let installedApp = try await dbContext.perform {
            try self.updateInstalledApp(for: appBundle, dates: dates, in: dbContext)
        }
        
        self.setProgress(100)
        return installedApp
    }
    
    private func updateInstalledApp(for appBundle: ALTApplication, dates: RefreshDates, in dbContext: NSManagedObjectContext) throws -> InstalledApp {
        self.setProgress(self.progress.completedUnitCount + 1)
        
        guard let mainApp = self.context.installedApp,
              let installedApp = dbContext.object(with: mainApp.objectID) as? InstalledApp else {
            throw OperationError.invalidParameters("Could not find installed database record for '\(appBundle.name)'")
        }
        dates.apply(to: installedApp)
        
        if let certStatus = self.context.targetCertStatus {
            installedApp.certificateStatus = certStatus
        }

        return installedApp
    }
}

struct RefreshDates: Sendable {
    struct Dates: Sendable {
        let refreshed: Date
        let expiry: Date
    }
    let main: Dates
    let byID: [String: Dates]
    let originalID: String
    let targetID: String

    init?(profiles: [String: ALTProvisioningProfile], targetID: String, originalID: String) {
        let byID = profiles.mapValues { Dates(refreshed: $0.creationDate, expiry: $0.expirationDate) }
        guard let main = byID[targetID] else { return nil }
        self.main = main
        self.byID = byID
        self.originalID = originalID
        self.targetID = targetID
    }

    // Call only on the installed app's managed object context.
    func apply(to app: InstalledApp) {
        app.refreshedDate = main.refreshed
        app.expirationDate = main.expiry
        for ext in app.appExtensions {
            let id = ext.bundleIdentifier
            let mappedID = id.hasPrefix(originalID + ".") ? targetID + String(id.dropFirst(originalID.count)) : id
            if let dates = byID[mappedID] {
                ext.refreshedDate = dates.refreshed
                ext.expirationDate = dates.expiry
            }
        }
    }
}
