#!/usr/bin/env python3
"""Runs production scheduling and URL-export logic against synthetic inputs.

No network, Apple account, or user database. Requires Swift >=5.7.
The substitutions represent only the managed-object and SwiftUI UI boundaries.
"""
from pathlib import Path
from textwrap import dedent
import subprocess, sys

base = Path(__file__).resolve().parents[1]
manager = (base / "AltStore/Managing Apps/AppManager.swift").read_text()
view = (base / "SideStore/Views/Settings/Advanced/BackupRestore/BackupAndRestoreView.swift").read_text()

def region(source, start, end):
    begin = source.index(start)
    finish = source.index(end, begin + len(start))
    return dedent(source[begin:finish])

scheduler = region(manager, "            await withTaskGroup(of: (NSManagedObjectID, Result<NSManagedObjectID, Error>).self) { group in",
                   "            await managedObjectContext.perform {").replace("NSManagedObjectID", "Int")
rules = region(view, "                var unique = Set<String>()", "            }\n            guard !Task.isCancelled")
rules = rules.replace("for source in try context.fetch(request) {\n    let url = source.sourceURL", "for url in fixture {")
if "source.sourceURL" in rules or "context." in rules:
    raise RuntimeError("Unexpected production export loop; update test input adapter")
line = next(x.strip() for x in view.splitlines() if "self.text = urls.joined" in x)
assert "document = SourceURLDocument(urls: urls.filter { selected.contains($0) })" in view
save_start = manager.index("                do {\n                    if managedObjectContext.hasChanges {",
                           manager.index("            await managedObjectContext.perform {", manager.index("            await withTaskGroup(")))
save_end = manager.index("                if !errors.isEmpty {", save_start)
save_body = dedent(manager[save_start:save_end])
if "try managedObjectContext.save()" not in save_body or "managedObjectContext.rollback()" not in save_body:
    raise RuntimeError("Source refresh save/recovery boundary changed; update fixture adapter")
assert manager.index("NotificationCenter.default.post(name: AppManager.didFetchSourceNotification", save_end) > save_end
source = (base / "AltStore/Core/Model/Source.swift").read_text()
row = (base / "AltStore/Sources/SourcesViewController.swift").read_text()
assert "source.apps.filter" not in row and "source.lastUpdatedDate" not in row
# The shared local summary reader serves both displayed rows and the sort
# snapshot. Count errors remain unknown (nil), never a fabricated zero.
summary = region(row, "    nonisolated static func readSourceSummary(", "    func loadSummary(")
assert "StoreApp.visibleAppsPredicate" in summary and "let count = try? context.count(for: request)" in summary
assert "context.performAndWait" in summary and "defer { context.reset() }" in summary
assert "record.mostRecentCatalogDate(unlessCancelled: cancelled)" in summary
assert "SourceListSummary(visibleCount: count, updatedDate: updated)" in summary
assert "container.newBackgroundContext()" in row
assert 'summary.visibleCount.map(String.init) ?? "—"' in row
dates = region(source, "    internal func mostRecentCatalogDate(", "\n}\n\npublic extension Source")


