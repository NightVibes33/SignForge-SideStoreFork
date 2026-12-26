"""Regression for the owned My Apps heading and offset policy.

The Foundation harness executes the production scroll/header geometry helper.
UIKit rendering, title accessibility and theme changes require the UI smoke
test and the affected physical iPhone.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
source = (root / "AltStore/My Apps/MyAppsViewController.swift").read_text()

# The heading no longer consults private navigation view class names, injects
# subviews into Apple's large title, or depends on its label being visible.
for absent in ("NSStringFromClass", "largeTitleView", "statusDotView", "findView(in:"):
    assert absent not in source, absent
assert "private final class MyAppsHeadingContentView: UIView" in source
assert "private final class MyAppsHeadingHeaderView: UICollectionReusableView" in source
assert 'headingLabel.text = NSLocalizedString("My Apps", comment: "")' in source
assert '"myapps.heading.large"' in source and '"myapps.heading.inline"' in source
assert "headingLabel.accessibilityTraits.insert(.header)" in source
assert "statusDot.backgroundColor = connectionReady ? .systemGreen : .systemRed" in source
assert "self.navigationItem.largeTitleDisplayMode = .never" in source
assert "self.navigationItem.titleView = self.inlineHeading" in source
assert "self.inlineHeading.accessibilityElementsHidden = !showInline" in source
assert 'withReuseIdentifier: "MyAppsOwnedHeading"' in source
assert "case .noUpdates where kind == UICollectionView.elementKindSectionHeader:" in source
assert "case .noUpdates: return CGSize(width: collectionView.bounds.width, height: self.desiredHeadingHeight)" in source
assert "dynamicDataSource.numberOfSectionsHandler = { 1 }" in source
assert "dynamicDataSource.numberOfItemsHandler = { _ in self.updatesDataSource.itemCount == 0 ? 1 : 0 }" in source
assert "guard !isSidebarLayout else { return 0 }" in source
assert "ThemeRGB.contrast(palette[.text], palette[.background]) >= 4.5" in source

refresh = source[source.index("    private func refreshMyAppsHeading()"):source.index("    @IBAction func unwindToMyAppsViewController")]
assert not any(word in refresh for word in ("reloadData(", "performFetch(", "fetchSources(", "invalidateLayout("))
scroll = source[source.index("    override func scrollViewDidScroll("):source.index("    override func viewDidLayoutSubviews()")]
assert "self.refreshHeadingVisibility()" in scroll
assert "super.scrollViewDidScroll" not in scroll and "invalidateLayout(" not in scroll
geometry = source[source.index("private enum MyAppsHeadingGeometry"):source.index("// MARK: - End owned My Apps heading geometry")]

harness = "import Foundation\n" + geometry + """
private let policy = MyAppsHeadingGeometry.self
precondition(!policy.showsInline(relativeOffset: 0, headerHeight: 60))
precondition(!policy.showsInline(relativeOffset: 30, headerHeight: 60))
precondition(policy.showsInline(relativeOffset: 60, headerHeight: 60))
precondition(policy.showsInline(relativeOffset: 0, headerHeight: 0))
precondition(policy.adjustedRelativeOffset(0, oldHeight: 60, newHeight: 0) == 0)
precondition(policy.adjustedRelativeOffset(0, oldHeight: 0, newHeight: 60) == 0)
precondition(policy.adjustedRelativeOffset(90, oldHeight: 60, newHeight: 0) == 30)
precondition(policy.adjustedRelativeOffset(30, oldHeight: 0, newHeight: 60) == 90)
precondition(policy.adjustedRelativeOffset(30, oldHeight: 60, newHeight: 0) == 0)
precondition(policy.adjustedRelativeOffset(30, oldHeight: 60, newHeight: 80) == 40)
precondition(policy.adjustedRelativeOffset(-10, oldHeight: 60, newHeight: 80) == -10)
precondition(policy.adjustedRelativeOffset(90, oldHeight: 60, newHeight: 80) == 110)
print("PASS: 12 owned-heading scroll/offset geometry scenarios.")
"""
print("PASS: public title ownership and no data reload in heading/theme/scroll path.")
if shutil.which("swiftc"):
    with tempfile.TemporaryDirectory() as directory:
        swift = Path(directory) / "MyAppsHeadingGeometry.swift"
        executable = Path(directory) / "MyAppsHeadingGeometry"
        swift.write_text(harness)
        subprocess.run(["swiftc", str(swift), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)
else:
    print("SKIP Swift geometry harness: swiftc unavailable.")
