"""News border rendering, reuse and refresh-routing regression.

Extract the actual cell palette/outline methods into a Foundation harness.
This exercises production decisions with simple stand-ins, not real UIKit pixels.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
cell = (root / "AltStore/News/NewsCollectionViewCell.swift").read_text()
news = (root / "AltStore/News/NewsViewController.swift").read_text()
source = (root / "AltStore/Sources/SourceDetailContentViewController.swift").read_text()

render = cell[cell.index("    func configureTheme("):cell.index("    func updateTitleFont()")]
assert "configuration.isClassicAppearance" in render
assert "let showBorder = !configuration.isClassicAppearance && configuration.showsNewsColorBorders" in render
assert "borderWidth = showBorder ? 1 : 0" in render
assert "borderColor = showBorder ? articleTint.cgColor : nil" in render
assert "self.imageView" not in render and "imageView.image" not in render
assert "prepareForReuse()" in render and "articleTint = nil" in render
assert "cell.configureTheme(articleTint: newsItem.tintColor)" in news
assert "cell.configureTheme(articleTint: newsItem.tintColor)" in source
assert "ThemeManager.themeDidChangeNotification" in news
assert "ThemeManager.themeDidChangeNotification" in source
assert "for case let cell as NewsCollectionViewCell in collectionView.visibleCells { cell.refreshTheme() }" in news
assert "for case let cell as NewsCollectionViewCell in collectionView.visibleCells { cell.refreshTheme() }" in source

news_refresh_start = news.index("    @objc private func refreshTheme()")
news_refresh = news[news_refresh_start:news.index("override func viewWillLayoutSubviews", news_refresh_start)]
source_refresh_start = source.index("    @objc func refreshVisibleArticleColors")
source_refresh = source[source_refresh_start:source.index("    func makeLayout", source_refresh_start)]
for snippet in (news_refresh, source_refresh):
    assert not any(token in snippet for token in ("reloadData(", "reloadItems(", "fetchSources(", "invalidateLayout(", "ImagePipeline"))

harness = """
import Foundation

enum UIColor: Equatable { case red, blue, white, themeCard, themeText, themeSecondaryText
    var cgColor: UIColor { self }
}
final class FakeLayer { var borderWidth: CGFloat = 0; var borderColor: UIColor? }
final class FakeView { var backgroundColor: UIColor?; let layer = FakeLayer() }
final class FakeLabel { var textColor: UIColor?; var alpha: CGFloat = 1 }
class ReusableCell { func prepareForReuse() {} }
struct Appearance { var isClassicAppearance = false; var showsNewsColorBorders = true }
final class ThemeManager {
    static let shared = ThemeManager()
    var configuration = Appearance()
}
final class NewsCell: ReusableCell {
    private var articleTint: UIColor?
    let contentBackgroundView = FakeView()
    let titleLabel = FakeLabel()
    let captionLabel = FakeLabel()
""" + render + """
}
let theme = ThemeManager.shared
let cell = NewsCell()
let layer = cell.contentBackgroundView.layer
cell.configureTheme(articleTint: .red)
precondition(layer.borderWidth == 1 && layer.borderColor == .red)
precondition(cell.contentBackgroundView.backgroundColor == .themeCard)
precondition(cell.titleLabel.textColor == .themeText && cell.captionLabel.textColor == .themeSecondaryText)
theme.configuration.showsNewsColorBorders = false
cell.refreshTheme()
precondition(layer.borderWidth == 0 && layer.borderColor == nil)
precondition(cell.contentBackgroundView.backgroundColor == .themeCard)
precondition(cell.titleLabel.textColor == .themeText && cell.captionLabel.textColor == .themeSecondaryText && cell.captionLabel.alpha == 1)
cell.configureTheme(articleTint: .blue)
precondition(layer.borderWidth == 0 && layer.borderColor == nil)
theme.configuration.showsNewsColorBorders = true
cell.refreshTheme()
precondition(layer.borderWidth == 1 && layer.borderColor == .blue)
cell.prepareForReuse()
precondition(layer.borderWidth == 0 && layer.borderColor == nil)
cell.refreshTheme()
precondition(layer.borderWidth == 0 && layer.borderColor == nil)
cell.configureTheme(articleTint: .red)
precondition(layer.borderWidth == 1 && layer.borderColor == .red)
theme.configuration.isClassicAppearance = true
cell.refreshTheme()
precondition(layer.borderWidth == 0 && layer.borderColor == nil)
precondition(cell.contentBackgroundView.backgroundColor == .red)
precondition(cell.titleLabel.textColor == .white && cell.captionLabel.textColor == .white && cell.captionLabel.alpha == 0.75)
theme.configuration.showsNewsColorBorders = false
cell.refreshTheme()
precondition(layer.borderWidth == 0 && layer.borderColor == nil)
precondition(cell.contentBackgroundView.backgroundColor == .red && cell.captionLabel.alpha == 0.75)
print("PASS: actual News render methods: visible toggle, source tint reuse, classic preservation.")
"""

print("PASS: News/source detail route checks; no artwork reload or layout invalidation.")
if shutil.which("swiftc"):
    with tempfile.TemporaryDirectory() as directory:
        source_file = Path(directory) / "NewsBorder.swift"
        executable = Path(directory) / "news-border"
        source_file.write_text(harness)
        subprocess.run(["swiftc", str(source_file), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)
else:
    print("SKIP: swiftc unavailable; source checks only.")
