//
//  ExportResignedIpaOperation.swift
//  SideStore
//
//  Created by Magesh K on 30/07/26.
//  Copyright © 2026 AltStore. All rights reserved.
//

import Foundation
import SideSign

final class ExportResignedIpaOperation: BasePipelineOperation<InstallAppOperationContext, URL?>, @unchecked Sendable {

    override func execute(parentProgress: Progress?) async throws -> URL? {
        let startTime = CFAbsoluteTimeGetCurrent()
        debugLog("[ExportResignedIpaOperation] execute() started")
        defer {
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            debugLog("[ExportResignedIpaOperation] execute() took: \(String(format: "%.3fs", elapsed))")
        }
        try await super.executePreconditionCheck(parentProgress: parentProgress)
        self.setProgress(10)

        guard UserDefaults.standard.isExportResignedAppEnabled else {
            self.setProgress(100)
            return context.ipaURL
        }

        guard let resignedAppBundle = self.context.resignedAppBundle else {
            throw OperationError.invalidParameters("ExportResignedIpaOperation: context.resignedAppBundle is nil")
        }

        guard let sourceURL = self.context.ipaURL else {
            debugLog("[ExportResignedIpaOperation] context.ipaURL is nil, skipping export")
            self.setProgress(100)
            return nil
        }

        let documentsURL = FileManager.default.documentsDirectory
        let resignedAppsURL = documentsURL.appendingPathComponent("ResignedApps")
        self.setProgress(30)
        do {
            if !FileManager.default.fileExists(atPath: resignedAppsURL.path) {
                try FileManager.default.createDirectory(at: resignedAppsURL, withIntermediateDirectories: true, attributes: nil)
            }
        } catch {
            debugLog("Failed to create ResignedApps folder: \(error)")
            throw error
        }

        let utis = resignedAppBundle.infoPlist[Bundle.Info.exportedUTIs] as? [[String: Any]]
        let isSideBackup = utis?.first?["UTTypeDescription"] as? String == "SideStore Backup App"
        let destPath = isSideBackup ? resignedAppBundle.name + "-sidebackup" : resignedAppBundle.name
        let destinationURL = resignedAppsURL.appendingPathComponent(destPath + ".ipa")
        self.setProgress(60)
        try ExportedIPACopy.publish(from: sourceURL, to: destinationURL)
        self.setProgress(100)
        return destinationURL
    }
}

enum ExportedIPACopy {
    /// Stage on the destination volume so a copy error cannot delete a user's previous export.
    static func publish(from source: URL, to destination: URL, fileManager: FileManager = .default) throws {
        let directory = destination.deletingLastPathComponent()
        let stagingURL = directory.appendingPathComponent(".export-" + UUID().uuidString)
        defer { try? fileManager.removeItem(at: stagingURL) }
        try fileManager.copyItem(at: source, to: stagingURL)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: stagingURL)
        } else {
            try fileManager.moveItem(at: stagingURL, to: destination)
        }
    }
}
