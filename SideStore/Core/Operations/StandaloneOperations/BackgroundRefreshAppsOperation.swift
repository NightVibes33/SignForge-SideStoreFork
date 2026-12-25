//
//  BackgroundRefreshAppsOperation.swift
//  AltStore
//
//  Created by Riley Testut on 7/6/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import CoreData


private extension CFNotificationName {
    static let requestAppState = CFNotificationName("com.altstore.RequestAppState" as CFString)
    static let appIsRunning = CFNotificationName("com.altstore.AppState.Running" as CFString)
    
    static func requestAppState(for appID: String) -> CFNotificationName {
        let name = String(CFNotificationName.requestAppState.rawValue) + "." + appID
        return CFNotificationName(name as CFString)
    }
    
    static func appIsRunning(for appID: String) -> CFNotificationName {
        let name = String(CFNotificationName.appIsRunning.rawValue) + "." + appID
        return CFNotificationName(name as CFString)
    }
}

private let ReceivedApplicationState: @convention(c) (CFNotificationCenter?, UnsafeMutableRawPointer?, CFNotificationName?, UnsafeRawPointer?, CFDictionary?) -> Void = { (center, observer, name, object, userInfo) in
    guard let name = name, let observer = observer else { return }
    
    let operation = unsafeBitCast(observer, to: BackgroundRefreshAppsOperation.self)
    operation.receivedApplicationState(notification: name)
}

final class BackgroundRefreshAppsOperation: BaseStandaloneOperation<OperationContext, [String: Result<InstalledApp, Error>]>, @unchecked Sendable {
    let installedApps: [InstalledApp]
    
    private let state = BackgroundRefreshState()
    var presentsFinishedNotification: Bool {
        get { state.presentsFinishedNotification }
        set { state.presentsFinishedNotification = newValue }
    }
    var ignoresServerNotFoundError: Bool = true
    
    private let refreshIdentifier: String = UUID().uuidString
    
    init(installedApps: [InstalledApp], context: OperationContext) throws {
        self.installedApps = installedApps
        try super.init(context: context)
    }
    
