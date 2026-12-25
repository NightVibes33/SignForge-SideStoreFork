//
//  PipelineRunner.swift
//  AltStore
//
//  Created by Magesh K on 8/3/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

@preconcurrency import UIKit
import CoreData
import SideSign


protocol PipelineProgress: Sendable{
    func progress(for operation: AppOperation) -> Progress?
    func reserveProgress(for operation: AppOperation, bundleID: String) -> Progress?
    func releaseProgress(_ token: Progress, forBundleID bundleID: String)
}
protocol PipelineExecutionContext: AnyObject, Sendable {
    var isActivelyManagingAnyApp: Bool { get }
}
protocol PipelineErrorLogger: AnyObject, Sendable {
    func log(_ error: Error, operation: LoggedError.Operation, app: AppProtocol)
    func getMappedError(for operation: AppOperation, error: Error) -> Error
}


// Pipeline based App Operations
final class PipelineRunner: Sendable
{
    let progress: PipelineProgress
    let context: PipelineExecutionContext
    let logger: PipelineErrorLogger
    let defaultEntitlements: [ALTEntitlement: any Sendable]
    
    init(progress: PipelineProgress,
         context: PipelineExecutionContext,
         logger: PipelineErrorLogger,
         defaultEntitlements: [ALTEntitlement: any Sendable] = [:])
    {
        self.progress = progress
        self.context = context
        self.logger = logger
        self.defaultEntitlements = defaultEntitlements
    }
    
    @discardableResult
    func performSingleOperation(_ operation: AppOperation,
                                handler: PipelineExecutionHandler,
                                dbContext: NSManagedObjectContext,
                                completionHandler: @escaping (Result<InstalledApp, Error>) -> Void) -> RefreshGroup
    {
        let group = RefreshGroup(dbContext: dbContext)
        group.completionHandler = { [weak group] (results) in
            do
            {
                guard let result = results.values.first else {
                    throw group?.error ?? OperationError.unknownResult
                }
                let installedApp = try result.get()
                completionHandler(.success(installedApp))
            }
            catch
            {
                completionHandler(.failure(error))
            }
        }
        debugLog("[AppManager] performSingleOperation started for: \(operation.bundleIdentifier)")
        group.activeTask = Task.detached {
            do {
                debugLog("[AppManager] performSingleOperation executing task for: \(operation.bundleIdentifier)")
                try await self.perform([operation], handler: handler, group: group)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    debugLog("[AppManager] performSingleOperation task CANCELLED for: \(operation.bundleIdentifier)")
                    completionHandler(.failure(OperationError.cancelled))
                    return
                }
                debugLog("[AppManager] performSingleOperation task failed for: \(operation.bundleIdentifier) with error: \(error)")
                completionHandler(.failure(error))
            }
        }
        
