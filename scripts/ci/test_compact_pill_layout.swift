import Foundation

@main
struct CompactPillLayoutRegression {
    static func main() throws {
        // Normal fully collapsed capsule and an expanded measured title width.
        let initial = CompactPillLayout(size: CGSize(width: 79, height: 38),
                                        trackHeight: 2, preferredTrackHeight: 2)
        precondition(initial.width == 79 && initial.cornerRadius == 19)
        precondition(initial.trackHeight * initial.progressScale == 38)
        let wider = CompactPillLayout(size: CGSize(width: 115, height: 38),
                                      trackHeight: initial.trackHeight, preferredTrackHeight: 2)
        precondition(wider.cornerRadius == initial.cornerRadius)
        precondition(wider.trackHeight * wider.progressScale == 38)

        // The UIKit custom view may temporarily have zero bounds before its
        // bar item enters/leaves the scroll animator, or a zero progress track.
        let hidden = CompactPillLayout(size: .zero, trackHeight: 0, preferredTrackHeight: 0)
        precondition(hidden.width == 0 && hidden.cornerRadius == 0)
        precondition(hidden.trackHeight == 1 && hidden.progressScale == 1)
        let restored = CompactPillLayout(size: CGSize(width: 79, height: 38),
                                         trackHeight: hidden.trackHeight, preferredTrackHeight: 2)
        precondition(restored.cornerRadius == initial.cornerRadius)
        precondition(restored.trackHeight * restored.progressScale == 38)

        // A compact/landscape bar can enforce a lower height or narrower width.
        let compressed = CompactPillLayout(size: CGSize(width: 28, height: 32),
                                           trackHeight: 0, preferredTrackHeight: 2)
        precondition(compressed.width == 28 && compressed.cornerRadius == 14)
        precondition(compressed.trackHeight * compressed.progressScale == 32)
        let invalid = CompactPillLayout(size: CGSize(width: CGFloat.nan, height: -1),
                                        trackHeight: .infinity, preferredTrackHeight: .nan)
        precondition(invalid.width == 0 && invalid.cornerRadius == 0)
        precondition(invalid.trackHeight == 1 && invalid.progressScale == 1)

        // Check the actual UIKit wiring, including every currently reachable app
        // page. This complements (does not replace) a real simulator screenshot.
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let pill = try source("AltStore/Components/PillButton.swift")
        let detail = try source("AltStore/App Detail/AppViewController.swift")
        let header = try source("AltStore/Components/HeaderContentViewController.swift")
        for token in [
            "config.cornerStyle = .capsule", "config.background = .clear()",
            "config.background.backgroundColor = fillColor",
            "self.backgroundColor = self.usesCompactNavigationAppearance ? .clear : fillColor",
            "item.hidesSharedBackground = true", "item.sharesBackground = false",
            "self.layer.masksToBounds = true", "self.layer.cornerRadius = layout.cornerRadius",
            "self.progressView.transform = CGAffineTransform(scaleX: 1, y: layout.progressScale)",
            "self.heightAnchor.constraint(equalToConstant: self.compactNavigationHeight)",
            "self.progressView.observedProgress = self.progress"
        ] {
            precondition(pill.contains(token), "Missing actual pill wiring: \(token)")
        }
        for token in [
            "self.navigationBarDownloadItem = self.navigationBarDownloadButton.makeNavigationBarItem()",
            "var items = [self.navigationBarDownloadItem!]",
            "allSatisfy({ $0.0 === $0.1 })",
            "setContentHuggingPriority(.defaultHigh, for: .horizontal)",
            "widthAnchor.constraint(equalToConstant: targetWidth)",
            "range.isFinite && range > 0 ? min(max(difference / range, 0), 1) : 1",
            "self.navigationBarDownloadButton.progress = self.bannerView.button.progress",
            "self.navigationBarDownloadButton.countdownDate = self.bannerView.button.countdownDate",
            "self.navigationBarDownloadButton.isEnabled = self.bannerView.button.isEnabled",
            "self.navigationBarDownloadButton.accessibilityLabel = self.bannerView.button.accessibilityLabel",
            "items.append(self.navigationFavoriteItem)"
        ] {
            precondition(detail.contains(token), "Missing actual compact navigation wiring: \(token)")
        }
        precondition(!detail.contains("UIBarButtonItem(customView: self.navigationBarDownloadButton)"))
        precondition(header.contains("self.navigationBarButton.makeNavigationBarItem()"))
        precondition(header.contains("self.navigationBarButton.makeNavigationBarItem(customView: buttonContainerView)"))

        let routes = [
            "AltStore/Browse/BrowseViewController.swift",
            "AltStore/Browse/FeaturedViewController.swift",
            "AltStore/Sources/SourceDetailContentViewController.swift",
            "AltStore/Sources/SourcesViewController.swift",
            "AltStore/News/NewsViewController.swift",
            "AltStore/My Apps/MyAppsViewController.swift",
            "SideStore/Views/Favorites/FavoritesViewController.swift"
        ]
        for route in routes {
            let code = try source(route)
            precondition(code.contains("AppViewController.makeAppViewController"), "Missing shared app detail route: \(route)")
        }
        let myApps = try source("AltStore/My Apps/MyAppsViewController.swift")
        precondition(myApps.contains("segue.destination as! AppViewController"))
        print("PASS: compact pill collapse/resize and finite progress geometry, native capsule wiring, retained button identity, accessible state and shared app-detail routes.")
    }
}
