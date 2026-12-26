//
//  ClearAppCacheOperation.swift
//  AltStore
//
//  Created by Riley Testut on 9/27/22.
//  Copyright © 2022 Riley Testut. All rights reserved.
//

import Foundation
import CoreData

import Nuke

struct BatchError: ALTLocalizedError {

    enum Code: Int, ALTErrorCode {
        typealias Error = BatchError
        
        case batchError
    }
    var code: Code = .batchError
    var underlyingErrors: [Error]
    
    var errorTitle: String?
    var errorFailure: String?
    
    init(errors: [Error]) {
        self.underlyingErrors = errors
    }
    
    var errorFailureReason: String {
        guard !self.underlyingErrors.isEmpty else { return NSLocalizedString("An unknown error occured.", comment: "") }
        
        let errorMessages = self.underlyingErrors.map { $0.localizedDescription }
        
        let message = errorMessages.joined(separator: "\n\n")
        return message
    }
}

class ClearAppCacheOperation: BaseStandaloneOperation<StandaloneOperationContext, Bool>, @unchecked Sendable {
    private let coordinator = NSFileCoordinator()
    private let coordinatorQueue = OperationQueue()
    
    override init(context: StandaloneOperationContext) throws {
        self.coordinatorQueue.name = "AltStore - ClearAppCacheOperation Queue"
        try super.init(context: context)
    }
    