        return group
    }
    
    func performVoidOperation(_ operation: AppOperation,
                              handler: PipelineExecutionHandler,
                              dbContext: NSManagedObjectContext,
                              completionHandler: @escaping (Result<Void, Error>) -> Void)
    {
        self.performSingleOperation(operation, handler: handler, dbContext: dbContext) { (result) in
            switch result {
            case .success:
                completionHandler(.success(()))
            case .failure(let error):
                completionHandler(.failure(error))
            }
        }
    }
    
    @discardableResult
    func perform(_ operations: [AppOperation],
                 handler: PipelineExecutionHandler,
                 group: RefreshGroup) async throws -> RefreshGroup
    {
        // Claim ownership before any suspension point. A cancelled predecessor may
        // still be unwinding; it owns its bundle until its cleanup actually runs.
        var seenBundleIDs = Set<String>()
        var reservations: [(operation: AppOperation, bundleID: String, token: Progress)] = []
        for operation in operations {
            let id = operation.bundleIdentifier
            guard seenBundleIDs.insert(id).inserted else { continue }
            guard let token = progress.reserveProgress(for: operation, bundleID: id) else {
                group.set(.failure(OperationError.cancelled), forAppWithBundleIdentifier: id)
                continue
            }
            reservations.append((operation, id, token))
        }
        guard !reservations.isEmpty else { throw OperationError.cancelled }
        let operations = reservations.map { $0.operation }
        func releaseReservations() {
            for reservation in reservations {
                progress.releaseProgress(reservation.token, forBundleID: reservation.bundleID)
            }
        }
        
        let backgroundLease = PipelineBackgroundLease<UIBackgroundTaskIdentifier>()
        await MainActor.run {
            let taskID = UIApplication.shared.beginBackgroundTask(withName: "com.altstore.AppManager.perform") {
                if let expired = backgroundLease.takeForEnding(), expired != .invalid {
                    UIApplication.shared.endBackgroundTask(expired)
                }
            }
            // Handle expiration even if delivered before identifier registration.
            if let expired = backgroundLease.register(taskID), expired != .invalid {
                UIApplication.shared.endBackgroundTask(expired)
            }
        }
        
        // Disable the idleTimeout
        await MainActor.run {
            if !UIApplication.shared.isIdleTimerDisabled {
                UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.isIdleTimeoutDisableEnabled
            }
        }
        
        defer {
            releaseReservations()
            if let error = group.error {            // Mark error as-is
                for operation in operations {
                    group.set(.failure(error), forAppWithBundleIdentifier: operation.bundleIdentifier)
                }
            }
            
            
            // Re-enable idleTimeout if no more actions are running and end background task
            Task { @MainActor in
                if UIApplication.shared.isIdleTimerDisabled && !context.isActivelyManagingAnyApp {
                    UIApplication.shared.isIdleTimerDisabled = false
                }
                if let backgroundTaskID = backgroundLease.takeForEnding(), backgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTaskID)
                }
            }
        }
        
        /* Minimuxer Readiness Check */
        do {
            try await ensureMinimuxerReady()
        } catch let opError as OperationError {
            group.error = opError
            for operation in operations {
                let elapsed = CFAbsoluteTimeGetCurrent() - group.operationStartTime
                operation.logSummary(status: "FAILED", elapsed: elapsed, error: opError)
            }
            throw opError
        }
        
        group.progress.totalUnitCount = Int64(operations.count * 100)
        group.progress.completedUnitCount = 1
        
        for reservation in reservations {
            group.progress.addChild(reservation.token, withPendingUnitCount: 100)
        }
        
        
        /* Preflight SideStore specific validations */
        let unhandledOperations = operations.filter { operation in
            let isSideStore = (operation.app as? ALTApplication)?.isAltStoreApp == true ||
                               operation.bundleIdentifier.isAltStoreAppID
            
            if isSideStore {
                return handler.preflightChecksHandler.isResignActive == true
            }
            return true
        }
        
        do {
            let preflightContext = StandaloneOperationContext(steps: .preflightChecks, dbBackgroundContext: group.dbContext)
            let validateOp = try PreflightChecksOperation(
                operations: unhandledOperations,
                handler: handler.preflightChecksHandler,
                context: preflightContext
            )
            try await validateOp.execute()
        } catch {
            group.error = error
            for operation in operations {
                let elapsed = CFAbsoluteTimeGetCurrent() - group.operationStartTime
                operation.logSummary(status: "FAILED", elapsed: elapsed, error: error)
            }
            throw error
        }
        
        
        let operationsCount = operations.count
        let isCellularRefreshGroup = (operationsCount >= 2 && CellularRefreshManager.shared.isCellularMode)
        group.isCellularRefreshGroup = isCellularRefreshGroup
        debugLog("[PipelineRunner] Configured pipeline for \(operationsCount) operation(s): isCellularRefreshGroup = \(isCellularRefreshGroup) (isCellularMode = \(CellularRefreshManager.shared.isCellularMode))")

        // run the operation pipeline
        try await withThrowingTaskGroup(of: Void.self) { taskGroup in
            for operation in operations {
                taskGroup.addTask {
                    try await self.performOperation(for: operation, handler: handler, group: group, operationsCount: operationsCount)
                }
            }
            while let _ = try await taskGroup.next() {}
        }

        // Queued refreshes haven't touched the device or saved their new expiration dates yet.
        // Complete them only after each standalone batch acknowledges installation and persistence.
        if isCellularRefreshGroup && operationsCount >= 2 && !group.sharedContext.pendingProfiles.isEmpty {
            let pending = group.sharedContext.pendingProfiles
            let completionState = PipelineBatchCompletions()
            var batchError: Error?
            do {
                debugLog("[PipelineRunner] Starting batch profile injection for \(pending.count) app(s)...")
                let injectContext = StandaloneOperationContext(steps: .injectBatchProfiles, dbBackgroundContext: group.dbContext)
                let injectOp = try InjectBatchProfilesOperation(
                    batches: Array(pending.values),
                    context: injectContext,
                    onAppCompleted: { [weak self] bundleID in
                        completionState.record(bundleID)
                        if let op = operations.first(where: { $0.bundleIdentifier == bundleID }) {
                            self?.progress.progress(for: op)?.completedUnitCount = 100
                        }
                    }
                )
                try await injectOp.execute()
            } catch {
                batchError = error
            }

            for operation in operations {
                let bundleID = operation.bundleIdentifier
                guard let batch = pending[bundleID] else { continue }
                // Entries are acknowledged only by the batch's individual callback.
                if completionState.contains(bundleID), let result = batch.app {
                    await publishCommittedOperation(result, bundleID: bundleID, operation: operation, group: group)
                } else {
                    let error = batchError ?? OperationError.unknownResult
                    recordFailure(error, operation: operation, group: group)
                }
            }
        }

        // A completion may synchronously enqueue a retry. Stale deferred cleanup
        // cannot remove its new token because release checks object identity.
        releaseReservations()
        await MainActor.run {
            group.completionHandler?(group.results)
        }
        
        return group
    }
    
    func performOperation(for operation: AppOperation, handler: PipelineExecutionHandler, group: RefreshGroup, operationsCount: Int = 1) async throws {
        debugLog("[AppManager] performOperation: Starting execution for app: \(operation.bundleIdentifier)")
        defer {
            // request update view context's in-mem coredata caches (coz we worked so far on bg context)
            Task { @MainActor in
                DatabaseManager.shared.viewContext.processPendingChanges()
            }
        }
        let operationID = operation.bundleIdentifier
        do {
            let result = try await self.performPipeline(for: operation, handler: handler, group: group, operationsCount: operationsCount)
            // Last step in a cellular fast-refresh pipeline may only enqueue a batch.
            // It has not completed the device operation at this point.
            if group.isCellularRefreshGroup, group.sharedContext.pendingProfiles[operationID] != nil {
                return
            }

            let dbContext = group.dbContext
            let bundleID: String
            if let resultContext = result.managedObjectContext {
                bundleID = await resultContext.perform {
                    result.isDeleted ? operationID : result.bundleIdentifier
                }
            } else {
                bundleID = operationID
            }
            try await PipelineCommitBoundary.persistThenPublish {
                do {
                    try await dbContext.perform {
                        if dbContext.hasChanges {
                            try dbContext.save()
                        }
                    }
                } catch {
                    // This context is shared by the refresh group; don't discard other apps'
                    // pending changes with a group-wide rollback. Report this failed write.
                    let description = NSLocalizedString("The app operation completed, but its local record could not be saved. Check the app before retrying.", comment: "")
                    throw (error as NSError).withLocalizedFailure(description)
                }
            } publish: {
                await self.publishCommittedOperation(result, bundleID: bundleID, operation: operation, group: group)
            }
            await CellularRefreshManager.shared.turnOnDataIfNeeded()
        } catch {
            await CellularRefreshManager.shared.turnOnDataIfNeeded()
            recordFailure(error, operation: operation, group: group)
        }
    }

    private func publishCommittedOperation(_ result: InstalledApp, bundleID: String, operation: AppOperation, group: RefreshGroup) async {
        group.set(.success(result), forAppWithBundleIdentifier: bundleID)
        debugLog("[AppManager] performOperation: Execution SUCCESS for app: \(bundleID)")
        let elapsed = CFAbsoluteTimeGetCurrent() - group.operationStartTime
        operation.logSummary(status: "SUCCESS", elapsed: elapsed)

        // Read save-committed state, not a sibling task's dirty group context.
        let snapshotContext = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        await WidgetDataManager.publishCurrentInstalledApps(in: snapshotContext)

        if bundleID == StoreApp.altstoreAppID {
            // Reminder delivery is independent of a completed and persisted installation.
            // Report scheduling failure, but never relabel the committed installation.
            await PipelineCommitBoundary.bestEffort {
                let context = StandaloneOperationContext(steps: .scheduleExpirationWarningNotification, dbBackgroundContext: group.dbContext)
                let scheduleNotifOp = try ScheduleExpirationWarningNotificationOperation(installedApp: result, context: context)
                _ = try await scheduleNotifOp.execute()
            } report: { error in
                debugLog("[AppManager] Expiration warning scheduling failed after a successful app operation: \(error.localizedDescription)")
                let explanation = NSLocalizedString("The app operation succeeded, but its expiration reminder could not be scheduled.", comment: "")
                self.logger.log((error as NSError).withLocalizedFailure(explanation), operation: operation.loggedErrorOperation, app: operation.app)
            }
        }
    }

    private func recordFailure(_ error: Error, operation: AppOperation, group: RefreshGroup) {
        let elapsed = CFAbsoluteTimeGetCurrent() - group.operationStartTime
        let isCancelled = Task.isCancelled || error is CancellationError
        let status = isCancelled ? "CANCELLED" : "FAILED"
        operation.logSummary(status: status, elapsed: elapsed, error: error)
        if isCancelled {
            group.set(.failure(OperationError.cancelled), forAppWithBundleIdentifier: operation.bundleIdentifier)
            return
        }
        let mappedError = logger.getMappedError(for: operation, error: error)
        logger.log(error, operation: operation.loggedErrorOperation, app: operation.app)
        group.set(.failure(mappedError), forAppWithBundleIdentifier: operation.bundleIdentifier)
    }

    private func performPipeline(for operation: AppOperation, handler: PipelineExecutionHandler, group: RefreshGroup, operationsCount: Int = 1) async throws -> InstalledApp
    {
        let pipelineSteps = PipelineStepDefinition.steps(for: operation)
        let context = InstallAppOperationContext(
            pipelineSteps: pipelineSteps,
            bundleIdentifier: operation.bundleIdentifier,
            dbBackgroundContext: group.dbContext,
            sharedContext: group.sharedContext,
            handler: handler,
            additionalEntitlements: defaultEntitlements,
            activeSigningCertificate: CertificateManager.shared.activeCertificate?.certificate
        )
        context.isCellularRefreshGroup = group.isCellularRefreshGroup
        context.groupOperationsCount = operationsCount
        
        switch operation {
            case .install(_, let customID), .reinstall(_, let customID):
                context.customBundleIdentifier = customID
            case .update(_, let customID):
                context.customBundleIdentifier = customID
                context.isStoreUpdate = true
            case .resign(_, let mode):
                context.alternateIconMode = mode
            default:
                break
        }
        
        if let app = operation.app as? InstalledApp {
            context.installedApp = app
            context.appBundleFingerprint = app.appBundleFingerprint
            context.useMainProfile = app.useMainProfile
            context.customBundleIdentifier = app.customBundleIdentifier
            context.targetAppBundle = ALTApplication(fileURL: app.fileURL)
        }
        
        context.beginInstallationHandler = { (installedApp) in
            group.beginInstallationHandler?(installedApp)
        }
        
        var downloadingApp = operation.app
        if let installedApp = operation.app as? InstalledApp {
            if case .resign = operation { downloadingApp = installedApp }
            else if let storeApp = installedApp.storeApp, !FileManager.default.fileExists(atPath: installedApp.fileURL.path) {
                downloadingApp = storeApp
            }
        }
        
        let permissionReviewMode: PermissionReviewMode
        switch operation {
            case .install, .reinstall: permissionReviewMode = .all
            case .update: permissionReviewMode = .added
            default: permissionReviewMode = .none
        }
        
        let permissionsMode = UserDefaults.standard.permissionCheckingDisabled ? .none : permissionReviewMode
        let operationProgress = progress.progress(for: operation)
        return try await PipelineExecutor.shared.executePipeline(
            steps: pipelineSteps,
            context: context,
            operation: operation,
            group: group,
            downloadingApp: downloadingApp,
            permissionsMode: permissionsMode,
            operationProgress: operationProgress
        )
    }
}

