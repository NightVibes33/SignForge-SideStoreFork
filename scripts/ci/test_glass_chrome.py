"""Guard the public glass APIs, accessibility fallback and safe application scope.
Source/parse tests only. Actual rendering checks belong to the iOS simulator/device.
"""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
paths = [
    "AltStore/Extensions/UINavigationBarAppearance+TintColor.swift",
    "AltStore/SceneDelegate.swift",
    "AltStore/Components/AppBannerView.swift",
    "AltStore/Sources/Components/AddSourceTextFieldCell.swift",
    "SideStore/Views/Onboarding/OnboardingView.swift",
    "SideStore/Views/Settings/Advanced/UserCustomizations/UserCustomizationsView.swift",
]
chrome, scene, banner, source_input, onboarding, custom = [(root / path).read_text() for path in paths]

# Native APIs, compile-time SDK and run-time iOS version availability. The
# explicit style is restricted to small opt-in controls rather than a glass per card.
assert chrome.count("#if os(iOS) && compiler(>=6.2)") == 2
assert chrome.count("if #available(iOS 26.0, *), nativeControl,") == 2
assert "UIGlassEffect(style: next.style == .clear ? .clear : .regular)" in chrome
assert "let variant: Glass = config.glassStyle == .clear ? .clear : .regular" in chrome
assert "content.glassEffect(variant.tint(glassTint).interactive(), in: shape)" in chrome
assert "glass.tintColor = next.strength > 0 ? tint.withAlphaComponent(next.strength) : nil" in chrome
assert "guard signature != next else { return }" in chrome
assert "if next.opaque {" in chrome and "view.effect = nil" in chrome
assert "UIAccessibility.isReduceTransparencyEnabled || ThemeManager.shared.configuration.glassStyle == .opaque" in chrome
assert "reduceTransparency || config.glassStyle == .opaque" in chrome
assert "view.effect = UIBlurEffect(style: next.blurStyle)" in chrome
assert "case .regular: return .systemMaterial" in chrome
assert "case .clear: return .systemUltraThinMaterial" in chrome
assert "view.contentView.backgroundColor = tint.withAlphaComponent(next.strength)" in chrome
assert "view.alpha =" not in chrome and "content.opacity(" not in chrome
assert "appearance.configureWithDefaultBackground()" in chrome and "appearance.configureWithOpaqueBackground()" in chrome
assert "appearance.largeTitleTextAttributes[.foregroundColor] = titleColor" in chrome
assert "bar.largeTitleTextAttributes = largeAttributes" in chrome

# Native glass doesn't multiply on Browse rows; cache and paint the existing
# effect only. No data/pagination/artwork behavior is coupled to the material.
assert "nativeControl: true" not in banner
assert "SideStoreChrome.applyMaterial(to: self.backgroundEffectView" in banner
assert "signature: &self.materialSignature" in banner
theme_notification = banner.split("@objc private func catalogThemeChanged", 1)[1].split("private func applyCatalogTheme()", 1)[0]
assert "if self.window != nil { applyCatalogTheme() }" in theme_notification and "update()" not in theme_notification
assert "self.titleLabel.textColor = .themeText" in banner
assert "UIAccessibility.reduceTransparencyStatusDidChangeNotification" in banner
assert "UIAccessibility.reduceTransparencyStatusDidChangeNotification" in source_input
assert "systemBlur: blur, systemBackplate: .themeCard, nativeControl: true" in source_input
assert "self.backgroundEffectView.contentView.addSubview(self.textField)" in source_input

# Two actual onboarding buttons opt into interactive glass, but step/summary
# content remains ordinary material. The real Theme Manager button retains its
# stable sheet attachment, padded hit region and accessible ID.
assert onboarding.count("sideStoreMaterialSurface(cornerRadius: 12, nativeControl: true)") == 2
assert "sideStoreMaterialSurface(cornerRadius: 24)" in onboarding
assert "sideStoreMaterialSurface(cornerRadius: 16)" in onboarding
theme_button = custom.split("SwiftUI.Button(action: { showingThemeEditor = true })", 1)[1].split(".sheet(isPresented: $showingThemeEditor)", 1)[0]
assert "sideStoreMaterialSurface(cornerRadius: 14, nativeControl: true, systemSolid: true)" in theme_button
assert theme_button.index(".sideStoreMaterialSurface(") < theme_button.index(".contentShape(Rectangle())") < theme_button.index(".buttonStyle(.plain)")
assert "appearance.openThemeEditor" in theme_button
assert "chromeConfiguration.showsNewsColorBorders = true" in scene
assert "lastConfiguration != chromeConfiguration" in scene
assert "UIAccessibility.reduceTransparencyStatusDidChangeNotification" in scene

for path in paths:
    subprocess.run(["swiftc", "-frontend", "-parse", str(root / path)], check=True, timeout=90)
print("App-owned glass routing, blur fallback, accessibility, tint-only and Swift syntax checks passed.")
