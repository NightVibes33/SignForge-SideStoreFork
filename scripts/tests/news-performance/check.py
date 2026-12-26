#!/usr/bin/env python3
"""News hot-path source regression and an algorithmic workload model.

No UIKit timing, Core Data benchmark or iPhone performance claim.
Run at repository root: python3 scripts/tests/news-performance/check.py
"""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[3]
news = (ROOT / "AltStore/News/NewsViewController.swift").read_text()
base = (ROOT / "AltStore/Core/DataSources/FetchedResultsDataSource.swift").read_text()
cell = (ROOT / "AltStore/News/NewsCollectionViewCell.swift").read_text()

def block(start, stop):
    return news.split(start, 1)[1].split(stop, 1)[0]

# The generic accessor still reduces all sections; News must use its own
# section-local path in the flow-layout and validity callbacks.
assert "refreshItemCount()" in base.split("public override func contentView(_ contentView: ViewType, numberOfItemsInSection section: Int)", 1)[1].split("public override func item(", 1)[0]
counts = block("private final class NewsFeedDataSource:", "private struct NewsLayoutKey")
assert "sections[section].numberOfObjects" in counts
assert "sections[indexPath.section].numberOfObjects" in counts
assert "sections.indices.contains(section)" in counts
assert "super.contentView(contentView, numberOfItemsInSection: section)" in counts
assert "super.isValidIndexPath(indexPath)" in counts
assert "reduce(" not in counts and "refreshItemCount()" not in counts
assert "let dataSource = NewsFeedDataSource(fetchedResultsController:" in news

# UIKit's vertical inset callbacks should not force a complete flow relayout.
inset = block("override func scrollViewDidChangeAdjustedContentInset", "override func viewDidLayoutSubviews")
assert ".left" in inset and ".right" in inset
assert ".top" not in inset and ".bottom" not in inset
assert "invalidateLayout()" not in inset
assert "adjustedHorizontalInsets != horizontal" in inset

# Geometry-dependent invalidation remains, but a stale visible cell doesn't
# erase the entire size cache or recursively relayout the whole feed.
layout = block("override func viewDidLayoutSubviews()", "override func viewWillTransition")
assert "geometry != self.appliedLayoutGeometry" in layout
assert "invalidateLayout()" in layout and "cachedCellSizes.removeAll" not in layout
heal = block("func reconcileCellMargins()", "func refreshHorizontalMargins()")
assert "invalidateLayout()" not in heal and "layoutIfNeeded()" not in heal

# Keep the actual UIKit nib-based sizing while avoiding the live-cell work.
sizing = block("sizeForItemAt indexPath: IndexPath", "referenceSizeForFooterInSection")
assert "cellConfigurationHandler(" not in sizing
assert "isIndicatingActivity" not in sizing and "configureTheme(" not in sizing
assert "systemLayoutSizeFitting" in sizing
assert "prototypeWidthConstraint.constant" in sizing
assert "NSLayoutConstraint.activate" not in sizing
assert "item.title" in sizing and "item.caption" in sizing and "item.imageURL" in sizing
assert "titleLabel.font" in cell and "updateTitleFont()" in sizing

# Original downloads and image ownership are unchanged; preview-only decode
# requests are bounded and use the established shared Nuke pipeline.
assert "request.thumbnail = .init(maxPixelSize: maximumStoryPixels)" in news
assert "request.thumbnail = .init(maxPixelSize: 256)" in news
assert "prefetchItemCache.countLimit = 16" in news
assert "ImagePipeline.shared.image(for: request)" in news
assert "ImagePipeline.shared.image(for: iconRequest)" in news

# Illustrative count of section reads, NOT a native benchmark. If UIKit queries
# every section twice (e.g. normal count then footer size), the generic count
# path performs one full traversal per query. The new path needs one read.
for n in (0, 120, 1200, 14400):
    old_reads = 2 * n * (n + 1)
    new_reads = 2 * n
    if n:
        assert old_reads // new_reads == n + 1
    print(f"{n:>5} article sections: modeled reads {old_reads:>11,} -> {new_reads:>6,}")
print("PASS: News per-section counts, vertical-inset gate, sizing and artwork source checks.")
