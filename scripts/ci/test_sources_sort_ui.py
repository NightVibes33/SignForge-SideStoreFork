"""Validate production Sources UI sorting wiring without network or a simulator."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
vc = root / "AltStore/Sources/SourcesViewController.swift"
code = vc.read_text()
original_menu = code.split("func installSortMenu()", 1)[1].split("var usesCatalogSortSummary", 1)[0]
snapshot = code.split("func applySourceSnapshot(", 1)[1].split("@objc func sourceAddedDatesChanged", 1)[0]
summary = code.split("nonisolated static func readSourceSummary(", 1)[1].split("@IBSegueAction", 1)[0]
delegate = code.split("extension SourcesViewController: NSFetchedResultsControllerDelegate", 1)[1]

# The original database ordering/grouping remains the source of Default.
assert "NSSortDescriptor(keyPath: \\Source.name, ascending: true)" in code
assert "NSSortDescriptor(keyPath: \\Source.identifier, ascending: true)" in code
assert "sectionNameKeyPath: nil" in code
assert "UICollectionViewDiffableDataSource<Int, NSManagedObjectID>" in code
assert "NSDiffableDataSourceSnapshot<Int, NSManagedObjectID>" in snapshot
assert "SourceSortSnapshot.sorted(values, by: self.sortOption)" in snapshot
assert "self.dataSource.apply(snapshot, animatingDifferences: false)" in snapshot
assert "snapshot.reconfigureItems(Array(updates))" in snapshot
assert "guard !self.snapshotInFlight" in snapshot
assert "self.pendingReconfigureIDs.formUnion(ids)" in snapshot
assert "SourceAddedDates.snapshot()" in snapshot
assert "self.summaryCache[source.objectID]" in snapshot
assert "performFetch" not in snapshot and "AppManager" not in snapshot and "reloadData(" not in snapshot

# Real menu, stored checkmark, and existing storyboard Add action retained.
assert 'button.accessibilityIdentifier = "SourcesSortMenu"' in original_menu
assert "self.navigationItem.leftBarButtonItems = existing + [button]" in original_menu
assert "SourceSortOption.allCases.map" in original_menu
assert "self.sortOption == option ? .on : .off" in original_menu
assert "SourceSortOption.current = option" in original_menu
assert "self.sortButton?.accessibilityValue = self.sortOption.title" in original_menu
assert "self.applySourceSnapshot()" in original_menu
assert "AppManager" not in original_menu and "performFetch" not in original_menu and "reloadData(" not in original_menu
assert 'systemItem="add"' in (root / "AltStore/Sources/Sources.storyboard").read_text()
assert 'identifier="addSource"' in (root / "AltStore/Sources/Sources.storyboard").read_text()
assert 'navigationItem.leftBarButtonItem?.isIndicatingActivity' in code

# Same count/date semantics as row summary, off-main, coalesced and cancellable.
assert "StoreApp.visibleAppsPredicate" in summary
assert "context.count(for: request)" in summary
assert "record.mostRecentCatalogDate(unlessCancelled: cancelled)" in summary
assert "defer { context.reset() }" in summary
assert "queue.maxConcurrentOperationCount = 1" in code
assert "container.newBackgroundContext()" in summary
assert "self.catalogSummaryGeneration == generation" in summary
assert "self.catalogSummaryNeedsRefresh" in summary
assert "for id in ids" in summary
assert "self.summaryCache[id] = result[id]" in summary
assert "if self.usesCatalogSortSummary { self.applySourceSnapshot() }" in summary

# Source selection, removal, error, and image callbacks use real identity.
assert "self.dataSource.itemIdentifier(for: indexPath)" in code
assert "guard let source = self.source(at: indexPath)" in code
assert "self.representedSourceIDs[key] == sourceID" in code
assert "self.visibleIconRequests.owns(token, for: key)" in code
assert "self.prefetchedSourceIDs.removeValue(forKey: path)" in code
assert "ImagePipeline.shared.cache[url]" in code
assert "self.dataSource.controller(" not in delegate
assert "self.applySourceSnapshot(reconfiguring: changed)" in delegate
assert "AppManager.shared.remove(source, presentingViewController: self)" in code
assert "self?.removeSource(with: sourceID)" in code
assert "self.fetchedResultsController.fetchedObjects?.first(where: { $0.objectID == sourceID })" in code
assert "self.remove(source)" not in code
assert "self.present(error)" in code
assert "source.identifier != Source.altStoreIdentifier" in code
assert "SourceAddedDates.changedNotification" in code
assert "AppManager.didFetchSourceNotification" in code

subprocess.run(["swiftc", "-frontend", "-parse", str(vc)], check=True, timeout=90)
print("PASS: native Sources sort menu, exact FRC Default, identity-based updates, persisted checkmarks, local bounded summaries, no reload/network on sort, and preserved add/remove/error/artwork routes.")
