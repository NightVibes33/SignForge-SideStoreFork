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
assert "pageCursor.nextPage == 0" in appear and "needsCatalogRefresh" in appear
refresh = method(browse, "    func updateSources()")
assert "guard case .failure" in refresh and "itemCount >" not in refresh

cursor = browse.split("struct CatalogScrollCursor<ID: Hashable> {", 1)[1].split("\n}", 1)[0]
load_page = method(browse, "    func loadCatalogPage(")
featured = (root / "AltStore/Browse/FeaturedViewController.swift").read_text()

# V6: no per-record view-context validation during append, and empty results
# must not turn off the only gesture that can ask the source to refresh.
assert "liveContext.perform {" in load_page and "existingCatalogIDs(candidates, in: liveContext)" in load_page
assert "availableApp(with:" not in load_page
base_data = (root / "AltStore/Core/DataSources/CellContentDataSource.swift").read_text()
assert "if contentView.refreshControl == nil { contentView.isScrollEnabled = false }" in method(base_data, "    private func showPlaceholderView(")
assert "contentView.isScrollEnabled = previousScrollEnabled" in method(base_data, "    private func hidePlaceholderView(")
title_icon = method(browse, "    func updateTitleIcon(")
assert "if titleIconURL != url { clearTitleIcon() }" in title_icon
assert "guard titleIconTask == nil" in title_icon and "!Task.isCancelled" in title_icon
assert "self.titleIconURL == url" in title_icon
assert "card.configure(for: app, showSourceIcon: false)" in featured

# Both screens must keep the source-query sentinel and append rather than replacing
# the user's previous page. The UI never enables the old page navigation selectors.
for controller in (browse, featured):
    assert "override func scrollViewDidScroll" in controller
    assert "maybeLoadMore()" in controller
    assert "pageCursor.begin()" in controller and "pageCursor.owns(" in controller
    assert "pageCursor.accept(" in controller and "pageCursor.reject(" in controller
    assert "context.setQueryGenerationFrom(.current)" in controller
    assert "collectionView.performBatchUpdates" in controller
    assert "previousCatalogPage" not in controller and "nextCatalogPage" not in controller
    assert "nextShelfPage" not in controller and "previousShelfPage" not in controller
assert "self.dataSource.items = []" in load_page and "if reset {" in load_page
assert load_page.index("pageCursor.begin()") < load_page.index("self.dataSource.items = []")
assert "self.dataSource.items + additions" in load_page
assert "ArrayCollectionViewDataSource<NSManagedObjectID>" in browse
assert "private var shelves: [(source: NSManagedObjectID, apps: [NSManagedObjectID])]" in featured
assert "self.shelves.append(contentsOf: additions)" in featured
assert "self.collectionView.insertSections(sections)" in featured
assert "if requested == 0 {" in featured and "q.fetchLimit = pageSize + 1" in featured

add = (root / "AltStore/Sources/AddSourceViewController.swift").read_text()
sources_view = (root / "AltStore/Sources/SourcesViewController.swift").read_text()
deep = method(sources_view, "    func handleAddSourceDeepLink()")
assert "newViewContext(parent: nil)" in deep and "managedObjectContext: previewContext" in deep
assert "previewContext.save" not in deep
preview = method(add, "    func fetchSourcePreview(")
assert "promise(.failure(error))" in preview and ".receive(on: RunLoop.main)" in preview
assert ".switchToLatest()" in method(add, "    func startPipeline()")
assert "batch.record(result, for: url)" in add and "record(.failure(error))" in add
batch_start = add.index("private struct RecommendedSourceResults<Value> {")
batch_end = add.index("\n}", batch_start) + len("\n}")
batch_source = add[batch_start:batch_end].replace("private struct", "struct", 1)
row_start = add.index("private struct SourceButtonRequest<ID: Hashable> {")
row_end = add.index("\n}", row_start) + len("\n}")
row_source = add[row_start:row_end].replace("private struct", "struct", 1)
row_config = method(add, "    func configure(_ cell: AddSourceBannerCell")
row_request = method(add, "    func updateButtonIcon(")
row_cell = add[add.index("private final class AddSourceBannerCell:"):]
assert "register(AddSourceBannerCell.self" in add
assert add.count("let cell = cell as! AddSourceBannerCell") == 2
assert "cell.represent(source)" in row_config and "cell.statusRequest.represents(ObjectIdentifier(source))" in row_config
assert row_config.index("cell.bannerView.button.isEnabled = false") < row_config.index("self.updateButtonIcon(")
assert "guard let token = cell.statusRequest.begin(for: representedID)" in row_request
assert "cell.statusTask?.cancel()" in row_request and "guard !Task.isCancelled" in row_request
assert row_request.index("await source.isAdded()") < row_request.index("cell.statusRequest.owns(token, for: representedID)") < row_request.index("cell.bannerView.button.setImage(")
assert "statusRequest.clear()" in row_cell and "statusTask?.cancel()" in row_cell
assert "resetStatus()" in method(row_cell, "    override func prepareForReuse(")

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