extension RefreshGroup {
    var context: StandaloneOperationContext {
        let ctx = StandaloneOperationContext(steps: [], dbBackgroundContext: dbContext)
        ctx.error = self.error
        return ctx
    }
}



// MARK: - Pipeline completion boundary
enum PipelineCommitBoundary {
    static func persistThenPublish(_ persist: () async throws -> Void, publish: () async -> Void) async rethrows {
        try await persist()
        await publish()
    }

    static func bestEffort(_ task: () async throws -> Void, report: (Error) -> Void) async {
        do { try await task() } catch { report(error) }
    }
}

final class PipelineBatchCompletions: @unchecked Sendable {
    private let lock = NSLock()
    private var acknowledged: Set<String> = []
    func record(_ id: String) { lock.withLock { _ = acknowledged.insert(id) } }
    func contains(_ id: String) -> Bool { lock.withLock { acknowledged.contains(id) } }
}
/// The expiration callback and normal completion share one ownership claim.
/// UIKit is called by the owner *after* this lock is released.
final class PipelineBackgroundLease<ID: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var identifier: ID?
    private var ended = false

    func register(_ id: ID) -> ID? {
        lock.withLock {
            if ended { return id }
            identifier = id
            return nil
        }
    }

    func takeForEnding() -> ID? {
        lock.withLock {
            guard !ended else { return nil }
            ended = true
            defer { identifier = nil }
            return identifier
        }
    }
}
// MARK: - End pipeline completion boundary
