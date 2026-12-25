//
//  DownloadAppOperation.swift
//  AltStore
//
//  Created by Riley Testut on 6/10/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

import Foundation
import UniformTypeIdentifiers
import SideSign

final class DownloadAppOperation: BasePipelineOperation<InstallAppOperationContext, ALTApplication>, @unchecked Sendable {
    private(set) var app: AppProtocol

    private let appName: String
    private let bundleIdentifier: String
    private let destinationURL: URL

    private let session = URLSession(configuration: .default)
    private let temporaryDirectory = FileManager.default.uniqueTemporaryURL()
    private let transfers = DownloadCancellationSlot()

    override func cancel() {
        super.cancel()
        self.transfers.cancel()
    }

    private func checkDownloadCancellation() throws {
        if Task.isCancelled || self.isCancelled { throw CancellationError() }
    }

    init(app: AppProtocol, destinationURL: URL, context: InstallAppOperationContext) throws {
        self.app = app

        self.appName = app.name
        self.bundleIdentifier = context.bundleIdentifier
        self.destinationURL = destinationURL

        try super.init(context: context)
    }

    override func execute(parentProgress: Progress?) async throws -> ALTApplication {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[DownloadAppOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[DownloadAppOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        
        defer {
            if FileManager.default.fileExists(atPath: self.temporaryDirectory.path) {
                do {
                    try FileManager.default.removeItem(at: self.temporaryDirectory)
                } catch {
                    debugLog("[DownloadAppOperation] Failed to remove DownloadAppOperation temporary directory: \(self.temporaryDirectory). \(error)")
                }
            }
        }
        
        try self.checkDownloadCancellation()
        if let error = self.context.error { throw error }
        
        debugLog("[DownloadAppOperation] Downloading App: \(self.bundleIdentifier)")

        do {
            var appVersion: AppVersion?

            if let version = app as? AppVersion {
                appVersion = version
            } else if let storeApp = app as? StoreApp {
                guard let latestVersion = storeApp.latestAvailableVersion else {
                    throw OperationError.missingUpdate(appName: self.appName)
                }

                // Attempt to download latest _available_ version, and fall back to older versions if necessary.
                appVersion = latestVersion
            }

            if let appVersion {
                try self.verify(appVersion)
            }

            return try await self.download(appVersion ?? app)
            
        } catch let error as VerificationError where error.code == .iOSVersionNotSupported {
            let handler = self.context.handler.unsupportedVersionHandler
            guard let storeApp = app.storeApp,
                  let latestSupportedVersion = storeApp.latestSupportedVersion,
                  case let version = latestSupportedVersion.version,
                  version != storeApp.installedApp?.version
            else {
                throw error
            }

            if let installedApp = storeApp.installedApp {
                // guard !installedApp.matches(latestSupportedVersion) else { return self.finish(.failure(error)) }
                guard installedApp.hasUpdate else {
                    throw error
                }
            }

            let localizedVersion = latestSupportedVersion.localizedVersion
            let shouldDownload = try await handler.resolveUnsupportediOSVersion(
                errorDescription: error.localizedDescription,
                appName: self.appName,
                compatibleVersion: localizedVersion
            )

            if shouldDownload {
                try self.verify(latestSupportedVersion)
                return try await self.download(latestSupportedVersion)
            } else {
                throw OperationError.cancelled
            }
        }
    }

    private func verify(_ version: AppVersion) throws {
        if let minOSVersion = version.minOSVersion, !ProcessInfo.processInfo.isOperatingSystemAtLeast(minOSVersion) {
            throw VerificationError.iOSVersionNotSupported(app: version, requiredOSVersion: minOSVersion)
        } else if let maxOSVersion = version.maxOSVersion, ProcessInfo.processInfo.operatingSystemVersion > maxOSVersion {
            throw VerificationError.iOSVersionNotSupported(app: version, requiredOSVersion: maxOSVersion)
        }
    }
    
    private func download(@Managed _ app: AppProtocol) async throws -> ALTApplication {
        guard let sourceURL = app.url else {
            throw OperationError.invalidParameters("Missing download URL for '\(self.appName)'.")
        }
        if let appVersion = app as? AppVersion {
            // All downloads go through this path, and `app` is
            // always an AppVersion if downloading from a source,
            // so context.appVersion != nil means downloading from source.
            self.context.appVersion = appVersion
            if let track = appVersion.releaseTrack {
                self.context.releaseTrack = track
            }
        }
        
        let appBundle = try await downloadIPA(from: sourceURL)
        
        if self.context.bundleIdentifier == StoreApp.dolphinAppID, self.context.bundleIdentifier != appBundle.bundleIdentifier {
            // Manually update the app's bundle identifier to match the one specified in the source.
            // This allows people who previously installed the app to still update and refresh normally.
            try? appBundle.updateInfoPlist(with: [kCFBundleIdentifierKey as String: StoreApp.dolphinAppID])
        }
        
        try self.checkDownloadCancellation()
        let dependencies = try await self.downloadDependencies(for: appBundle)
        if !dependencies.isEmpty {
            self.debugLog("[DownloadAppOperation] Downloaded \(dependencies.count) dependencies for \(appBundle.name): \(dependencies.map(\.lastPathComponent))")
        }
        
        debugLog("[DownloadAppOperation] Moving extracted bundle from \(appBundle.fileURL.path) to destination \(self.destinationURL.path)")
        try self.checkDownloadCancellation()
        try FileManager.default.moveItem(at: appBundle.fileURL, to: self.destinationURL, shouldReplace: true)
        debugLog("[DownloadAppOperation] Moving bundle to destination succeeded")
        
        guard let movedAppBundle = ALTApplication(fileURL: self.destinationURL) else {
            throw OperationError.missingAppBundle(reason: "Could not load moved app bundle at '\(self.destinationURL.lastPathComponent)'")
        }
        self.setProgress(100)
        return movedAppBundle
    }
    
    func downloadIPA(from sourceURL: URL) async throws -> ALTApplication {
        let fileURL: URL
        
        if sourceURL.isFileURL {
            fileURL = sourceURL
            self.setProgress(75)
        } else {
            // Regular app
            fileURL = try await downloadFile(from: sourceURL)
        }
        
        defer {
            if !sourceURL.isFileURL && FileManager.default.fileExists(atPath: fileURL.path) {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
        
        try self.checkDownloadCancellation()
        guard let resourceValues = try? fileURL.resourceValues(forKeys: [.isDirectoryKey]) else {
            throw OperationError.missingAppBundle(reason: "File does not exist at '\(fileURL.lastPathComponent)'")
        }
        
        try FileManager.default.createDirectory(at: self.temporaryDirectory, withIntermediateDirectories: true, attributes: nil)
        
        let appBundleURL: URL
        
        if resourceValues.isDirectory == true {
            // Directory, so assuming this is .app bundle.
            guard ALTApplication(fileURL: fileURL) != nil else {
                throw OperationError.missingAppBundle(reason: "Directory at '\(fileURL.lastPathComponent)' is not a valid bundle directory")
            }
            
            appBundleURL = self.temporaryDirectory.appendingPathComponent(fileURL.lastPathComponent)
            try FileManager.default.copyItem(at: fileURL, to: appBundleURL)
        } else {
            // File, so assuming this is a .ipa file.
            appBundleURL = try FileManager.default.unzipAppBundle(at: fileURL, toDirectory: self.temporaryDirectory)
            
            // Use context's temporaryDirectory to ensure .ipa isn't deleted before we're done installing.
            let ipaURL = self.context.temporaryDirectory.appendingPathComponent("App.ipa")
            try FileManager.default.copyItem(at: fileURL, to: ipaURL)
            
            self.context.ipaURL = ipaURL
        }
        
        guard let appBundle = ALTApplication(fileURL: appBundleURL) else {
            throw OperationError.missingAppBundle(reason: "Could not load unzipped app bundle at '\(appBundleURL.lastPathComponent)'")
        }

        // perform cleanup of the temp files
        if !sourceURL.isFileURL && FileManager.default.fileExists(atPath: fileURL.path) {
            verboseLog("[DownloadAppOperation] Removing downloaded temp file at: \(fileURL.path)")
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                verboseLog("[DownloadAppOperation] Removing downloaded temp error: \(error)")
            }
        }

        return appBundle
    }
    
    func downloadFile(from downloadURL: URL) async throws -> URL {
        debugLog("[DownloadAppOperation] download started")
        try self.checkDownloadCancellation()
        let id = UUID()
        defer { self.transfers.clear(id) }
        do {
            let fileURL: URL = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let delegate = DownloadProgressDelegate(progress: self.progress) { result in
                        continuation.resume(with: result)
                    }
                    let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
                    let task = session.downloadTask(with: downloadURL)
                    guard self.transfers.install(id, cancel: { task.cancel() }) else {
                        // Cancellation preceded registration: never start a network transfer.
                        delegate.rejectBeforeStart()
                        session.invalidateAndCancel()
                        return
                    }
                    task.resume()
                }
            } onCancel: {
                self.cancel()
            }
            do { try self.checkDownloadCancellation() } catch {
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }
            self.setProgress(75)
            return fileURL
        } catch {
            try self.checkDownloadCancellation()
            throw error
        }
    }
    
    
    private func downloadDependencyFile(from url: URL) async throws -> (URL, URLResponse) {
        try self.checkDownloadCancellation()
        let id = UUID()
        let session = self.session
        let transfer = Task { try await session.download(from: url) }
        if !self.transfers.install(id, cancel: { transfer.cancel() }) { transfer.cancel() }
        defer { self.transfers.clear(id) }
        do {
            let result = try await withTaskCancellationHandler {
                try await transfer.value
            } onCancel: {
                self.cancel()
            }
            do { try self.checkDownloadCancellation() } catch {
                try? FileManager.default.removeItem(at: result.0)
                throw error
            }
            return result
        } catch {
            try self.checkDownloadCancellation()
            throw error
        }
    }

    private func downloadDependencies(for appBundle: ALTApplication) async throws -> Set<URL> {
        guard FileManager.default.fileExists(atPath: appBundle.bundle.altstorePlistURL.path) else {
            return []
        }
        
        let data = try Data(contentsOf: appBundle.bundle.altstorePlistURL)
        let altstorePlist = try PropertyListDecoder().decode(AltStorePlist.self, from: data)
                    
        var dependencyURLs = Set<URL>()
        
        for dependency in altstorePlist.dependencies {
            let fileURL = try await self.download(dependency, for: appBundle)
            dependencyURLs.insert(fileURL)
        }
        
        return dependencyURLs
    }
    
    private func download(_ dependency: Dependency, for appBundle: ALTApplication) async throws -> URL {
        do {
            let (fileURL, response) = try await downloadDependencyFile(from: dependency.downloadURL)
            defer { try? FileManager.default.removeItem(at: fileURL) }
            try self.checkDownloadCancellation()
            try SideStoreHTTPStatus.validate(response)
            
            let path = dependency.path ?? dependency.preferredFilename
            let destinationURL = appBundle.fileURL.appendingPathComponent(path)
            
            let directoryURL = destinationURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directoryURL.path) {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            }
            
            try FileManager.default.copyItem(at: fileURL, to: destinationURL, shouldReplace: true)
            return destinationURL
        } catch let error as NSError {
            try self.checkDownloadCancellation()
            let localizedFailure = String(format: NSLocalizedString("The dependency '%@' could not be downloaded.", comment: ""), dependency.preferredFilename)
            throw error.withLocalizedFailure(localizedFailure)
        }
    }
}


