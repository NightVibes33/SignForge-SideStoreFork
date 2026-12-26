"""Ensure Settings-created navigation items never freeze a resolved theme color.
This checks routing and source semantics; runtime appearance requires simulator/device.
"""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
paths = [
    "AltStore/Settings/SettingsViewController.swift",
    "AltStore/Extensions/UINavigationBarAppearance+TintColor.swift",
    "SideStore/Views/Settings/Advanced/UserCustomizations/UserCustomizationsView.swift",
]
settings, chrome, custom = [(root / path).read_text() for path in paths]

# All five previously frozen Settings route blocks now opt into semantic bar
# inheritance. Other navigation items are not registered or cleared.
assert "navigationItem.standardAppearance = appearance" not in settings
assert "navigationItem.scrollEdgeAppearance = appearance" not in settings
assert settings.count("SideStoreChrome.registerSettingsNavigationItem(") == 5
assert "controller.navigationItem.largeTitleDisplayMode = .always" in settings
assert "self.show(controller, sender: nil)" in settings
assert "FavoritesViewController()" in settings and '"settings.favorites"' in settings
assert "NSHashTable<UINavigationItem>.weakObjects()" in chrome
assert "inheritedSettingsItems.add(item)" in chrome
assert "for item in bar.items ?? [] where inheritedSettingsItems.contains(item)" in chrome
for prop in ("standardAppearance", "scrollEdgeAppearance", "compactAppearance", "compactScrollEdgeAppearance"):
    assert f"item.{prop} != nil" in chrome and f"item.{prop} = nil" in chrome
assert ".reloadData()" not in chrome
assert "let traits = bar.traitCollection" in chrome and "navigationAppearance(for: traits)" in chrome
assert "bar.standardAppearance = appearance" in chrome and "bar.scrollEdgeAppearance = edgeAppearance" in chrome

# The actual Settings view observes the same manager as its editor and resolves
# per-body palette colors rather than keeping SwiftUI Color snapshots.
assert "@ObservedObject private var themeManager = ThemeManager.shared" in custom
assert r"@Environment(\.colorScheme) private var colorScheme" in custom
assert "themeManager.configuration.effectivePalette(dark: colorScheme == .dark)" in custom
for role in ("primary", "text", "secondaryText", "card", "background", "separator"):
    assert f"themeColor(.{role})" in custom
assert "Color.settingsRowBackground" not in custom and "Color.settingsDivider" not in custom
assert "Color(uiColor: .theme" not in custom
assert custom.count(".foregroundColor(.red)") == 3
assert custom.count('.accessibilityIdentifier("appearance.openThemeEditor")') == 1
assert custom.count('.accessibilityIdentifier("appearance.dismissThemeEditor")') == 1
assert '.accessibilityIdentifier("favorites.separateTab")' in custom
assert ".sideStoreMaterialSurface(cornerRadius: 14, nativeControl: true, systemSolid: true)" in custom
assert ".contentShape(Rectangle())" in custom
assert ".sheet(isPresented: $showingThemeEditor)" in custom
assert "ThemePickerView()" in custom
assert "@AppStorage(FavoritesTabPreference.key) private var showsFavoritesTab = false" in custom

for path in paths:
    subprocess.run(["swiftc", "-frontend", "-parse", str(root / path)], check=True, timeout=90)
print("Settings item inheritance, live palette roles, theme/favorites routing and Swift syntax passed.")
