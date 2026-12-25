//
//  RefreshAllAppsIntent.swift
//  AltStore
//
//  Created by Riley Testut on 8/18/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

import AppIntents
import Foundation

// Shouldn't conform types we don't own to protocols we don't own, so make custom
// NSError subclass that conforms to CustomLocalizedStringResourceConvertible instead.
//
// Would prefer to just conform ALTLocalizedError to CustomLocalizedStringResourceConvertible,
// but that can't be done without raising minimum version for ALTLocalizedError to iOS 16 :/
@available(iOS 16, tvOS 16, *)
class IntentError: NSError, CustomLocalizedStringResourceConvertible, @unchecked Sendable
{
    var localizedStringResource: LocalizedStringResource {
        return "\(self.localizedDescription)"
    }
    
    init(_ error: some Error)
    {
        let serializedError = (error as NSError).sanitizedForSerialization()
        super.init(domain: serializedError.domain, code: serializedError.code, userInfo: serializedError.userInfo)
    }
    
    required init?(coder: NSCoder)
    {
        super.init(coder: coder)
    }
}

@available(iOS 17.0, tvOS 17.0, *)
struct InstallIPAIntent: AppIntent, ProgressReportingIntent
{
    static var title: LocalizedStringResource = "Install IPA"
    static var description = IntentDescription("Installs an IPA file with SideStore.")
    static var openAppWhenRun = false

    @Parameter(title: "IPA File")
    var ipaFile: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Install \(\.$ipaFile)")
    }

    init()
    {
        self.progress.completedUnitCount = 0
        self.progress.totalUnitCount = 1
    }

    func perform() async throws -> some IntentResult
    {
        do
        {
            try await DatabaseManager.shared.start()

            let temporaryDirectory = FileManager.default.uniqueTemporaryURL()
            defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)

            let ipaURL = temporaryDirectory.appendingPathComponent("App.ipa")
            try self.ipaFile.data.write(to: ipaURL)

            let intentProgress = self.progress
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<InstalledApp, Error>) in
                let group = AppManager.shared.install(.url(ipaURL)) { result in
                    continuation.resume(with: result)
                }
                intentProgress.addChild(group.progress, withPendingUnitCount: 1)
            }

            return .result()
        }
        catch
        {
            let intentError = IntentError(error)
            throw intentError
        }
    }
}


@available(iOS 17.0, tvOS 17.0, *)
extension RefreshAllAppsIntent
{
    private actor OperationActor
    {
        private(set) var operation: BackgroundRefreshAppsOperation?
        
        private var notificationRequested = false

        func requestNotification()
        {
            notificationRequested = true
            operation?.presentsFinishedNotification = true
        }

        func set(_ operation: BackgroundRefreshAppsOperation?)
        {
            self.operation = operation
            if notificationRequested { operation?.presentsFinishedNotification = true }
        }
    }
}

@available(iOS 17.0, tvOS 17.0, *)
struct RefreshAllAppsIntent: AppIntent, CustomIntentMigratedAppIntent, PredictableIntent, ProgressReportingIntent, ForegroundContinuableIntent
{
    static let intentClassName = "RefreshAllIntent"
    
    static var title: LocalizedStringResource = "Refresh All Apps"
    static var description = IntentDescription("Refreshes your sideloaded apps to prevent them from expiring.")
    
    static var parameterSummary: some ParameterSummary {
        Summary("Refresh All Apps")
    }
    
    static var predictionConfiguration: some IntentPredictionConfiguration {
        IntentPrediction {
            DisplayRepresentation(
                title: "Refresh All Apps",
                subtitle: ""
            )
        }
    }
    
    let presentsNotifications: Bool
    
    private let operationActor = OperationActor()
    
    init(presentsNotifications: Bool)
    {
        self.presentsNotifications = presentsNotifications
        
        self.progress.completedUnitCount = 0
        self.progress.totalUnitCount = 1
    }
    
