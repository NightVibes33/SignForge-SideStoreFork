//
//  UINavigationBarAppearance+TintColor.swift
//  AltStore
//
//  Created by Riley Testut on 4/4/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import SwiftUI

extension UINavigationBarAppearance
{
    func configureWithTintColor(_ tintColor: UIColor)
    {
        let buttonAppearance = UIBarButtonItemAppearance(style: .plain)
        buttonAppearance.normal.titleTextAttributes = [.foregroundColor: tintColor]
        self.buttonAppearance = buttonAppearance
        
        let backButtonImage = UIImage(systemName: "chevron.backward")?.withTintColor(tintColor, renderingMode: .alwaysOriginal)
        self.setBackIndicatorImage(backButtonImage, transitionMaskImage: backButtonImage)
    }
}

@MainActor
enum SideStoreChrome {
    /// UIKit copies navigation appearances and may resolve dynamic attributed
    /// title colors outside the window's traits. Resolve title ink explicitly
    /// against the current bar's palette instead of storing a dynamic provider.
    static func navigationTitleColor(for traits: UITraitCollection) -> UIColor {
        let palette = ThemeManager.shared.configuration.effectivePalette(dark: traits.userInterfaceStyle == .dark)
        return UIColor(hex: palette.navigationTitleHex) ?? UIColor.label.resolvedColor(with: traits)
    }

    static func navigationAppearance(for traits: UITraitCollection = .current,
                                     scrollEdge: Bool = false) -> UINavigationBarAppearance {
        let appearance = UINavigationBarAppearance()
        let reduced = UIAccessibility.isReduceTransparencyEnabled
        if scrollEdge && reduced {
            appearance.configureWithOpaqueBackground()
        } else {
            appearance.configureWithDefaultBackground()
        }
        appearance.backgroundColor = barSurface.resolvedColor(with: traits)
        if reduced { appearance.backgroundEffect = nil }
        appearance.shadowColor = UIColor.themeSeparator.resolvedColor(with: traits)
        let titleColor = navigationTitleColor(for: traits)
        // Merge existing attributes so the system retains its native font/size.
        appearance.titleTextAttributes[.foregroundColor] = titleColor
        #if !os(tvOS)
        appearance.largeTitleTextAttributes[.foregroundColor] = titleColor
        #endif
        return appearance
    }

