//
//  SplashIconCatalog.swift
//  SideStore
//

import Foundation

/// Resolves only icon names explicitly shipped in AltIcons.plist. Keep the
/// mapping independent of UIKit so it can be tested without a device.
struct SplashIconCatalog {
    private struct Entry: Decodable {
        let imageName: String
        let iconName: String
    }

    private let previewNames: [String: String]
    let originalPreviewName: String

    init(data: Data?) {
        let sections = data.flatMap {
            try? PropertyListDecoder().decode([String: [Entry]].self, from: $0)
        } ?? [:]
        originalPreviewName = sections["classic"]?.first {
            $0.iconName == "AppIcon" && !$0.imageName.isEmpty
        }?.imageName ?? "App"

        // The shipped catalog has unique names. Avoid a duplicate-key trap
        // even if a later catalog mistakenly supplies the same icon twice.
        var previews: [String: String] = [:]
        for key in sections.keys.sorted() {
            for entry in sections[key] ?? [] where !entry.iconName.isEmpty && !entry.imageName.isEmpty {
                if previews[entry.iconName] == nil {
                    previews[entry.iconName] = entry.imageName
                }
            }
        }
        previewNames = previews
    }

    func previewName(for alternateIconName: String?) -> String {
        guard let alternateIconName else { return originalPreviewName }
        return previewNames[alternateIconName] ?? originalPreviewName
    }
}