    override func execute(parentProgress: Progress?) async throws -> Bool {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[ClearAppCacheOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[ClearAppCacheOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        self.setProgress(10)
        self.clearNukeCache()
        
        self.setProgress(30)
        var allErrors = [Error]()
        
        do { try await self.clearTemporaryDirectory() }
        catch { allErrors.append(error) }
        
        self.setProgress(60)
        do { try await self.removeUninstalledAppBackupDirectories() }
        catch { allErrors.append(error) }
        
        self.setProgress(90)
        if !allErrors.isEmpty {
            throw OperationError.cacheClearError(errors: allErrors.map { $0.localizedDescription })
        }
        self.setProgress(100)
        return true
    }
    
    private func clearNukeCache() {
        guard let dataCache = ImagePipeline.shared.configuration.dataCache as? DataCache else { return }
        dataCache.removeAll()
    }
    
    private func clearTemporaryDirectory() async throws {
        let intent = NSFileAccessIntent.writingIntent(with: FileManager.default.temporaryDirectory, options: [.forDeleting])
        try await self.coordinator.coordinateDeleting(intent, queue: self.coordinatorQueue) { url in
            try self.clearTempDirItems(at: url)
        }
    }
    
    private func clearTempDirItems(at url: URL) throws {
        // Pending imports are not cache entries. Pipeline work directories are also in tmp.
        // Leave the sweep for later if an install or refresh is currently registered.
        guard !AppManager.shared.isActivelyManagingAnyApp else {
            throw OperationError.invalidParameters("Temporary files are in use. Clear cache after app management operations finish.")
        }
        let fileURLs = try TemporaryCachePolicy.clearableItems(in: url)
        var errors = [Error]()
        let count = fileURLs.count
        let startProgress = self.progress.completedUnitCount
        let endProgress: Int64 = 60
        let range = endProgress - startProgress
        guard count > 0 else {
            self.setProgress(endProgress)
            return
        }
        
        for (index, fileURL) in fileURLs.enumerated() {
            guard !AppManager.shared.isActivelyManagingAnyApp else {
                throw OperationError.invalidParameters("An app operation has started. Remaining temporary files were kept.")
            }
            if range > 0 {
                let percent = startProgress + Int64(Double(index + 1) / Double(count) * Double(range))
                self.setProgress(percent)
            }
            do {
                self.verboseLog("[ClearAppCacheOperation] Removing item from temporary directory: \(fileURL.lastPathComponent)")
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                self.debugLog("[ClearAppCacheOperation] Failed to remove \(fileURL.lastPathComponent) from temporary directory. \(error.localizedDescription)")
                errors.append(error)
            }
        }
        
        if !errors.isEmpty {
            throw OperationError.cacheClearError(errors: errors.map { $0.localizedDescription })
        }
    }
    
    private func removeUninstalledAppBackupDirectories() async throws {
        guard let backupsDirectory = FileManager.default.appBackupsDirectory else {
            throw OperationError.missingAppGroup(name: Bundle.baseAltStoreAppGroupID)
        }
        
        // Backup directories use the installed (resigned) ID. Retain legacy original-ID
        // directories too, and never treat a failed database read as an empty install list.
        let installedAppBundleIDs = try await DatabaseManager.shared.persistentContainer.performBackgroundTask { context in
            let installed = try context.fetch(InstalledApp.fetchRequest())
            return Set(installed.flatMap { [$0.bundleIdentifier, $0.resignedBundleIdentifier] })
        }
        
        let intent = NSFileAccessIntent.writingIntent(with: backupsDirectory, options: [.forDeleting])
        try await self.coordinator.coordinateDeleting(intent, queue: self.coordinatorQueue) { url in
            try self.removeBackupDirItems(at: url, installedBundleIDs: installedAppBundleIDs)
        }
    }
    
    private func removeBackupDirItems(at url: URL, installedBundleIDs: Set<String>) throws {
        guard let resourceValues = try? url.resourceValues(forKeys: [.isDirectoryKey]), resourceValues.isDirectory == true else {
            self.setProgress(90)
            return
        }
        
        let fileURLs = try FileManager.default.contentsOfDirectory(at: url,
                                                                   includingPropertiesForKeys: [.isDirectoryKey, .nameKey],
                                                                   options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
        var errors = [Error]()
        let count = fileURLs.count
        let startProgress = self.progress.completedUnitCount
        let endProgress: Int64 = 90
        let range = endProgress - startProgress
        guard count > 0 else {
            self.setProgress(endProgress)
            return
        }
        
        for (index, backupDirectory) in fileURLs.enumerated() {
            if range > 0 {
                let percent = startProgress + Int64(Double(index + 1) / Double(count) * Double(range))
                self.setProgress(percent)
            }
            do {
                let resourceValues = try backupDirectory.resourceValues(forKeys: [.isDirectoryKey, .nameKey])
                guard let isDir = resourceValues.isDirectory, let bundleID = resourceValues.name else { continue }
                
                if isDir && BackupDirectoryPolicy.isOrphan(bundleID, installed: installedBundleIDs) && !AppManager.shared.isActivelyManagingApp(withBundleID: bundleID) {
                    self.verboseLog("[ClearAppCacheOperation] Removing backup directory for uninstalled app: \(bundleID)")
                    try FileManager.default.removeItem(at: backupDirectory)
                }
            } catch {
                self.debugLog("[ClearAppCacheOperation] Failed to remove app backup directory. \(error.localizedDescription)")
                errors.append(error)
            }
        }
        
        if !errors.isEmpty {
            throw OperationError.cacheClearError(errors: errors.map { $0.localizedDescription })
        }
    }
}

// MARK: - Coordinated file mutation
extension NSFileCoordinator {
    // NSFileAccessIntent is read only inside the system's coordinated accessor.
    private struct IntentAccess: @unchecked Sendable {
        let intent: NSFileAccessIntent
    }

    func coordinateDeleting(_ intent: NSFileAccessIntent, queue: OperationQueue,
                            accessor: @escaping @Sendable (URL) throws -> Void) async throws {
        let request = IntentAccess(intent: intent)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.coordinate(with: [intent], queue: queue) { error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                do {
                    // Complete the mutation before returning from the coordinator's accessor.
                    // Awaiting a bare access callback would release the file coordination too early.
                    try accessor(request.intent.url)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
// MARK: - End coordinated file mutation

// MARK: - Temporary cleanup policy
enum TemporaryCachePolicy {
    // All pending Files exports from this process use this namespace until the
    // picker finishes. Abandoned exports from a previous process remain reclaimable.
    private static let exportPrefix = "SideStore-backup-export-" + UUID().uuidString + "-"
    static func newBackupExportDirectory(in parent: URL) -> URL {
        parent.appendingPathComponent(exportPrefix + UUID().uuidString, isDirectory: true)
    }
    static func isCurrentExportDirectory(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name.hasPrefix(exportPrefix) && UUID(uuidString: String(name.dropFirst(exportPrefix.count))) != nil
    }
    static func clearableItems(in directory: URL, fileManager: FileManager = .default) throws -> [URL] {
        try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
            .filter { !IPAImportStaging.isStagedDirectory($0) && !isCurrentExportDirectory($0) }
    }
}
// MARK: - End temporary cleanup policy

enum BackupDirectoryPolicy {
    static func isOrphan(_ name: String, installed: Set<String>) -> Bool {
        // "Temp" is the live staging area written by SideBackup, not an uninstalled app.
        if name == "Temp" || installed.contains(name) { return false }
        // ImportExport rotates the previous usable snapshot to '<bundle-id>.bak'.
        if name.hasSuffix(".bak") && installed.contains(String(name.dropLast(4))) { return false }
        return true
    }
}
