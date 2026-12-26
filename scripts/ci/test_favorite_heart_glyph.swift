import Foundation

@main
struct FavoriteHeartGlyphRegression {
    static func main() throws {
        // Exercise the exact production state-to-symbol mapping.
        precondition(FavoriteHeartGlyph.symbolName(saved: false) == "heart")
        precondition(FavoriteHeartGlyph.symbolName(saved: true) == "heart.fill")
        precondition(FavoriteHeartGlyph.accessibilityValue(saved: false) == "Not saved")
        precondition(FavoriteHeartGlyph.accessibilityValue(saved: true) == "Saved")

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let glyph = try source("AltStore/Components/FavoriteHeartGlyph.swift")
        let banner = try source("AltStore/Components/AppBannerView.swift")
        let detail = try source("AltStore/App Detail/AppViewController.swift")
        let favorites = try source("SideStore/Views/Favorites/FavoritesView.swift")
        for token in [
            "button.configuration = nil", "button.backgroundColor = .clear",
            "button.isSelected = false", "button.setImage(image(saved: saved), for: .normal)",
            ".withRenderingMode(.alwaysTemplate)", "button.accessibilityValue = accessibilityValue(saved: saved)",
            "button.accessibilityTraits = saved ? [.button, .selected] : [.button]"
        ] {
            precondition(glyph.contains(token), "Missing transparent native glyph wiring: \(token)")
        }

        precondition(banner.contains("let favorite = UIButton(type: .custom)"))
        precondition(!banner.contains("favorite.isSelected = selected"))
        precondition(!banner.contains("favorite.setImage(UIImage(systemName:"))
        precondition(banner.contains("FavoriteHeartGlyph.apply(to: favorite, saved: selected)"))
        precondition(banner.contains("FavoriteHeartGlyph.apply(to: favorite, saved: false)"))
        precondition(banner.contains("favorite.widthAnchor.constraint(equalToConstant: 44)"))
        precondition(banner.contains("favorite.heightAnchor.constraint(equalToConstant: 44)"))
        precondition(banner.contains("FavoritesManager.shared.contains(record.id)"))
        precondition(banner.contains("try FavoritesManager.shared.toggle(record)"))

        precondition(detail.contains("FavoriteHeartGlyph.image(saved: selected)"))
        precondition(detail.contains("self.navigationFavoriteItem.accessibilityValue = FavoriteHeartGlyph.accessibilityValue(saved: selected)"))
        precondition(detail.contains("self.navigationFavoriteItem.accessibilityTraits = selected ? [.button, .selected] : [.button]"))
        precondition(detail.contains("item.hidesSharedBackground = true"))
        precondition(detail.contains("self.bannerView.toggleFavorite()"))
        precondition(favorites.contains("FavoriteHeartGlyph.symbolName(saved: true)"))
        precondition(favorites.contains(".symbolRenderingMode(.monochrome)"))
        precondition(favorites.contains(".accessibilityAddTraits(.isSelected)"))
        precondition(favorites.contains(".frame(width: 44, height: 44)"))
        precondition(favorites.contains(".buttonStyle(.plain)"))

        // All reused Browse/Featured and source app banners opt in to the exact
        // same glyph; no per-screen replacements or alternate state stores.
        for path in [
            "AltStore/Browse/BrowseViewController.swift",
            "AltStore/Browse/FeaturedViewController.swift",
            "AltStore/Sources/SourceDetailContentViewController.swift"
        ] {
            let code = try source(path)
            precondition(code.contains("showsFavorite: true"), "Missing shared favorite heart: \(path)")
        }
        print("PASS: outline/filled heart state mapping, transparent native button, accessible selection, 44pt controls and all shared catalog/detail routes.")
    }
}
