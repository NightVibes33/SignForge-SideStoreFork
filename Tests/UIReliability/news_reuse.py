"""Exercise the actual app badge loader and News footer routing with controlled inputs."""
from pathlib import Path
import subprocess, tempfile

root = Path(__file__).resolve().parents[2]
read = lambda p: (root / p).read_text()
news = read("AltStore/News/NewsViewController.swift")
banner = read("AltStore/Components/AppBannerView.swift")
cell = read("AltStore/App Detail/Screenshots/AppScreenshotCollectionViewCell.swift")
picker = read("SideStore/Views/Settings/Advanced/BackupRestore/BackupAndRestoreView.swift")
worker = cell[cell.index("@MainActor\nfinal class ReusableArtworkRequest"):cell.index("// MARK: - End screenshot retry ownership")]
badge = banner[banner.index("    func configureSourceIcon(for"):banner.index("    func update()", banner.index("    func configureSourceIcon(for"))]
routing = news[news.index("    func updateVisibleFooters(for"):news.index("    // MARK: - End current News footer routing")]
assert ".sink { [weak self]" in news and "self?.update()" in news
assert "self.collectionView.reloadSections(IndexSet(integer: indexPath.section))" not in news
assert "footerView.represent(item.storeApp?.objectID)" in news and "self.represent(nil)" in news
assert "self.iconRequest.cancel()" in news and "footerView.iconRequest.start(" in news
assert "Task.detached(priority:" in picker and "SelectedImportFile.data(at: url)" in picker
assert "pendingImportURL = pickedImportURL" in picker and "guard !Task.isCancelled, pendingImportURL == url" in picker
assert "startAccessingSecurityScopedResource" not in picker

