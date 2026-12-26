//
//  View+AltWidget.swift
//  AltStore
//
//  Created by Riley Testut on 8/18/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

import SwiftUI
import WidgetKit

extension View
{
    @ViewBuilder
    func widgetBackground(_ backgroundView: some View) -> some View
    {
        if #available(iOSApplicationExtension 17, *)
        {
            containerBackground(for: .widget) {
                backgroundView
            }
        }
        else
        {
            background(backgroundView)
        }
    }
    
    @ViewBuilder
    func invalidatableContentIfAvailable() -> some View
    {
        if #available(iOSApplicationExtension 17, *)
        {
            self.invalidatableContent()
        }
        else
        {
            self
        }
    }
    
    @ViewBuilder
    func activatesRefreshAllAppsIntent() -> some View
    {
        if #available(iOSApplicationExtension 17, *)
        {
            Button(intent: RefreshAllAppsWidgetIntent()) {
                self
            }
            .buttonStyle(.plain)
        }
        else
        {
            self
        }
    }

    @ViewBuilder
    func pageUpButton(_ widgetID: Int?, _ widgetKind: String) -> some View {
        if #available(iOSApplicationExtension 17, *) {
            Button(intent: PaginationIntent(widgetID, .up, widgetKind)){
                self
            }
            .buttonStyle(.plain)
        } else {
            self
        }
    }

    @ViewBuilder
    func pageDownButton(_ widgetID: Int?, _ widgetKind: String) -> some View {
        if #available(iOSApplicationExtension 17, *) {
            Button(intent: PaginationIntent(widgetID, .down, widgetKind)){
                self
            }
            .buttonStyle(.plain)
        } else {
            self
        }
    }

    /// Opts this view into the widget accent group on iOS 16+, which lets the
    /// system tint it with the user's chosen colour in tinted (accented) mode.
    /// No-op on older OS versions where the API does not exist.
    @ViewBuilder
    func widgetAccentableIfAvailable() -> some View
    {
        if #available(iOSApplicationExtension 16, *)
        {
            self.widgetAccentable()
        }
        else
        {
            self
        }
    }

    /// Applies `luminanceToAlpha()` only when the widget is rendering in
    /// accented (tinted) mode on iOS 16+. This converts the view's pixel
    /// brightness into opacity so the system can overlay the user's chosen
    /// tint colour correctly — without it, images appear as white rectangles
    /// in tinted mode. No-op in fullColor/dark/light mode and on older OS.
    @ViewBuilder
    func luminanceToAlphaInAccentedMode() -> some View
    {
        if #available(iOSApplicationExtension 16, *)
        {
            LuminanceToAlphaWrapper(content: self)
        }
        else
        {
            self
        }
    }

}

/// Helper view that reads widgetRenderingMode (iOS 16+) and conditionally
/// applies luminanceToAlpha(). Kept separate so the environment read is
/// cleanly scoped behind the @available gate.
@available(iOSApplicationExtension 16, *)
private struct LuminanceToAlphaWrapper<Content: View>: View
{
    let content: Content
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if renderingMode == .accented
        {
            content.luminanceToAlpha()
        }
        else
        {
            content
        }
    }
}


// MARK: - Optional full-color Home Screen appearance

/// An immutable snapshot for one timeline render. No app singleton, extra
/// entitlement, cross-process observer, or per-row shared-defaults reads.
struct SideStoreWidgetColors {
    let background, card, text, secondaryText, primary, secondary: Color

    init?(_ configuration: ThemeConfiguration, dark: Bool) {
        guard !configuration.isClassicAppearance else { return nil }
        let palette = configuration.effectivePalette(dark: dark)
        func color(_ role: ThemeColorRole) -> Color? {
            let hex = palette[role]
            guard hex.utf8.count == 7, hex.first == "#",
                  let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
            return Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255, opacity: 1)
        }
        guard let bg = color(.background), let card = color(.card),
              let text = color(.text), let secondaryText = color(.secondaryText),
              let primary = color(.primary), let secondary = color(.secondary) else { return nil }
        self.background = bg; self.card = card
        self.text = text; self.secondaryText = secondaryText
        self.primary = primary; self.secondary = secondary
    }
}

private struct SideStoreWidgetColorsKey: EnvironmentKey {
    static var defaultValue: SideStoreWidgetColors? { nil }
}

extension EnvironmentValues {
    var sideStoreWidgetColors: SideStoreWidgetColors? {
        get { self[SideStoreWidgetColorsKey.self] }
        set { self[SideStoreWidgetColorsKey.self] = newValue }
    }
}

private struct SideStoreWidgetTheme<Content: View>: View {
    let content: Content
    let configuration: ThemeConfiguration
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder var body: some View {
        let colors = SideStoreWidgetColors(configuration, dark: scheme == .dark)
        if #available(iOSApplicationExtension 16, *) {
            FullColorWidgetTheme(content: content, colors: colors)
        } else {
            content.environment(\.sideStoreWidgetColors, colors)
        }
    }
}

@available(iOSApplicationExtension 16, *)
private struct FullColorWidgetTheme<Content: View>: View {
    let content: Content
    let colors: SideStoreWidgetColors?
    @Environment(\.widgetRenderingMode) private var mode

    @ViewBuilder var body: some View {
        if #available(iOSApplicationExtension 17, *) {
            VisibleContainerWidgetTheme(content: content, colors: mode == .fullColor ? colors : nil)
        } else {
            content.environment(\.sideStoreWidgetColors, mode == .fullColor ? colors : nil)
        }
    }
}

@available(iOSApplicationExtension 17, *)
private struct VisibleContainerWidgetTheme<Content: View>: View {
    let content: Content
    let colors: SideStoreWidgetColors?
    @Environment(\.showsWidgetContainerBackground) private var showsContainer

    var body: some View {
        content.environment(\.sideStoreWidgetColors, showsContainer ? colors : nil)
    }
}

extension View {
    func applyingSideStoreWidgetPalette() -> some View {
        SideStoreWidgetTheme(content: self, configuration: ThemeConfiguration.widgetSnapshot())
    }
}
