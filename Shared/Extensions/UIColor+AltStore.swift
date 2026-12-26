//
//  UIColor+AltStore.swift
//  AltStore
//
//  Created by Riley Testut on 5/9/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

public extension ThemeConfiguration {
    /// Only the versioned active palette enters the existing signed app group.
    /// If unavailable (e.g. certain signing configurations), keep system defaults.
    static func widgetSnapshot() -> ThemeConfiguration {
        guard let data = WidgetDataManager.sharedDefaults?.data(forKey: widgetDefaultsKey),
              let model = try? decode(data) else { return .standard }
        return model.widgetAppearanceConfiguration
    }
    static var hasWidgetOverride: Bool { !widgetSnapshot().isClassicAppearance }
}

public extension UIColor {
    private static func namedColor(_ name: String) -> UIColor? {
        UIColor(named: name, in: .main, compatibleWith: nil)
    }

    private static func themeColor(_ role: ThemeColorRole) -> UIColor {
        #if WIDGET_EXTENSION
        let snapshot = ThemeConfiguration.widgetSnapshot()
        return UIColor { traits in
            let hex = snapshot.effectivePalette(dark: traits.userInterfaceStyle == .dark)[role]
            return UIColor(hexString: hex) ?? .label
        }
        #else
        return SideStorePaletteSnapshot.dynamic(role)
        #endif
    }

    static var themePrimary: UIColor { themeColor(.primary) }
    static var themeSecondary: UIColor { themeColor(.secondary) }
    static var themeBackground: UIColor { themeColor(.background) }
    static var themeCard: UIColor { themeColor(.card) }
    static var themeText: UIColor { themeColor(.text) }
    static var themeSecondaryText: UIColor { themeColor(.secondaryText) }
    static var themeSeparator: UIColor { themeColor(.separator) }
    static var themeNavigation: UIColor { themeColor(.navigation) }
    static var themeHealthyExpiry: UIColor { themeColor(.healthyExpiry) }

    static func themeLegibleForeground(on background: UIColor, traits: UITraitCollection) -> UIColor {
        let surface = background.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        guard surface.getRed(&r, green:&g, blue:&b, alpha:nil) else { return .label }
        func linear(_ component: CGFloat) -> Double {
            let s = min(1, max(0, Double(component)))
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let y = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return (y + 0.05) / 0.05 >= 1.05 / (y + 0.05) ? .black : .white
    }

    static var altPrimary: UIColor { themePrimary }
    static let defaultAltPrimary = namedColor("Primary") ?? UIColor(red:164/255, green:5/255, blue:250/255, alpha:1)
    static let deltaPrimary = namedColor("DeltaPrimary")
    static let clipPrimary = namedColor("ClipPrimary")

    static let refreshRed = namedColor("RefreshRed") ?? .systemRed
    static let refreshOrange = namedColor("RefreshOrange") ?? .systemOrange
    static let refreshYellow = namedColor("RefreshYellow") ?? .systemYellow
    static let refreshGreen = namedColor("RefreshGreen") ?? .systemGreen

    static var altBackground: UIColor { themeBackground }

    // Unconverted legacy controls expect the original purple artwork in Classic;
    // newly themed surfaces use semantic tokens instead.
    private static func legacySurface(_ name: String, _ role: ThemeColorRole) -> UIColor {
        let fallback = namedColor(name)
        #if WIDGET_EXTENSION
        let config = ThemeConfiguration.widgetSnapshot()
        return config.isClassicAppearance ? (fallback ?? themeColor(role)) : themeColor(role)
        #else
        return UIColor { traits in
            if #available(iOS 17.0, tvOS 17.0, *) { _ = traits[SideStorePaletteRevisionTrait.self] }
            if SideStorePaletteSnapshot.shared.value.isClassicAppearance, let fallback {
                return fallback.resolvedColor(with: traits)
            }
            return SideStorePaletteSnapshot.resolve(role, traits: traits)
        }
        #endif
    }
    static var settingsBackground: UIColor { legacySurface("SettingsBackground", .background) }
    static var settingsHighlighted: UIColor { legacySurface("SettingsHighlighted", .card) }
    static var altInvertedPrimary: UIColor { settingsHighlighted }
}

public extension UIColor
{
    private static let brightnessMaxThreshold = 0.85
    private static let brightnessMinThreshold = 0.35

    private static let saturationBrightnessThreshold = 0.5

    var adjustedForDisplay: UIColor {
        guard self.isTooBright || self.isTooDark else { return self }

        return UIColor { traits in
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            guard self.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil) else { return self }

            brightness = min(brightness, UIColor.brightnessMaxThreshold)

            if traits.userInterfaceStyle == .dark
            {
                // Only raise brightness when in dark mode.
                brightness = max(brightness, UIColor.brightnessMinThreshold)
            }

            let color = UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1.0)
            return color
        }
    }

    var isTooBright: Bool {
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0

        guard self.getHue(nil, saturation: &saturation, brightness: &brightness, alpha: nil) else { return false }

        let isTooBright = (brightness >= UIColor.brightnessMaxThreshold && saturation <= UIColor.saturationBrightnessThreshold)
        return isTooBright
    }

    var isTooDark: Bool {
        var brightness: CGFloat = 0
        guard self.getHue(nil, saturation: nil, brightness: &brightness, alpha: nil) else { return false }

        let isTooDark = brightness <= UIColor.brightnessMinThreshold
        return isTooDark
    }
}