sizing = news[news.index("private final class NewsSizingCache"):news.index("// MARK: - End News size cache")]
assert "self.cachedCellSizes.size(for: id, inputs: inputs)" in news and "self.cachedCellSizes.store(size, for: id, inputs: inputs)" in news
harness = """
import Foundation
enum Color { case altPrimary, white, blue; var adjustedForDisplay: Self { self } }
struct Source { let effectiveIconURL: URL?; var effectiveTintColor: Color? = .blue }
final class ImageView {
    var image: Int?
    var isHidden = false
    var backgroundColor: Color?
}
@MainActor final class ImagePipeline {
    static let shared = ImagePipeline()
    struct Entry { let image: Int }
    var cache: [URL: Entry] = [:]
    var pending: [URL: CheckedContinuation<Int, Error>] = [:]
    var completed: [URL: Int] = [:]
    var started: [URL: Int] = [:]
    func image(for url: URL) async throws -> Int {
        started[url, default: 0] += 1
        defer { completed[url, default: 0] += 1 }
        return try await withCheckedThrowingContinuation { pending[url] = $0 }
    }
}
""" + worker + sizing + """
@MainActor final class BadgeHarness {
    let sourceIconImageView = ImageView()
    let sourceIconRequest = ReusableArtworkRequest()
    var representedSourceIconURL: URL?
""" + badge + """
}
typealias NSManagedObjectID = Int
final class AppBannerFooterView {
    var representedAppID: Int?
    var updates = 0
    init(_ id: Int?) { representedAppID = id }
}
final class UICollectionView {
    static let elementKindSectionFooter = "footer"
    var visible: [AnyObject] = []
    func visibleSupplementaryViews(ofKind kind: String) -> [AnyObject] {
        precondition(kind == Self.elementKindSectionFooter)
        return visible
    }
}
final class NewsHarness {
    let collectionView = UICollectionView()
""" + routing + """
}
@main struct Runner {
    @MainActor static func eventually(_ completed: () -> Bool) async {
        for _ in 0..<2000 {
            if completed() { return }
            await Task.yield()
        }
        fatalError("controlled operation did not complete")
    }
    @MainActor static func main() async {
        let pipeline = ImagePipeline.shared
        let badge = BadgeHarness()
        let a = URL(fileURLWithPath: "/old")
        let b = URL(fileURLWithPath: "/cached")
        let c = URL(fileURLWithPath: "/new")
        badge.configureSourceIcon(for: Source(effectiveIconURL: a))
        await eventually { pipeline.pending[a] != nil }
        badge.configureSourceIcon(for: Source(effectiveIconURL: a))
        pipeline.cache[b] = .init(image: 22)
        badge.configureSourceIcon(for: Source(effectiveIconURL: b))
        precondition(badge.sourceIconImageView.image == 22)
        pipeline.pending.removeValue(forKey: a)!.resume(returning: 11)
        await eventually { pipeline.completed[a] == 1 }
        for _ in 0..<8 { await Task.yield() }
        precondition(pipeline.started[a] == 1 && badge.sourceIconImageView.image == 22)

        badge.configureSourceIcon(for: Source(effectiveIconURL: c))
        await eventually { pipeline.pending[c] != nil }
        badge.configureSourceIcon(for: Source(effectiveIconURL: nil))
        pipeline.pending.removeValue(forKey: c)!.resume(returning: 33)
        await eventually { pipeline.completed[c] == 1 }
        for _ in 0..<8 { await Task.yield() }
        precondition(badge.sourceIconImageView.image == nil && !badge.sourceIconImageView.isHidden)
        badge.configureSourceIcon(for: nil)
        precondition(badge.sourceIconImageView.isHidden)

        badge.configureSourceIcon(for: Source(effectiveIconURL: c))
        await eventually { pipeline.pending[c] != nil }
        pipeline.pending.removeValue(forKey: c)!.resume(throwing: CocoaError(.fileReadUnknown))
        await eventually { badge.representedSourceIconURL == nil }
        badge.configureSourceIcon(for: Source(effectiveIconURL: c))
        await eventually { pipeline.pending[c] != nil }
        pipeline.pending.removeValue(forKey: c)!.resume(returning: 44)
        await eventually { badge.sourceIconImageView.image == 44 }

        let heights = NewsSizingCache<NSString>()
        let item = "story" as NSString
        func inputs(_ caption: String = "Short", _ image: Bool = false, _ width: CGFloat = 320,
                    _ scale: String = "M") -> NewsSizingCache<NSString>.Inputs {
            .init(title: "Title", caption: caption, hasImage: image, width: width,
                  left: 8, right: 8, textCategory: scale)
        }
        heights.store(CGSize(width: 320, height: 50), for: item, inputs: inputs())
        precondition(heights.size(for: item, inputs: inputs())?.height == 50)
        for changed in [inputs("Much longer"), inputs("Short", true), inputs("Short", false, 640), inputs("Short", false, 320, "XL")] {
            precondition(heights.size(for: item, inputs: changed) == nil)
        }
        heights.removeAll()
        precondition(heights.size(for: item, inputs: inputs()) == nil)
        let news = NewsHarness()
        let first = AppBannerFooterView(7), second = AppBannerFooterView(7), unrelated = AppBannerFooterView(8)
        news.collectionView.visible = [unrelated, NSObject(), second, first]
        news.updateVisibleFooters(for: 7) { $0.updates += 1 }
        precondition(first.updates == 1 && second.updates == 1 && unrelated.updates == 0)
        first.representedAppID = 9
        news.collectionView.visible = [unrelated, first]
        news.updateVisibleFooters(for: 7) { _ in fatalError("delivered to deleted or reused News footer") }
        print("PASS: delayed icon vs cache/no URL, unchanged request coalescing, failure and retry, duplicate/reused/deleted News footers")
    }
}
"""
with tempfile.TemporaryDirectory() as d:
    swift = Path(d) / "NewsReuse.swift"
    executable = Path(d) / "suite"
    swift.write_text(harness)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(swift), "-o", str(executable)], check=True, timeout=45)
    subprocess.run([str(executable)], check=True, timeout=30)
