import Foundation

@main
struct SplashIconCatalogRegression {
    static func main() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let resources = root.appendingPathComponent("AltStore/Resources", isDirectory: true)
        let data = try Data(contentsOf: resources.appendingPathComponent("AltIcons.plist"))
        let catalog = SplashIconCatalog(data: data)

        // These are user-visible alternate choices: keep all 20 themed icons,
        // 11 existing Modern choices, and Original working at startup.
        let themed = [
            "Toxic", "CarbonChrome", "Gold", "Galaxy", "Lava", "Space", "Neon",
            "Ice", "Ruby", "Iridescent", "Thunderstorm", "OceanAbyss",
            "ObsidianEclipse", "CyberCircuit", "RoseQuartz", "Amethyst",
            "Sandstone", "Aurora", "LiquidMercury", "Sakura"
        ]
        let modern = ["Blue", "Dark", "Honeydew", "Pride", "Sandy", "Sky",
                      "Snow", "Starburst", "Storm", "Vista", "Winter"]

        precondition(catalog.previewName(for: nil) == "App")
        precondition(catalog.previewName(for: "AppIcon") == "App")
        precondition(catalog.previewName(for: "UnknownIcon") == "App")
        precondition(catalog.previewName(for: "") == "App")
        precondition(catalog.previewName(for: "rubyicon") == "App")
        precondition(catalog.previewName(for: "Ruby") == "App")
        precondition(SplashIconCatalog(data: nil).previewName(for: "RubyIcon") == "App")
        precondition(SplashIconCatalog(data: Data("malformed".utf8)).previewName(for: "RubyIcon") == "App")

        // Validate the complete bundled catalog and actual corresponding preview
        // asset filenames, not only a hard-coded approximation of the map.
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let sections = plist as? [String: [[String: String]]] else {
            preconditionFailure("Unexpected icon catalog shape")
        }
        precondition(Set(sections["themed", default: []].compactMap { $0["imageName"] }) == Set(themed))
        precondition(Set(sections["modern", default: []].compactMap { $0["imageName"] }) == Set(modern))
        var seenNames = Set<String>()

        for (section, entries) in sections {
            for entry in entries {
                guard let name = entry["iconName"], let preview = entry["imageName"] else {
                    preconditionFailure("Incomplete icon entry")
                }
                precondition(seenNames.insert(name).inserted, "Duplicate alternate name: \(name)")
                precondition(catalog.previewName(for: name) == preview, "\(name) did not resolve to \(preview)")
                let dir = resources.appendingPathComponent("Icons.xcassets/\(section.capitalized)/\(preview).imageset")
                let assetData = try Data(contentsOf: dir.appendingPathComponent("Contents.json"))
                guard let metadata = try JSONSerialization.jsonObject(with: assetData) as? [String: Any],
                      let images = metadata["images"] as? [[String: Any]],
                      let filename = images.compactMap({ $0["filename"] as? String }).first else {
                    preconditionFailure("Missing preview image in \(dir.path)")
                }
                precondition(FileManager.default.fileExists(atPath: dir.appendingPathComponent(filename).path))
            }
        }
        precondition(seenNames.count == 32)

        let cover = try String(contentsOf: root.appendingPathComponent("SideStore/Views/SplashView.swift"), encoding: .utf8)
        let launch = try String(contentsOf: root.appendingPathComponent("AltStore/LaunchViewController.swift"), encoding: .utf8)
        precondition(launch.contains("SplashView(viewModel: splashViewModel)"))
        precondition(cover.contains("catalog.previewName(for: UIApplication.shared.alternateIconName)"))
        precondition(cover.contains("UIApplication.didChangeAppIconNotification"))
        precondition(cover.contains("Image(uiImage: logoImage)"))
        precondition(cover.contains("guard previewName != logoName else { return }"))
        print("Splash icon catalog: all 20 themed, 11 modern, Original and unknown/malformed fallbacks passed.")
    }
}
