//
//  WidgetDataManager.swift
//  SideStore
//
//  Created by Magesh K on 8/13/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import Foundation
import UIKit
#if !os(tvOS)
import WidgetKit
#else
import TVServices
#endif

public final class WidgetDataManager: @unchecked Sendable {
    public static let shared = WidgetDataManager()

    let publicationOrder = WidgetPublicationOrder()

    private let fileName = "widget_data.json"
    private let iconFolderName = "WidgetIcons"

    private init() {}

    private var containerURL: URL? {
        FileManager.default.altstoreSharedDirectory
    }

    private var jsonFileURL: URL? {
        containerURL?.appendingPathComponent(fileName)
    }

    private var iconDirectoryURL: URL? {
        containerURL?.appendingPathComponent(iconFolderName, isDirectory: true)
    }

    public var hasWidgetData: Bool {
        guard let url = jsonFileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func fetchSnapshot() -> WidgetDataSnapshot {
        readSnapshot() ?? WidgetDataSnapshot()
    }

    /// Invalid or missing data is different from a valid snapshot containing no apps.
    public func readSnapshot() -> WidgetDataSnapshot? {
        guard let url = jsonFileURL else {
            print("[WidgetDataManager] fetchSnapshot failed: containerURL or jsonFileURL is nil")
            return nil
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            print("[WidgetDataManager] fetchSnapshot failed: file does not exist at \(url.path)")
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(WidgetDataSnapshot.self, from: data)
            print("[WidgetDataManager] fetchSnapshot success: \(snapshot.activeApps.count) active, \(snapshot.allApps.count) total apps (lastUpdated: \(snapshot.lastUpdated))")
            return snapshot
        } catch {
            print("[WidgetDataManager] fetchSnapshot decode error at \(url.path): \(error)")
            return nil
        }
    }

    public func loadCachedIcon(for bundleIdentifier: String) -> UIImage? {
        guard let iconDir = iconDirectoryURL else { return nil }
        let fileURL = iconDir.appendingPathComponent("\(bundleIdentifier).png")
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let image = UIImage(contentsOfFile: fileURL.path) else {
            return nil
        }
        return image
    }

    @discardableResult
    public func publishWidgetData(activeItems: [WidgetAppItem], allItems: [WidgetAppItem], icons: [String: UIImage] = [:]) -> Bool {
        print("[WidgetDataManager] publishWidgetData: \(activeItems.count) active, \(allItems.count) all items, \(icons.count) icons")
        let snapshot = WidgetDataSnapshot(activeApps: activeItems, allApps: allItems, lastUpdated: Date())
        for (bundleID, iconImage) in icons {
            cacheIcon(iconImage, for: bundleID)
        }
        guard writeSnapshot(snapshot) else { return false }
        pruneRemovedIcons(keeping: Set(allItems.map(\.bundleIdentifier)))
        #if !os(tvOS)
        WidgetCenter.shared.reloadAllTimelines()
        print("[WidgetDataManager] Triggered WidgetCenter.shared.reloadAllTimelines()")
        #else
        NotificationCenter.default.post(name: .TVTopShelfItemsDidChange, object: nil)
        print("[WidgetDataManager] Triggered TVTopShelfItemsDidChange notification")
        #endif
        return true
    }

    private func pruneRemovedIcons(keeping bundleIdentifiers: Set<String>) {
        guard let directory = iconDirectoryURL,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return }
        let keep = Set(bundleIdentifiers.map { $0 + ".png" })
        for file in files where file.pathExtension == "png" && !keep.contains(file.lastPathComponent) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// True when the cached PNG for `bundleIdentifier` is missing or differs from `iconImage`.
    public func isCachedIconStale(_ iconImage: UIImage, for bundleIdentifier: String) -> Bool {
        guard let iconDir = iconDirectoryURL,
              let resized = iconImage.resizing(toFill: CGSize(width: 180, height: 180)),
              let pngData = resized.pngData() else { return false }
        let fileURL = iconDir.appendingPathComponent("\(bundleIdentifier).png")
        guard let existing = try? Data(contentsOf: fileURL) else { return true }
        return existing != pngData
    }

    public func cacheIcon(_ iconImage: UIImage, for bundleIdentifier: String) {
        guard let iconDir = iconDirectoryURL else { return }
        if !FileManager.default.fileExists(atPath: iconDir.path) {
            try? FileManager.default.createDirectory(at: iconDir, withIntermediateDirectories: true)
        }
        let fileURL = iconDir.appendingPathComponent("\(bundleIdentifier).png")
        // Always rewrite when the bytes differ: an app can ship a new icon under the same bundle identifier.
        guard let resized = iconImage.resizing(toFill: CGSize(width: 180, height: 180)),
              let pngData = resized.pngData() else { return }
        if let existing = try? Data(contentsOf: fileURL), existing == pngData { return }
        try? pngData.write(to: fileURL, options: Data.WritingOptions.atomic)
    }

    private func writeSnapshot(_ snapshot: WidgetDataSnapshot) -> Bool {
        guard let url = jsonFileURL else {
            print("[WidgetDataManager] writeSnapshot failed: jsonFileURL is nil")
            return false
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: Data.WritingOptions.atomic)
            print("[WidgetDataManager] Successfully wrote snapshot JSON to \(url.path) (\(data.count) bytes)")
            return true
        } catch {
            print("[WidgetDataManager] Failed to write snapshot JSON: \(error)")
            return false
        }
    }
}

public extension WidgetDataManager {
    static let sharedDefaults: UserDefaults? = {
        guard let appGroup = Bundle.main.altstoreAppGroup else { return nil }
        return UserDefaults(suiteName: appGroup)
    }()

    private static let isVerboseLoggingKey = "isAltWidgetVerboseLoggingEnabled"

    var isVerboseLoggingEnabled: Bool {
        get {
            guard let defaults = Self.sharedDefaults else { return true }
            if defaults.object(forKey: Self.isVerboseLoggingKey) == nil {
                return true
            }
            return defaults.bool(forKey: Self.isVerboseLoggingKey)
        }
        set {
            Self.sharedDefaults?.set(newValue, forKey: Self.isVerboseLoggingKey)
        }
    }
}

