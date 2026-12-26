"""Validate the actual Favorites routing/layout code without requiring a signed iPhone."""
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET

root = Path(__file__).resolve().parents[2]
tabs_path = root / "AltStore/TabBarController.swift"
settings_path = root / "AltStore/Settings/SettingsViewController.swift"
custom_path = root / "SideStore/Views/Settings/Advanced/UserCustomizations/UserCustomizationsView.swift"
tabs = tabs_path.read_text()
settings = settings_path.read_text()
custom = custom_path.read_text()

# Static settings tables must keep all section indices (incl. optional account,
# advanced settings and diagnostics) intact; both platform layouts use the same row order.
for path in ("AltStore/Settings/Settings.storyboard", "AltStore/Settings/tvOS/Settings.storyboard"):
    tree = ET.parse(root / path)
    ids = [obj.attrib["id"] for obj in tree.iter() if "id" in obj.attrib]
    assert len(ids) == len(set(ids)), f"{path}: duplicate Interface Builder ID"
    sections = tree.findall(".//tableViewSection")
    assert len(sections) == 11, f"{path}: static section count changed"
    rows = sections[3].findall("./cells/tableViewCell")
    assert len(rows) == 2
    assert rows[0].find(".//label").attrib["text"] == "Change App Icon"
    assert rows[0].find(".//segue") is not None, "existing icon route must remain"
    assert rows[1].find(".//label").attrib["text"] == "Favorites"
    assert rows[1].find(".//segue") is None, "Favorites route must use the controller, not a dangling storyboard segue"
    assert rows[0].find(".//integer").attrib["value"] == "1"
    assert rows[1].find(".//integer").attrib["value"] == "3"
    assert len(sections[9].findall("./cells/tableViewCell")) == 13
    assert len(sections[10].findall("./cells/tableViewCell")) == 2

assert 'cell.accessibilityIdentifier = "settings.favorites"' in settings
display_case = settings.split("verboseLog(\"[SettingsVC] didSelectRowAt", 1)[1].split("case .display:", 1)[1].split("case .appRefresh:", 1)[0]
assert "DisplayRow.favorites.rawValue" in display_case
assert "FavoritesViewController()" in display_case and "pushViewController(favorites" in display_case
assert "@AppStorage(FavoritesTabPreference.key) private var showsFavoritesTab = false" in custom
assert 'accessibilityIdentifier("favorites.separateTab")' in custom and "Updates immediately" in custom
assert "Applies next launch" not in custom
assert "Sources and News move to More" in custom
toggle = custom.split("Toggle(isOn: Binding(", 1)[1].split('accessibilityIdentifier("favorites.separateTab")', 1)[0]
assert toggle.index("showsFavoritesTab = enabled") < toggle.index("NotificationCenter.default.post(name: FavoritesTabPreference.didChangeNotification")
assert "guard enabled != showsFavoritesTab" in toggle
assert "name: FavoritesTabPreference.didChangeNotification" in tabs
assert "name: UIScene.didActivateNotification" in tabs
assert "self.scheduleFavoritesTabUpdate()" in tabs
assert "self.applyFavoritesPreference(atLaunch: false)" in tabs
assert "enabled != installed, !self.favoritesUpdateScheduled" in tabs
assert "window.windowScene?.activationState == .foregroundActive" in tabs
assert "self.currentTabIdentity()" in tabs and "restoredSelection(previous: previous" in tabs
classic = tabs.split("func updateClassicFavorites(", 1)[1].split("// iPad on iOS", 1)[0]
assert "self.setViewControllers(controllers, animated: false)" in classic
assert "self.selectedViewController = selected" in classic
assert "self.popToRootViewController" not in classic and "instantiateViewController" not in classic
assert "self.customizableViewControllers = self.originalCustomizableControllers" in classic
assert "group.children = next" in tabs and "self.setTabs(next, animated: false)" in tabs
assert "return self.makeSidebarTabs().map" in tabs
assert "for item in next where !item.allowsHiding { item.isHidden = false }" in tabs
assert "appearance.openThemeEditor" in custom and ".contentShape(Rectangle())" in custom
assert "self.selectedIndex = tab.rawValue" not in tabs
assert "self.selectedViewController = controller" in tabs
assert "self.customizableViewControllers = []" in tabs
assert "item.allowsHiding = tab != .settings && tab != .favorites" in tabs
assert "tabs[tab.rawValue]" not in tabs, "modern sidebar must not assume mutable order"
assert "tab.isHidden = tab.allowsHiding && hidden.contains(tab.identifier)" in tabs
assert "let favorites = FavoritesViewController()" in tabs
assert 'navigation.tabBarItem.accessibilityIdentifier = "favorites.tab"' in tabs