storage = (base / "SideStore/Views/Settings/TechyThings/StorageExplorer/StorageExplorerViewModel.swift").read_text()
sort = region(storage, "        result.sort {", "\n        return result")
assert "nonisolated static func calculateDirectorySize" in storage
assert "await Self.calculateDirectorySize" not in storage
harness = r'''
import Foundation
actor Counter {
    var active = 0
    var peak = 0
    let total: Int
    let limit: Int
    var started = 0
    var waiters = [CheckedContinuation<Void, Never>]()
    init(total: Int, limit: Int) { self.total = total; self.limit = limit }
    func begin() async {
        started += 1
        active += 1
        peak = max(active, peak)
        precondition(active <= limit, "Too many concurrent requests")
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            if started == total {
                // All requests have started; finish the outstanding tail.
                let remaining = waiters
                waiters.removeAll()
                for waiter in remaining { waiter.resume() }
            } else if active == limit {
                // Release exactly one and refill its slot on the next group result.
                // Unlike a first-wave barrier, every refill must honor the limit.
                waiters.removeFirst().resume()
            }
        }
    }
    func end() { active -= 1 }
}
func schedule(_ count: Int) async {
    let meter = Counter(total: count, limit: min(count, 4)), sourceData = Array(0..<count)
    var taskResults = [(Int, Result<Int, Error>)]()
    @Sendable func fetchOne(_ data: Int) async -> (Int, Result<Int, Error>) {
        await meter.begin()
        await meter.end()
        return data % 7 == 0 ? (data, .failure(CocoaError(.fileReadUnknown))) : (data, .success(data))
    }
__SCHEDULER__
    let peak = await meter.peak, active = await meter.active
    precondition(peak == min(count, 4) && active == 0)
    precondition(taskResults.count == count && Set(taskResults.map { $0.0 }) == Set(sourceData))
    precondition(taskResults.filter { (try? $0.1.get()) == nil }.count == sourceData.filter { $0 % 7 == 0 }.count)
}
enum SaveFixtureError: Error { case failed }
struct SaveFixtureResultError: Error {
    let underlying: Error
    init(_ error: Error) { underlying = error }
}
final class SaveFixtureContext {
    let hasChanges: Bool
    let fails: Bool
    var saves = 0
    var rollbacks = 0
    init(hasChanges: Bool, fails: Bool) {
        self.hasChanges = hasChanges
        self.fails = fails
    }
    func save() throws {
        saves += 1
        if fails { throw SaveFixtureError.failed }
    }
    func rollback() { rollbacks += 1 }
}
func verifySave(hasChanges: Bool, fails: Bool) {
    let managedObjectContext = SaveFixtureContext(hasChanges: hasChanges, fails: fails)
    var results = [Bool]()
    var reachedCompletion = false
    func completionHandler(_ result: Result<Void, SaveFixtureResultError>) {
        switch result {
        case .success: results.append(true)
        case .failure(let error):
            precondition(error.underlying is SaveFixtureError)
            results.append(false)
        }
    }
    func transaction() {
__SAVE_BODY__
        reachedCompletion = true
        completionHandler(.success(()))
    }
    transaction()
    let failed = hasChanges && fails
    precondition(results == [!failed])
    precondition(reachedCompletion == !failed, "Failed write reached success/notification path")
    precondition(managedObjectContext.saves == (hasChanges ? 1 : 0))
    precondition(managedObjectContext.rollbacks == (failed ? 1 : 0))
}
for hasChanges in [false, true] {
    for fails in [false, true] { verifySave(hasChanges: hasChanges, fails: fails) }
}
func sourceURLs(_ fixture: [URL]) -> ([String], Int) {
__RULES__
}
struct PlainDocument {
    let text: String
    init(_ urls: [String]) {
        __TEXT__
    }
}
enum SortOption { case name, date, size, type }
struct Entry {
    let url: URL
    var name: String { url.lastPathComponent }
    let isDirectory: Bool, size: Int
    let modificationDate = Date(timeIntervalSince1970: 0)
}
func sortEntries(_ items: [Entry], _ sortOption: SortOption, _ sortAscending: Bool, _ groupFoldersFirst: Bool) -> [String] {
    var result = items
__SORT__
    return result.map { $0.name }
}
let rows = ["z.txt", "a.txt", "m.txt"].map { Entry(url: URL(fileURLWithPath: "/"+$0), isDirectory: false, size: 42) }
for mode in [SortOption.name, .date, .size, .type] {
    precondition(sortEntries(rows, mode, false, true) == ["z.txt", "m.txt", "a.txt"])
    precondition(sortEntries(Array(rows.reversed()), mode, true, true) == ["a.txt", "m.txt", "z.txt"])
}
let fixture = [
    "https://example.com/zeta.json", "https://example.com/alpha.json",
    "https://example.com/zeta.json", "https://example.com/a?key=demo",
    "https://a:b@example.com/b", "https://example.com/c#demo",
    "file:///tmp/source", "ftp://example.com/not-supported",
    "http://example.org/plain"
].map { URL(string: $0)! }
let (list, omitted) = sourceURLs(fixture)
precondition(list == ["https://example.com/zeta.json", "https://example.com/alpha.json", "http://example.org/plain"])
precondition(omitted == 5)
let chosen = Set(list.suffix(2)), doc = PlainDocument(list.filter { chosen.contains($0) })
precondition(Array(doc.text.utf8) == Array("https://example.com/alpha.json\nhttp://example.org/plain\n".utf8))
struct Version { let date: Date }
struct StoreApp { let latestAvailableVersion: Version? }
struct NewsItem { let date: Date }
struct Catalog {
    let _apps: [Any], _newsItems: [Any]
__DATES__
}
let one = Date(timeIntervalSince1970: 1), two = Date(timeIntervalSince1970: 2), three = Date(timeIntervalSince1970: 3)
let apps = [StoreApp(latestAvailableVersion: Version(date: two)), StoreApp(latestAvailableVersion: nil)]
precondition(Catalog(_apps: apps, _newsItems: [NewsItem(date: three)]).mostRecentCatalogDate(unlessCancelled: {false}) == three)
precondition(Catalog(_apps: apps, _newsItems: [NewsItem(date: one)]).mostRecentCatalogDate(unlessCancelled: {false}) == two)
precondition(Catalog(_apps: [], _newsItems: []).mostRecentCatalogDate(unlessCancelled: {false}) == nil)
precondition(Catalog(_apps: apps, _newsItems: []).mostRecentCatalogDate(unlessCancelled: {true}) == nil)
for count in [0, 1, 2, 4, 5, 120] { await schedule(count) }
print("Passed: six source-count scenarios, mixed failures, rolling scheduling ceiling, all four save/error cases, URL omissions, order, deduplication, selected-only UTF-8 lines.")
'''
script = harness.replace("__SAVE_BODY__", save_body).replace("__SCHEDULER__", scheduler).replace("__RULES__", rules).replace("__TEXT__", line).replace("__DATES__", dates).replace("__SORT__", sort)
if sys.argv[1:] == ["--generate"]:
    print(script)
else:
    subprocess.run(["swift", "-"], input=script, text=True, check=True, timeout=120)