extension DownloadAppOperation {
    struct AltStorePlist: Decodable {
        private enum CodingKeys: String, CodingKey {
            case dependencies = "ALTDependencies"
        }

        var dependencies: [Dependency]
    }
    
    struct Dependency: Decodable {
        var downloadURL: URL
        var path: String?
        
        var preferredFilename: String {
            let preferredFilename = self.path.map { ($0 as NSString).lastPathComponent } ?? self.downloadURL.lastPathComponent
            return preferredFilename
        }
        
        init(from decoder: Decoder) throws {
            enum CodingKeys: String, CodingKey {
                case downloadURL
                case path
            }
            
            let container = try decoder.container(keyedBy: CodingKeys.self)
            
            let urlString = try container.decode(String.self, forKey: .downloadURL)
            let path = try container.decodeIfPresent(String.self, forKey: .path)
            
            guard let downloadURL = URL(string: urlString) else {
                throw DecodingError.dataCorruptedError(forKey: .downloadURL, in: container, debugDescription: "downloadURL is not a valid URL.")
            }
            
            self.downloadURL = downloadURL
            self.path = path
        }
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: Progress
    private var lastLoggedPercent: Int = -1
    private var lastLogTime: CFAbsoluteTime = 0
    private var continuation: ((Result<URL, Error>) -> Void)?
    private var hasResumed = false
    private let lock = NSLock()
    
