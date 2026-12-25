//
//  FileImportHandler.swift
//  SideStore
//
//  Created by Magesh K on 20/09/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import UIKit
import MinimuxerCommon

// MARK: - Local import staging (Foundation only)
enum IPAImportStaging {
    private static let directoryPrefix = "SideStore-import-"

    static func isStagedDirectory(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard name.hasPrefix(directoryPrefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(directoryPrefix.count))) != nil
    }

    /// Never alter the incoming file. Own only the uniquely-created staging directory.
    static func copy(_ input: URL, into parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let fm = FileManager.default
        let dir = parent.appendingPathComponent(directoryPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        do {
            let output = dir.appendingPathComponent(input.lastPathComponent)
            try fm.copyItem(at: input, to: output)
            return output
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }
}
/// Owned URLs are distinct from ordinary remote/deep-link URLs.
struct StagedIPAInbox {
    private(set) var pending: [URL] = []
    private var owned: Set<URL> = []
    mutating func stage(_ url: URL) {
        guard owned.insert(url).inserted else { return }
        pending.append(url)
    }
    mutating func accept(_ url: URL) -> Bool {
        guard owned.contains(url) else { return true }
        guard let index = pending.firstIndex(of: url) else { return false }
        pending.remove(at: index)
        return true
    }
    mutating func finish(_ url: URL) -> Bool { owned.remove(url) != nil }
}
// MARK: - End local import staging

@MainActor
public final class FileImportHandler {
    public static let shared = FileImportHandler()

    private let copyQueue = DispatchQueue(label: "io.sidestore.file-import", qos: .userInitiated)
    private var inbox = StagedIPAInbox()
    private var isFlushing = false

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.flushPendingImport()
        }
    }

    func flushPendingImport() {
        guard UIApplication.shared.applicationState == .active, !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }
        // Retain each URL until a My Apps controller actually accepts it.
        for url in inbox.pending {
            NotificationCenter.default.post(name: AppDelegate.importAppDeepLinkNotification, object: nil,
                userInfo: [AppDelegate.importAppDeepLinkURLKey: url])
        }
    }

    func acceptDelivery(of url: URL) -> Bool {
        inbox.accept(url)
    }

    func finishDelivery(of url: URL) {
        guard inbox.finish(url) else { return }
        // Only a directory created by IPAImportStaging is registered in the inbox.
        copyQueue.async { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    @discardableResult
    public func handle(fileURL: URL) -> Bool {
        let ext = fileURL.pathExtension.lowercased()
        if ext == "ipa" {
            let accessed = fileURL.startAccessingSecurityScopedResource()
            copyQueue.async {
                defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
                let result = Result { try IPAImportStaging.copy(fileURL) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    switch result {
                    case .success(let local):
                        self.inbox.stage(local)
                        self.flushPendingImport()
                    case .failure(let error):
                        if let vc = UIApplication.shared.topViewController() {
                            ToastView(error: error, opensLog: false).show(in: vc)
                        }
                    }
                }
            }
            return true  // Accepted for staging, not installed.
        }
        guard AppConstants.Pairing.supportedExtensions.contains(ext) else { return false }
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }
        return handlePairingFileImport(fileURL: fileURL)
    }

    private func handlePairingFileImport(fileURL: URL) -> Bool {
        do {
            try PairingFileManager.shared.importPairingFile(from: fileURL)
            debugLog("[FileImportHandler] Successfully saved imported pairing file")
            if let topVC = UIApplication.shared.topViewController() {
                let toast = ToastView(text: NSLocalizedString("Pairing File Imported Successfully!", comment: ""), detailText: nil)
                toast.show(in: topVC)
            }
            return true
        } catch {
            debugLog("[FileImportHandler] Failed to save imported pairing file: \(error)")
            if let topVC = UIApplication.shared.topViewController() {
                let toast = ToastView(text: NSLocalizedString("Failed to save Pairing File", comment: ""), detailText: nil)
                toast.show(in: topVC)
            }
            return false
        }
    }
}