# Compile and run the *shipping* Foundation-only order/preference policy, not a reimplementation in Python.
start = tabs.index("enum FavoritesTabPreference")
end = tabs.index("// MARK: - End favorites navigation layout", start)
with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "Layout.swift"
    source.write_text("import Foundation\n" + tabs[start:end] + r"""
let original = ["news", "sources", "browse", "myApps", "settings"]
let direct = ["browse", "myApps", "favorites", "settings", "sources", "news"]
let sidebar = original + ["favorites"]
for supportsSidebar in [false, true] {
    precondition(FavoritesTabPreference.orderedTabs(enabled: false, supportsSidebar: supportsSidebar).map(\.identifier) == original)
    let enabled = FavoritesTabPreference.orderedTabs(enabled: true, supportsSidebar: supportsSidebar).map(\.identifier)
    precondition(enabled == (supportsSidebar ? sidebar : direct))
    precondition(enabled.count == 6 && Set(enabled).count == 6)
    precondition(enabled.contains("settings") && enabled.contains("news"))
    if !supportsSidebar {
        precondition(Array(enabled.prefix(4)) == ["browse", "myApps", "favorites", "settings"])
        precondition(Set(enabled.suffix(2)) == Set(["sources", "news"]))
    }
    // Switching either direction retains every original route by identity,
    // especially the active Settings stack where the toggle is displayed.
    for tab in FavoritesTabPreference.originalTabs {
        precondition(FavoritesTabPreference.restoredSelection(previous: tab, enabled: true, supportsSidebar: supportsSidebar) == tab)
        precondition(FavoritesTabPreference.restoredSelection(previous: tab, enabled: false, supportsSidebar: supportsSidebar) == tab)
    }
    precondition(FavoritesTabPreference.restoredSelection(previous: .favorites, enabled: true, supportsSidebar: supportsSidebar) == .favorites)
    precondition(FavoritesTabPreference.restoredSelection(previous: .favorites, enabled: false, supportsSidebar: supportsSidebar) == .browse)
    precondition(FavoritesTabPreference.restoredSelection(previous: nil, enabled: true, supportsSidebar: supportsSidebar) == .browse)
    precondition(FavoritesTabPreference.restoredSelection(previous: .browse, enabled: false, supportsSidebar: supportsSidebar, hidden: [.browse]) == .settings)
    precondition(FavoritesTabPreference.restoredSelection(previous: .settings, enabled: true, supportsSidebar: supportsSidebar, hidden: [.settings]) == .settings)
}
precondition(FavoritesTabPreference.originalTabs.map(\.rawValue) == [0, 1, 2, 3, 4])
let suite = "SideStore.FavoritesNavigationRegressions.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
precondition(!FavoritesTabPreference.isEnabled(in: defaults))
defaults.set(true, forKey: FavoritesTabPreference.key)
precondition(FavoritesTabPreference.isEnabled(in: defaults))
precondition(FavoritesTabPreference.isEnabled(in: UserDefaults(suiteName: suite)!))
defaults.set(false, forKey: FavoritesTabPreference.key)
precondition(!FavoritesTabPreference.isEnabled(in: defaults))
print("Native Favorites live route selection, 5-tab layout and persisted opt-in passed")
""")
    subprocess.run(["swift", str(source)], check=True, timeout=90)
for swift in (tabs_path, settings_path, custom_path):
    subprocess.run(["swiftc", "-frontend", "-parse", str(swift)], check=True, timeout=90)
print("Favorites settings storyboard, routing, persistence and Swift syntax checks passed.")