    static var barSurface: UIColor {
        let opacity = ThemeManager.shared.configuration.materialOpacity
        return .themeNavigation.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : CGFloat(opacity))
    }

    static func apply(to bar: UINavigationBar) {
        let traits = bar.traitCollection
        let appearance = navigationAppearance(for: traits)
        let titleColor = navigationTitleColor(for: traits)
        bar.tintColor = .themePrimary
        var inlineAttributes = bar.titleTextAttributes ?? [:]
        inlineAttributes[.foregroundColor] = titleColor
        bar.titleTextAttributes = inlineAttributes
        bar.standardAppearance = appearance
        #if !os(tvOS)
        var largeAttributes = bar.largeTitleTextAttributes ?? [:]
        largeAttributes[.foregroundColor] = titleColor
        bar.largeTitleTextAttributes = largeAttributes
        let edgeAppearance = navigationAppearance(for: traits, scrollEdge: true)
        bar.scrollEdgeAppearance = edgeAppearance
        bar.compactAppearance = appearance
        if #available(iOS 15.0, *) { bar.compactScrollEdgeAppearance = edgeAppearance }
        #endif
        bar.setNeedsLayout()
    }

    static func apply(to bar: UITabBar) {
        bar.tintColor = .themePrimary
        #if !os(tvOS)
        bar.unselectedItemTintColor = .themeSecondaryText
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundColor = barSurface
        if UIAccessibility.isReduceTransparencyEnabled { appearance.backgroundEffect = nil }
        appearance.shadowColor = .themeSeparator
        for item in [appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance, appearance.compactInlineLayoutAppearance] {
            item.normal.iconColor = .themeSecondaryText
            item.normal.titleTextAttributes = [.foregroundColor: UIColor.themeSecondaryText]
            item.selected.iconColor = .themePrimary
            item.selected.titleTextAttributes = [.foregroundColor: UIColor.themePrimary]
            // Badge color intentionally remains system-owned.
        }
        bar.standardAppearance = appearance
        if #available(iOS 15.0, *) { bar.scrollEdgeAppearance = appearance }
        #endif
    }

    // Touch only instantiated bars. No lookups, reloads, root replacement or view loading.
    static func updateVisibleChrome(_ controller: UIViewController?) {
        guard let controller, controller.isViewLoaded else { return }
        if let tab = controller as? UITabBarController {
            apply(to: tab.tabBar)
            updateVisibleChrome(tab.selectedViewController)
        } else if let navigation = controller as? UINavigationController {
            apply(to: navigation.navigationBar)
            updateVisibleChrome(navigation.topViewController)
        } else {
            // The sidebar host embeds its selected controller; UIKit owns other container internals.
            for child in controller.children where child.isViewLoaded && child.viewIfLoaded?.window != nil {
                if child is UINavigationController || child is UITabBarController { updateVisibleChrome(child) }
            }
        }
        #if !os(tvOS)
        controller.setNeedsStatusBarAppearanceUpdate()
        #endif
        if let modal = controller.presentedViewController, modal is UINavigationController ||
                modal is UITabBarController || Bundle(for: type(of: modal)) == Bundle.main {
            updateVisibleChrome(modal)
        }
    }

    // Legacy Settings storyboards contain neutral, literal labels. Install semantic colors
    // on app-owned label/stack outlets once, without touching control internals or status hues.
    private static let styledLabels = NSHashTable<UILabel>.weakObjects()

    static func styleSettingsLabels(in container: UIView) {
        for child in container.subviews {
            #if !os(tvOS)
            if let toggle = child as? UISwitch { toggle.onTintColor = .themePrimary; continue }
            #endif
            if let label = child as? UILabel, !styledLabels.contains(label), let color = label.textColor {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                let resolved = color.resolvedColor(with: label.traitCollection)
                if resolved.getRed(&r, green: &g, blue: &b, alpha: &a),
                   max(r, max(g, b)) - min(r, min(g, b)) < 0.01 {
                    label.textColor = (a < 0.97 || (r > 0.2 && r < 0.85)) ? .themeSecondaryText : .themeText
                    styledLabels.add(label)
                }
            } else if child is UIStackView || type(of: child) == UIView.self {
                styleSettingsLabels(in: child)
            }
        }
    }
}

// Rebind SwiftUI environment colors without .id(), preserving drafts, navigation, and scroll.
private struct SideStoreThemeContent: ViewModifier {
    @ObservedObject private var manager = ThemeManager.shared
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let accent = Color(uiColor: manager.color(role: .primary, traits: traits))
        let ink = Color(uiColor: manager.color(role: .text, traits: traits))
        content.tint(accent).accentColor(accent).foregroundColor(ink)
            .background(Color(uiColor: manager.color(role: .background, traits: traits)))
    }
}

private struct SideStoreMaterialSurface: ViewModifier {
    @ObservedObject private var manager = ThemeManager.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            if reduceTransparency {
                Color(uiColor: .themeCard)
            } else {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Color(uiColor: .themeCard).opacity(manager.configuration.materialOpacity)
                }
            }
        }
    }
}

extension View {
    func sideStoreMaterialSurface() -> some View { modifier(SideStoreMaterialSurface()) }

    func sideStoreThemedContent() -> some View { modifier(SideStoreThemeContent()) }

    @ViewBuilder
    func sideStoreListSurface() -> some View {
        if #available(iOS 16.0, tvOS 16.0, *) {
            self.scrollContentBackground(.hidden).background(Color(uiColor: .themeBackground))
        } else {
            self.background(Color(uiColor: .themeBackground))
        }
    }
}

extension UIColor {
    // Choose the higher WCAG black/white contrast for glyphs on a user-selected accent.
    static var sideStoreOnAccent: UIColor {
        UIColor { traits in
            let background = UIColor.themePrimary.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard background.getRed(&r, green: &g, blue: &b, alpha: &a) else { return .white }
            func linear(_ v: CGFloat) -> Double {
                let n = Double(v)
                return n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4)
            }
            let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
            return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .black : .white
        }
    }
}