    init()
    {
        self.init(presentsNotifications: false)
    }
    
    func perform() async throws -> some IntentResult & ProvidesDialog
    {
        do
        {
            // Request foreground execution at ~27 seconds to gracefully handle timeout.
            let deadline: ContinuousClock.Instant = .now + .seconds(27)
            
            try await RefreshIntentExecution.run(
                refresh: { try await self.refreshAllApps() },
                waitForDeadline: { try await Task.sleep(until: deadline) },
                continueInForeground: {
                    await self.operationActor.requestNotification()
                    try await self.requestToContinueInForeground()
                }
            )

            return .result(dialog: "App refresh finished.")
        }
        catch
        {
            let intentError = IntentError(error)
            throw intentError
        }
    }
}

@available(iOS 17.0, tvOS 17.0, *)
private extension RefreshAllAppsIntent
{
    func refreshAllApps() async throws
    {
        try await DatabaseManager.shared.start()
        
        try Task.checkCancellation()
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        let installedAppIDs = await context.perform { InstalledApp.fetchAppsForRefreshingAll(in: context).map(\.objectID) }
        
        try await RefreshIntentExecution.start { finish in
            let operation = try AppManager.shared.backgroundRefresh(installedAppIDs, presentsNotifications: self.presentsNotifications) { result in
                do
                {
                    let results = try result.get()
                    for appResult in results.values { _ = try appResult.get() }
                    finish(.success(()))
                }
                catch OperationError.noInstalledApps
                {
                    finish(.success(()))
                }
                catch
                {
                    finish(.failure(error))
                }
            }

            operation.ignoresServerNotFoundError = false
            
            self.progress.addChild(operation.progress, withPendingUnitCount: 1)
            
            Task {
                await self.operationActor.set(operation)
            }
        }
    }
}

// MARK: - RefreshIntentExecution
// Kept independent of AppIntents so timing and error paths can be regression tested without an account.
enum RefreshIntentExecution {
    // The store operation can already be in flight when the host cancels the shortcut. Stop
    // waiting without racing its eventual callback or interrupting a device-side install.
    private final class Completion: @unchecked Sendable {
        typealias Continuation = CheckedContinuation<Void, Error>
        private enum State {
            case idle, waiting(Continuation), finished(Result<Void, Error>)
        }
        private let lock = NSLock()
        private var state: State = .idle

        func register(_ continuation: Continuation) -> Bool {
            lock.lock()
            switch state {
            case .idle:
                state = .waiting(continuation)
                lock.unlock()
                return true
            case .finished(let result):
                lock.unlock()
                continuation.resume(with: result)
                return false
            case .waiting:
                lock.unlock()
                preconditionFailure("A refresh has one waiter")
            }
        }

        func finish(_ result: Result<Void, Error>) {
            lock.lock()
            switch state {
            case .idle:
                state = .finished(result)
                lock.unlock()
            case .waiting(let continuation):
                state = .finished(result)
                lock.unlock()
                continuation.resume(with: result)
            case .finished:
                lock.unlock()
            }
        }
    }

    static func start(_ body: (@escaping @Sendable (Result<Void, Error>) -> Void) throws -> Void) async throws {
        let completion = Completion()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard completion.register(continuation) else { return }
                do {
                    try Task.checkCancellation()
                    try body { completion.finish($0) }
                } catch {
                    completion.finish(.failure(error))
                }
            }
        } onCancel: {
            completion.finish(.failure(CancellationError()))
        }
    }

    static func run(
        refresh: @escaping @Sendable () async throws -> Void,
        waitForDeadline: @escaping @Sendable () async throws -> Void,
        continueInForeground: () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await refresh(); return true }
            group.addTask { try await waitForDeadline(); return false }
            if try await group.next() == false {
                try await continueInForeground()
                // Leaving the group waits for the refresh but does not rethrow its failure.
                // Consume it explicitly before promising that every app was refreshed.
                _ = try await group.next()
            }
        }
    }
}
