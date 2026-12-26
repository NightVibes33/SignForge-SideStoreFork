//
//  FavoriteHeartGlyph.swift
//  SideStore
//

import Foundation

/// The saved state chooses the glyph itself, not UIKit's selected-control
/// appearance, which can add an unwanted square or tinted backplate.
enum FavoriteHeartGlyph {
    static func symbolName(saved: Bool) -> String {
        saved ? "heart.fill" : "heart"
    }

    static func accessibilityValue(saved: Bool) -> String {
        saved
            ? NSLocalizedString("Saved", comment: "Favorite heart accessibility value")
            : NSLocalizedString("Not saved", comment: "Favorite heart accessibility value")
    }
}

#if canImport(UIKit)
@preconcurrency import UIKit

extension FavoriteHeartGlyph {
    @MainActor
    static func image(saved: Bool) -> UIImage? {
        let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        return UIImage(systemName: symbolName(saved: saved), withConfiguration: configuration)?
            .withRenderingMode(.alwaysTemplate)
    }

    @MainActor
    static func apply(to button: UIButton, saved: Bool) {
        // A custom, unconfigured button leaves the 44pt hit target transparent.
        // Never opt into the system UIButton's selected backing. The manager
        // supplies the logical selection; VoiceOver receives that state below.
        if button.configuration != nil { button.configuration = nil }
        button.backgroundColor = .clear
        button.isSelected = false
        button.setImage(image(saved: saved), for: .normal)
        button.tintColor = saved ? .themePrimary : .themeSecondaryText
        button.accessibilityValue = accessibilityValue(saved: saved)
        button.accessibilityTraits = saved ? [.button, .selected] : [.button]
    }
}
#endif
