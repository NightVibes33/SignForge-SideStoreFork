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
        // Keep the actual UIKit bar rendering and its title typography native. The
        // app's preference may adjust its supported background appearance, never
        // a private system-wide Liquid Glass setting.
        let opaque = usesOpaqueMaterial
        if opaque {
            appearance.configureWithOpaqueBackground()
        } else {
            appearance.configureWithDefaultBackground()
        }
        appearance.backgroundColor = barSurface.resolvedColor(with: traits)
        if opaque { appearance.backgroundEffect = nil }
        appearance.shadowColor = UIColor.themeSeparator.resolvedColor(with: traits)
        let titleColor = navigationTitleColor(for: traits)
        // Merge existing attributes so the system retains its native font/size.
        appearance.titleTextAttributes[.foregroundColor] = titleColor
        #if !os(tvOS)
        appearance.largeTitleTextAttributes[.foregroundColor] = titleColor
        #endif
        return appearance
    }

    static var usesOpaqueMaterial: Bool {
        UIAccessibility.isReduceTransparencyEnabled || ThemeManager.shared.configuration.glassStyle == .opaque
    }

    // The slider controls the strength of the app's own tint. It never changes
    // the alpha of UIVisualEffectView, its content, or system glass itself.
    static var materialTintOpacity: CGFloat {
        usesOpaqueMaterial ? 1 : CGFloat(ThemeManager.shared.configuration.materialOpacity)
    }

    static var barSurface: UIColor {
        .themeNavigation.withAlphaComponent(materialTintOpacity)
    }

    /// Reuse ordinary blur for repeated content surfaces (large Browse lists,
    /// artwork cards, etc.). Native Liquid Glass is reserved for app-owned controls.
    /// For Opaque/Reduce Transparency, use no visual effect and a solid palette.
    static func materialBlurStyle(system: UIBlurEffect.Style) -> UIBlurEffect.Style {
        #if os(iOS)
        switch ThemeManager.shared.configuration.glassStyle {
        case .system, .opaque: return system
        case .regular: return .systemMaterial
        case .clear: return .systemUltraThinMaterial
        }
        #else
        return system
        #endif
    }

    struct MaterialSignature: Equatable {
        let style: ThemeGlassStyle
        let opaque: Bool
        let strength: CGFloat
        let tint: UIColor
        let systemBackplate: UIColor
        let blurStyle: UIBlurEffect.Style
        let nativeControl: Bool
    }

    /// Style only the already existing background effect, with an equality guard
    /// so reused banners and irrelevant palette edits don't rebuild visual effects.
    /// nativeControl is opt-in for small interactive surfaces, not scroll-cell layers.
    static func applyMaterial(to view: UIVisualEffectView, signature: inout MaterialSignature?,
                              systemBlur: UIBlurEffect.Style, systemBackplate: UIColor = .clear,
                              nativeControl: Bool = false) {
        let config = ThemeManager.shared.configuration
        let traits = view.traitCollection
        let tint = UIColor.themeCard.resolvedColor(with: traits)
        let next = MaterialSignature(style: config.glassStyle, opaque: usesOpaqueMaterial,
                                     strength: materialTintOpacity, tint: tint,
                                     systemBackplate: systemBackplate.resolvedColor(with: traits),
                                     blurStyle: materialBlurStyle(system: systemBlur),
                                     nativeControl: nativeControl)
        guard signature != next else { return }
        signature = next

        if next.opaque {
            view.effect = nil
            view.backgroundColor = .clear
            view.contentView.backgroundColor = tint
            return
        }

        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *), nativeControl,
           next.style == .regular || next.style == .clear {
            let glass = UIGlassEffect(style: next.style == .clear ? .clear : .regular)
            // This view is a background; UIKit continues to own its text-field
            // or button's focus and touch behavior.
            glass.isInteractive = false
            glass.tintColor = next.strength > 0 ? tint.withAlphaComponent(next.strength) : nil
            view.backgroundColor = .clear
            view.contentView.backgroundColor = .clear
            view.effect = glass
            return
        }
        #endif

        view.effect = UIBlurEffect(style: next.blurStyle)
        view.backgroundColor = next.style == .system ? next.systemBackplate : .clear
        view.contentView.backgroundColor = tint.withAlphaComponent(next.strength)
    }

    // A UINavigationItem's appearance overrides the bar's current appearance.
    // Settings used to copy concrete resolved colors into every pushed item and
    // keep them until the controller was destroyed. Register only those items
    // that should inherit semantic Settings chrome; do not touch app detail,
    // source headers, permission flows, or other custom navigation items.
    #if !os(tvOS)
    private static let inheritedSettingsItems = NSHashTable<UINavigationItem>.weakObjects()

    private static func clearSettingsItemAppearance(_ item: UINavigationItem) {
        if item.standardAppearance != nil { item.standardAppearance = nil }
        if item.scrollEdgeAppearance != nil { item.scrollEdgeAppearance = nil }
        if item.compactAppearance != nil { item.compactAppearance = nil }
        if #available(iOS 15.0, *), item.compactScrollEdgeAppearance != nil {
            item.compactScrollEdgeAppearance = nil
        }
    }
    #endif

    static func registerSettingsNavigationItem(_ item: UINavigationItem) {
        #if !os(tvOS)
        inheritedSettingsItems.add(item)
        clearSettingsItemAppearance(item)
        #endif
    }

    static func apply(to bar: UINavigationBar) {
        #if !os(tvOS)
        // The already-instantiated navigation stack is cheap to inspect.
        // Clearing only marked overrides lets each item inherit both edge
        // appearances in the actual bar's current trait collection.
        for item in bar.items ?? [] where inheritedSettingsItems.contains(item) {
            clearSettingsItemAppearance(item)
        }
        #endif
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
        if usesOpaqueMaterial {
            appearance.configureWithOpaqueBackground()
        } else {
            appearance.configureWithDefaultBackground()
        }
        appearance.backgroundColor = barSurface
        if usesOpaqueMaterial { appearance.backgroundEffect = nil }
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
    @Environment(\.colorScheme) private var scheme

    let cornerRadius: CGFloat
    let nativeControl: Bool
    let systemSolid: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let config = manager.configuration
        let traits = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let tint = Color(uiColor: manager.color(role: .card, traits: traits))
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency || config.glassStyle == .opaque || (config.glassStyle == .system && systemSolid) {
            content.background(tint, in: shape)
        } else {
            #if os(iOS) && compiler(>=6.2)
            if #available(iOS 26.0, *), nativeControl,
               config.glassStyle == .regular || config.glassStyle == .clear {
                let variant: Glass = config.glassStyle == .clear ? .clear : .regular
                let glassTint = config.materialOpacity > 0 ? tint.opacity(config.materialOpacity) : nil
                content.glassEffect(variant.tint(glassTint).interactive(), in: shape)
            } else {
                materialFallback(content: content, tint: tint, shape: shape, configuration: config)
            }
            #else
            materialFallback(content: content, tint: tint, shape: shape, configuration: config)
            #endif
        }
    }

    private func materialFallback(content: Content, tint: Color, shape: RoundedRectangle,
                                  configuration: ThemeConfiguration) -> some View {
        let material: Material = configuration.glassStyle == .regular ? .regular : .ultraThin
        return content.background {
            ZStack {
                shape.fill(material)
                shape.fill(tint.opacity(configuration.materialOpacity))
            }
        }
    }
}

extension View {
    // A real control may opt into native glass; read-only content stays at the
    // material layer. systemSolid preserves an existing solid control in System.
    func sideStoreMaterialSurface(cornerRadius: CGFloat = 16, nativeControl: Bool = false,
                                  systemSolid: Bool = false) -> some View {
        modifier(SideStoreMaterialSurface(cornerRadius: cornerRadius, nativeControl: nativeControl,
                                          systemSolid: systemSolid))
    }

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