    override func execute(parentProgress: Progress?) async throws -> [String: Result<InstalledApp, Error>] {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[BackgroundRefreshAppsOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[BackgroundRefreshAppsOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        let dbContext = self.context.dbBackgroundContext

        do {
            try await super.executePreconditionCheck(parentProgress: parentProgress)
            self.setProgress(10)

            guard !self.installedApps.isEmpty else { throw OperationError.noInstalledApps }

            if UserDefaults.standard.enableEMPforWireguard {
                try await startEMProxy()
            }

            // Read registrations from their own context, then filter the app references
            // on that same queue. Darwin callback threads only use the lock-protected set.
            let registeredIDs = await dbContext.perform {
                self.installedApps.map(\.bundleIdentifier)
            }
            self.startListeningForRunningApps(registeredIDs)
            defer { self.stopListeningForRunningApps(registeredIDs) }

            // Allow running app notifications to arrive before checking the snapshot.
            try await Task.sleep(nanoseconds: 1_000_000_000)

            let running = state.runningApplications
            let filteredApps = await dbContext.perform {
                self.installedApps.filter { !running.contains($0.bundleIdentifier) }
            }

            if !running.isEmpty {
                self.verboseLog("[BackgroundRefreshAppsOperation] Skipping refreshing running apps: \(running.count)")
            }
            guard !filteredApps.isEmpty else {
                self.setProgress(100)
                self.scheduleFinishedRefreshingNotification(for: .success([:]), delay: 0)
                return [:]
            }
            let results = try await self.refresh(filteredApps)
            self.scheduleFinishedRefreshingNotification(for: .success(results), delay: 0)
            return results
        } catch {
            self.scheduleFinishedRefreshingNotification(for: .failure(error), delay: 0)
            throw error
        }
    }

    private func refresh(_ apps: [InstalledApp]) async throws -> [String: Result<InstalledApp, Error>] {
        return try await withCheckedThrowingContinuation { continuation in
            // Install the callback BEFORE the refresh starts. Fast setup failures and
            // empty selections can complete before AppManager.refresh returns.
            let group = RefreshGroup(dbContext: self.context.dbBackgroundContext)
            group.beginInstallationHandler = { [weak self, weak group] (installedApp) in
                guard let self = self, let group = group else { return }
                guard let context = installedApp.managedObjectContext else { return }
                let bundleID = context.performAndWait { installedApp.bundleIdentifier }
                guard bundleID == StoreApp.altstoreAppID else { return }
                
                if let error = group.context.error {
                    self.scheduleFinishedRefreshingNotification(for: .failure(error))
                } else {
                    var results = group.results
                    results[bundleID] = .success(installedApp)
                    self.scheduleFinishedRefreshingNotification(for: .success(results))
                }
            }
            group.completionHandler = { (results) in
                self.setProgress(100)
                continuation.resume(returning: results)
            }
            _ = AppManager.shared.refresh(apps, presentingViewController: nil, group: group)
        }
    }
    
    private func startListeningForRunningApps(_ bundleIDs: [String]) {
        let notificationCenter = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        
        for bundleID in bundleIDs {
            let appIsRunningNotification = CFNotificationName.appIsRunning(for: bundleID)
            CFNotificationCenterAddObserver(notificationCenter, observer, ReceivedApplicationState, appIsRunningNotification.rawValue, nil, .deliverImmediately)
            
            let requestAppStateNotification = CFNotificationName.requestAppState(for: bundleID)
            CFNotificationCenterPostNotification(notificationCenter, requestAppStateNotification, nil, nil, true)
        }
    }
    
    private func stopListeningForRunningApps(_ bundleIDs: [String]) {
        let notificationCenter = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        
        for bundleID in bundleIDs {
            let appIsRunningNotification = CFNotificationName.appIsRunning(for: bundleID)
            CFNotificationCenterRemoveObserver(notificationCenter, observer, appIsRunningNotification, nil)
        }
    }
    
    fileprivate func receivedApplicationState(notification: CFNotificationName) {
        let baseName = String(CFNotificationName.appIsRunning.rawValue)
        
        let appID = String(notification.rawValue).replacingOccurrences(of: baseName + ".", with: "")
        state.recordRunning(appID)
    }
    
    private func scheduleFinishedRefreshingNotification(for result: Result<[String: Result<InstalledApp, Error>], Error>, delay: TimeInterval = 5) {
        func scheduleFinishedRefreshingNotification() {
            #if !os(tvOS)
            self.cancelFinishedRefreshingNotification()
            
            let content = UNMutableNotificationContent()
            
            var shouldPresentAlert = true
            
            do {
                let results = try result.get()
                shouldPresentAlert = !results.isEmpty
                
                for (_, result) in results {
                    guard case let .failure(error) = result else { continue }
                    throw error
                }
                
                content.title = NSLocalizedString("Refreshed Apps", comment: "")
                content.body = NSLocalizedString("App refresh finished.", comment: "")
            } catch let opError as OperationError {
                switch opError {
                case .noConnection, .noVPN, .noInstalledApps:
                    shouldPresentAlert = false
                default:
                    self.debugLog("Failed to refresh apps in background: \(opError)")
                    content.title = NSLocalizedString("Failed to Refresh Apps", comment: "")
                    content.body = opError.localizedDescription
                    shouldPresentAlert = true
                }
            } catch {
                self.debugLog("Failed to refresh apps in background: \(error)")
                content.title = NSLocalizedString("Failed to Refresh Apps", comment: "")
                content.body = error.localizedDescription
                shouldPresentAlert = true
            }

            if shouldPresentAlert {
                // Using nil if delay == 0 fixes race condition where multiple notifications can appear (or none).
                let trigger = delay == 0 ? nil : UNTimeIntervalNotificationTrigger(timeInterval: delay + 1, repeats: false)
                
                let request = UNNotificationRequest(identifier: self.refreshIdentifier, content: content, trigger: trigger)
                UNUserNotificationCenter.current().add(request)
                
                if delay > 0 {
                    Task {
                        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
                        // If app is still running at this point, we schedule another notification with same identifier.
                        // This prevents the currently scheduled notification from displaying, and starts another countdown timer.
                        // First though, make sure there _is_ still a pending request, otherwise it's been cancelled
                        // and we should stop polling.
                        guard requests.contains(where: { $0.identifier == self.refreshIdentifier }) else { return }
                        
                        scheduleFinishedRefreshingNotification()
                    }
                }
            }
            #else
            NotificationCenter.default.post(name: NSNotification.Name("TVTopShelfItemsDidChangeNotification"), object: nil)
            #endif
        }
        
        if self.presentsFinishedNotification {
            scheduleFinishedRefreshingNotification()
        }        
        
        // Save the refresh attempt independently of the install pipeline's pending mutations.
        // The same identifier can be recorded before self-install and again on completion.
        let historyContext = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        historyContext.performAndWait {
            self.saveRefreshAttempt(result: result, in: historyContext)
        }
    }

    private func saveRefreshAttempt(result: Result<[String: Result<InstalledApp, Error>], Error>, in context: NSManagedObjectContext) {
        do {
            let request = RefreshAttempt.fetchRequest()
            request.predicate = NSPredicate(format: "%K == %@", #keyPath(RefreshAttempt.identifier), refreshIdentifier)
            request.fetchLimit = 1

            if let attempt = try context.fetch(request).first {
                attempt.date = Date()
                do {
                    let results = try result.get()
                    for appResult in results.values { _ = try appResult.get() }
                    attempt.isSuccess = true
                    attempt.errorDescription = nil
                } catch {
                    attempt.isSuccess = false
                    attempt.errorDescription = error.localizedDescription
                }
            } else {
                _ = RefreshAttempt(identifier: refreshIdentifier, result: result, context: context)
            }

            try context.save()
        } catch {
            debugLog("Failed to save refresh attempt. \(error.localizedDescription)")
        }
    }
    
    private func cancelFinishedRefreshingNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [self.refreshIdentifier])
    }
}

// MARK: - BackgroundRefreshState
// Accessed by the refresh worker, AppIntents/Shortcuts handoff and Darwin callback threads.
final class BackgroundRefreshState: @unchecked Sendable {
    private let lock = NSLock()
    private var shouldPresent = true
    private var running: Set<String> = []

    var presentsFinishedNotification: Bool {
        get { lock.withLock { shouldPresent } }
        set { lock.withLock { shouldPresent = newValue } }
    }

    var runningApplications: Set<String> { lock.withLock { running } }

    func recordRunning(_ bundleIdentifier: String) {
        lock.withLock { _ = running.insert(bundleIdentifier) }
    }
}
