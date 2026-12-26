#!/usr/bin/env python3
"""Guard appearance integration; these are source checks, not UI automation."""
from pathlib import Path

def read(path):
    return Path(path).read_text()

scene = read("AltStore/SceneDelegate.swift")
assert "candidate.traitOverrides[SideStorePaletteRevisionTrait.self]" in scene
assert "window.windowScene?.windows" in scene and "candidate === window" in scene
assert "case .system: style = .unspecified" in scene
assert "case .dark, .amoled: style = .dark" in scene
assert "lastConfiguration != configuration" in scene
assert "themeUpdateScheduled" in scene and "ThemeManager.themeDidChangeNotification" in scene

chrome = read("AltStore/Extensions/UINavigationBarAppearance+TintColor.swift")
for token in ("themePrimary", "themeText", "themeSecondaryText", "themeSeparator", "themeNavigation"):
    assert token in chrome
assert "sideStoreMaterialSurface" in chrome and "isReduceTransparencyEnabled" in chrome
assert "compactInlineLayoutAppearance" in chrome and "scrollEdgeAppearance" in chrome
assert ".reloadData()" not in chrome and "loadViewIfNeeded()" not in chrome
assert "tint(accent)" in chrome and "foregroundColor(ink)" in chrome

assert "navigationTitleColor(for: traits)" in chrome and "bar.largeTitleTextAttributes = largeAttributes" in chrome
assert "appearance.largeTitleTextAttributes[.foregroundColor] = titleColor" in chrome
myapps = read("AltStore/My Apps/MyAppsViewController.swift")
assert "self.refreshMyAppsHeading()" in myapps and 'self.navigationItem.title = NSLocalizedString("My Apps"' in myapps
assert "SideStoreChrome.navigationTitleColor(for: bar.traitCollection)" in myapps
settings = read("AltStore/Settings/SettingsViewController.swift")
assert "tableView.backgroundColor = .themeBackground" in settings
assert '"settings.userCustomizations"' in settings
custom = read("SideStore/Views/Settings/Advanced/UserCustomizations/UserCustomizationsView.swift")
for token in ("appearance.openThemeEditor", "appearance.dismissThemeEditor", "ThemePickerView()", "sideStoreThemedContent()"):
    assert token in custom
assert "NavigationLink(destination: ThemePickerView())" not in custom
assert ".padding(.vertical, 14)\n                        .contentShape(Rectangle())\n                    }\n                    .buttonStyle(.plain)\n                    .accessibilityIdentifier(\"appearance.openThemeEditor\")" in custom
assert "Color.white.opacity" not in custom
assert "cell.successLabel.textColor = .refreshRed" in read("AltStore/Settings/RefreshAttemptsViewController.swift")
assert "self.titleLabel.textColor = .systemOrange" in read("SideStore/Views/Settings/Auth/AccountVerificationRow.swift")
pill = read("AltStore/Components/PillButton.swift")
assert pill.count("case 6...: self.tintColor = .themeHealthyExpiry") == 2
assert pill.count("case 2...3: self.tintColor = .refreshOrange") == 2
assert pill.count("case 4...5: self.tintColor = .refreshYellow") == 2
assert "case .revoked:" in pill and "case .expired:" in pill
assert "self.readableTitleColor" in pill
editor = read("SideStore/Views/Settings/Advanced/UserCustomizations/ThemePickerView.swift")
assert "ThemeColorRole.allCases" in editor and "screen == .installed ? .healthyExpiry : .primary" in editor
views = Path("SideStore/Views")
count = sum(p.read_text().count(".sideStoreListSurface()") for p in views.rglob("*.swift"))
assert count >= 35, count
print(f"Scene propagation, bars, live editor routing, status semantics, and {count} list/form surfaces pass source checks.")