    init(progress: Progress, completion: @escaping (Result<URL, Error>) -> Void) {
        self.progress = progress
        self.continuation = completion
        super.init()
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 {
            let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            self.progress.completedUnitCount = Int64(fraction * 75.0)
            let percent = Int(fraction * 100.0)
            let now = CFAbsoluteTimeGetCurrent()
            if percent != self.lastLoggedPercent && (now - self.lastLogTime >= 0.3 || percent == 100) {
                self.lastLoggedPercent = percent
                self.lastLogTime = now
                debugLog("[DownloadAppOperation] Download transfer: \(percent)% (\(ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file)))")
            }
        } else {
            let mbWritten = Double(totalBytesWritten) / (1024.0 * 1024.0)
            let estimatedFraction = min(0.95, mbWritten / 100.0)
            self.progress.completedUnitCount = Int64(estimatedFraction * 75.0)
            let percent = Int(estimatedFraction * 100.0)
            let now = CFAbsoluteTimeGetCurrent()
            if percent != self.lastLoggedPercent && (now - self.lastLogTime >= 0.3 || percent == 100) {
                self.lastLoggedPercent = percent
                self.lastLogTime = now
                debugLog("[DownloadAppOperation] Download transfer: \(percent)% (\(ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .file)))")
            }
        }
    }
    
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        defer { session.finishTasksAndInvalidate() }
        do {
            guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
            try SideStoreHTTPStatus.validate(response)
        } catch {
            finish(with: .failure(error))
            return
        }
        let tempDestination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tmp")
        do {
            try FileManager.default.moveItem(at: location, to: tempDestination)
            finish(with: .success(tempDestination))
        } catch {
            finish(with: .failure(error))
        }
    }
    
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            session.invalidateAndCancel()
            finish(with: .failure(error))
        }
    }
    
    func rejectBeforeStart() { finish(with: .failure(CancellationError())) }

    private func finish(with result: Result<URL, Error>) {
        let callback = lock.withLock { () -> ((Result<URL, Error>) -> Void)? in
            guard !hasResumed else { return nil }
            hasResumed = true
            defer { continuation = nil }
            return continuation
        }
        callback?(result)
    }
}

// MARK: - Download cancellation ownership
/// One serial transfer per operation. Cancellation stays latched between transfers.
/// Never call URLSession or user code with the ownership lock held.
final class DownloadCancellationSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false
    private var active: (id: UUID, cancel: @Sendable () -> Void)?

    func install(_ id: UUID, cancel: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            guard !isCancelled, active == nil else { return false }
            active = (id, cancel)
            return true
        }
    }

    func clear(_ id: UUID) {
        lock.withLock { if active?.id == id { active = nil } }
    }

    func cancel() {
        let action: (@Sendable () -> Void)? = lock.withLock {
            isCancelled = true
            defer { active = nil }
            return active?.cancel
        }
        action?()
    }
}
// MARK: - End download cancellation ownership

// Shared by source, archive and dependency downloads. A transport success is not an HTTP success.
enum SideStoreHTTPStatus {
    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300: return
        case 403: throw URLError(.noPermissionsToReadFile)
        case 404: throw CocoaError(.fileNoSuchFile)
        default:
            throw URLError(.badServerResponse, userInfo: [NSLocalizedFailureReasonErrorKey: "HTTP \(http.statusCode)"])
        }
    }
}