// INSERT SOURCE BUTTON
let sourceA = NSObject(), sourceB = NSObject()
let sourceAID = ObjectIdentifier(sourceA), sourceBID = ObjectIdentifier(sourceB)
var request = SourceButtonRequest<ObjectIdentifier>()
var published = [String]()
func appendIfCurrent(_ token: UUID, _ id: ObjectIdentifier, _ state: String) {
    if request.owns(token, for: id) { published.append(state) }
}
request.represent(sourceAID)
let oldA = request.begin(for: sourceAID)!
request.represent(sourceBID)
let newB = request.begin(for: sourceBID)!
appendIfCurrent(oldA, sourceAID, "STALE first source")
appendIfCurrent(newB, sourceBID, "B check")
precondition(published == ["B check"])
precondition(!request.represents(sourceAID) && request.begin(for: sourceAID) == nil)
let repeatedB = request.begin(for: sourceBID)!
appendIfCurrent(newB, sourceBID, "STALE previous request")
appendIfCurrent(repeatedB, sourceBID, "B plus")
request.clear()
appendIfCurrent(repeatedB, sourceBID, "STALE reuse")
precondition(request.begin(for: sourceBID) == nil)
request.represent(sourceAID)
let freshA = request.begin(for: sourceAID)!
appendIfCurrent(oldA, sourceAID, "STALE same source")
appendIfCurrent(freshA, sourceAID, "A plus")
precondition(published == ["B check", "B plus", "A plus"])
print("PASS: represented-source status ownership across old-row and old-generation completions, reuse and return.")
// INSERT RECOMMENDED BATCH
enum FeedError: Error { case offline, invalid }
let urlA = URL(string: "https://a.invalid")!, urlB = URL(string: "https://b.invalid")!
var results = RecommendedSourceResults<String>()
precondition((try? results.orderedResult(for: []).get()) == [])
results.record(.failure(FeedError.offline), for: urlB)
if case .failure(let error) = results.orderedResult(for: [urlA, urlB]) { precondition(error is FeedError) }
else { fatalError("Every failed request must not resolve to success([])") }
results.record(.success("A"), for: urlA)
precondition((try? results.orderedResult(for: [urlB, urlA]).get()) == ["A"])
results.record(.success("B"), for: urlB)
precondition((try? results.orderedResult(for: [urlB, urlA]).get()) == ["B", "A"])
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
struct Cursor<ID: Hashable> { // INSERT CURSOR
}
var cursor = Cursor<Int>()
let first = cursor.begin()!
precondition(cursor.isLoading && cursor.begin() == nil, "Repeated bottom trigger must not issue a second request")
precondition(cursor.accept(first, ids: Array(0..<48), hasMore: true) == Array(0..<48))
precondition(cursor.nextPage == 1 && cursor.hasMore && !cursor.isLoading)
let failed = cursor.begin()!
precondition(cursor.reject(failed) && cursor.nextPage == 1, "Failed append must retain the SQL offset")
let retry = cursor.begin()!
precondition(cursor.accept(failed, ids: [999], hasMore: false) == nil)
precondition(cursor.accept(retry, ids: [45, 46, 47, 48, 49, 49], hasMore: true) == [48, 49])
precondition(cursor.nextPage == 2)
let deleted = cursor.begin()!
precondition(cursor.accept(deleted, ids: [], hasMore: true) == [])
precondition(cursor.nextPage == 3 && cursor.hasMore, "An all-deleted page can advance without inserting cells")
let cancelled = cursor.begin()!
cursor.cancelRequest()
precondition(cursor.accept(cancelled, ids: [50], hasMore: false) == nil && cursor.nextPage == 3)
let tail = cursor.begin()!
precondition(cursor.accept(tail, ids: [50], hasMore: false) == [50])
precondition(!cursor.hasMore && cursor.begin() == nil)
let stale = first
cursor = Cursor<Int>()
let fresh = cursor.begin()!
precondition(cursor.accept(stale, ids: [4000], hasMore: true) == nil)
precondition(cursor.accept(fresh, ids: [0], hasMore: false) == [0], "Fresh filter clears dedup state")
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
print("PASS: real scroll cursor: duplicate triggers, interrupted append, failure/retry, empty deleted page, end, filter reset.")
print("PASS: actual source membership body, \(count) apps, \(reads) identifier reads; order, duplicate identities, stale inverse clearing, nil vs empty; actual category normalizer for missing/unknown/duplicate keys.")
'''
fixture = fixture.replace("// INSERT SOURCE BUTTON", row_source).replace("// INSERT RECOMMENDED BATCH", batch_source).replace("// INSERT INDEX", index).replace("// INSERT NORMALIZE", normalize).replace("// INSERT CURSOR", cursor).replace("// INSERT TEXT", normalizer)
with tempfile.TemporaryDirectory() as directory:
    file = pathlib.Path(directory) / "main.swift"
    file.write_text(fixture)
    subprocess.run([os.environ.get("SWIFT", "swift"), str(file)], check=True)

# macOS/Apple Combine: exercise production demand limits, result ordering and cancellation.
if os.uname().sysname == "Darwin":
    import sys
    subprocess.run([sys.executable, str(root / "nightly-browse-fix/test-add-source-batch.py")], check=True, timeout=130)
