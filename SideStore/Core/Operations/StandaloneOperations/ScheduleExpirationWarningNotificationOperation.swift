//
//  ScheduleExpirationWarningNotificationOperation.swift
//  SideStore
//
//  Created by Magesh K on 30/07/26.
//  Copyright © 2026 AltStore. All rights reserved.
//

import UserNotifications
import Foundation

final class ScheduleExpirationWarningNotificationOperation: BaseStandaloneOperation<StandaloneOperationContext, Bool>, @unchecked Sendable {
    let installedApp: InstalledApp

    init(installedApp: InstalledApp, context: StandaloneOperationContext) throws {
        self.installedApp = installedApp
        try super.init(context: context)
    }

    override func execute(parentProgress: Progress?) async throws -> Bool {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[ScheduleExpirationWarningNotificationOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[ScheduleExpirationWarningNotificationOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        self.setProgress(10)

        let center = UNUserNotificationCenter.current()
        let now = Date()
        guard let db = installedApp.managedObjectContext else {
            throw OperationError.invalidParameters("Cannot read the app expiration date.")
        }
        self.setProgress(30)
        let expirationDate = db.performAndWait { installedApp.expirationDate }

        let milestones: [(id: String, timeBeforeExp: TimeInterval, title: String, body: String)] = [
            ("24h", 24 * 60 * 60, "SideStore Expiring Soon", "SideStore will expire in 24 hours. Open the app and refresh it to prevent it from expiring."),
            ("6h",   6 * 60 * 60, "SideStore Expiring Extremely Soon", "SideStore will expire in 6 hours! Refresh now to prevent expiration."),
            ("0h",   0,           "SideStore Expired", "SideStore has expired. Please refresh or reinstall the app.")
        ]

        self.setProgress(50)

        let startProgress = self.progress.completedUnitCount
        let endProgress: Int64 = 95
        #if !os(tvOS)
        let range = endProgress - startProgress
        let count = milestones.count
        var firstSchedulingError: Error?
        
        for (index, milestone) in milestones.enumerated() {
            if range > 0 {
                let percent = startProgress + Int64(Double(index + 1) / Double(count) * Double(range))
                self.setProgress(percent)
            }
            
            let identifier = "\(AppManager.expirationWarningNotificationID).\(milestone.id)"
            let targetDate = expirationDate.addingTimeInterval(-milestone.timeBeforeExp)
            let triggerInterval = targetDate.timeIntervalSince(now)

            // Skip milestones that are already in the past
            guard triggerInterval > 0 else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                continue
            }

            let content = UNMutableNotificationContent()
            content.title = NSLocalizedString(milestone.title, comment: "")
            content.body = NSLocalizedString(milestone.body, comment: "")
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: triggerInterval, repeats: false)
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

            do {
                try await center.add(request)
            } catch {
                if firstSchedulingError == nil { firstSchedulingError = error }
                debugLog("[ScheduleExpirationWarningNotificationOperation] Failed to schedule notification '\(identifier)': \(error)")
            }
        }
        if let firstSchedulingError { throw firstSchedulingError }
        #else
        NotificationCenter.default.post(name: NSNotification.Name("TVTopShelfItemsDidChangeNotification"), object: nil)
        #endif
        self.setProgress(100)
        return true
    }
}
