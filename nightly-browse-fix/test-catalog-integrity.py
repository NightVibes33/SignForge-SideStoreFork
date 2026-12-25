#!/usr/bin/env python3
"""Synthetic source-linked regression. No handset, live feed or network needed."""
import os
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
browse = (root / "AltStore/Browse/BrowseViewController.swift").read_text()
source = (root / "AltStore/Core/Model/Source.swift").read_text()

def method(text, prefix):
    start = text.index(prefix)
    # Functions in these production extensions end at the extension's indentation + 4.
    end = text.index("\n    }", text.index("{", start)) + len("\n    }")
    return text[start:end]

index = method(source, "    func setFeaturedApps(")
normalize = method(browse, "    nonisolated static func normalizedCategoryKeys(")
menu = method(browse, "    func makeCategoryActions(")
assert "try await context.perform {" in menu and "viewContext.fetch" not in menu
assert "StoreApp.visibleAppsPredicate" in menu and "Self.normalizedCategoryKeys(rows," in menu
appear = method(browse, "    override func viewWillAppear(")
assert "if !catalogLoading" in appear and "hasLoadedCatalog" not in appear
refresh = method(browse, "    func updateSources()")
assert "guard case .failure" in refresh and "itemCount >" not in refresh

cursor = browse.split("private struct BrowseCatalogPageCursor {", 1)[1].split("\n}", 1)[0]
load_page = method(browse, "    func loadCatalogPage(")
assert "if reset { self.dataSource.items = [] }" in load_page
assert load_page.index("viewContext.existingObject") < load_page.index("self.pageCursor.commit(") < load_page.index("self.dataSource.items = apps")
assert "pageCursor" not in load_page.split("} catch is CancellationError", 1)[1]
featured = (root / "AltStore/Browse/FeaturedViewController.swift").read_text()
assert featured.index("let resolvedShelves:") < featured.index("if resolvedShelves.isEmpty") < featured.index("self.shelves = resolvedShelves")

normalizer = method(browse, "    static func normalizedText(")
assert "guard let text else { return nil }" in method(browse, "    static func predicate(for text:")
assert "guard text != globalSearchText" in featured and "guard text != inlineSearchText" in browse

for controller in (browse, featured):
    start = controller.index("func finish(_ result: Result<InstalledApp, Error>)")
    body = controller[start:controller.index("    func open(_ installedApp:", start)]
    assert "DispatchQueue.main.async {" in body and "requestedID" in body
    assert "app.bundleIdentifier" not in body and "storeApp.bundleIdentifier" not in body
    assert "[weak self, weak sender] progress in" in controller

fixture = r'''
import Foundation

final class StoreApp: NSObject {
    var reads = 0
    let value: String
    var bundleIdentifier: String { reads += 1; return value }
    weak var featuringSource: Source?
    init(_ value: String) { self.value = value }
}
final class Source: NSObject {
    let _apps: NSOrderedSet
    var _featuredApps = NSOrderedSet()
    var _hasFeaturedApps = false
    init(_ apps: [StoreApp]) { _apps = NSOrderedSet(array: apps) }
    // INSERT INDEX
}
enum StoreCategory: String { case games, utilities, other }
@MainActor final class Menu { // INSERT NORMALIZE
}
enum Search { // INSERT TEXT
}
precondition(Search.normalizedText(nil) == nil && Search.normalizedText("  \n\t") == nil)
precondition(Search.normalizedText("  Café  \t Tools \n") == "Café Tools")
precondition(Search.normalizedText("com.tool-7") == "com.tool-7")
struct Cursor { // INSERT CURSOR
}
var cursor = Cursor()
precondition(cursor.commit(requested: 0, rowCount: 48, hasNext: true))
precondition(cursor.index == 0 && cursor.hasNext)
precondition(!cursor.commit(requested: 1, rowCount: 0, hasNext: false))
precondition(cursor.index == 0 && cursor.hasNext, "Disappeared page cannot change visible cursor")
precondition(cursor.commit(requested: 1, rowCount: 1, hasNext: false))
precondition(cursor.index == 1 && !cursor.hasNext)
precondition(cursor.commit(requested: 0, rowCount: 0, hasNext: false))
precondition(cursor.index == 0 && !cursor.hasNext)
let count = 12_000
let apps = (0..<count).map { StoreApp("id.\($0)") }
let twin = StoreApp(apps[7].value)
let source = Source(apps + [twin])
let chosen = Array(apps.reversed())
source.setFeaturedApps(chosen)
precondition(apps.allSatisfy { $0.featuringSource === source } && twin.featuringSource === source)
let reads = (apps + [twin]).reduce(0) { $0 + $1.reads }
precondition(reads <= count * 2 + 1, "Inverse updates must not scan the featured list for every row")
precondition(source._hasFeaturedApps && source._featuredApps.count == count)
precondition((source._featuredApps.firstObject as? StoreApp) === apps.last)
source.setFeaturedApps([apps[7], apps[0], apps[7]])
precondition((source._featuredApps.firstObject as? StoreApp) === apps[7] && source._featuredApps.count == 2)
precondition(twin.featuringSource === source && apps[0].featuringSource === source)
precondition(apps[1].featuringSource == nil)
source.setFeaturedApps([])
precondition(source._hasFeaturedApps && source._featuredApps.count == 0 && twin.featuringSource == nil)
source.setFeaturedApps(nil)
precondition(!source._hasFeaturedApps && source._featuredApps.count == 0)
let rows: [NSDictionary] = [["c": "utilities"], ["c": "games"], [:], ["c": NSNull()],
                            ["c": "unknown"], ["c": "other"], ["c": "games"]]
let keys = Menu.normalizedCategoryKeys(rows, key: "c")
precondition(keys.count == 3 && Set(keys) == Set(["games","utilities","other"]))
precondition(Menu.normalizedCategoryKeys([], key: "c").isEmpty)
print("PASS: actual source membership body, \(count) apps, \(reads) identifier reads; order, duplicate identities, stale inverse clearing, nil vs empty; actual category normalizer for missing/unknown/duplicate keys.")
'''
fixture = fixture.replace("// INSERT INDEX", index).replace("// INSERT NORMALIZE", normalize).replace("// INSERT CURSOR", cursor).replace("// INSERT TEXT", normalizer)
with tempfile.TemporaryDirectory() as directory:
    file = pathlib.Path(directory) / "main.swift"
    file.write_text(fixture)
    subprocess.run([os.environ.get("SWIFT", "swift"), str(file)], check=True)
