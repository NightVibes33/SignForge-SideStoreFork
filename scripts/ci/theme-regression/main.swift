import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ reason: String) {
    if !condition() { fatalError(reason) }
}
private func mustReject(_ message: String, _ operation: () throws -> Void) {
    do { try operation() }
    catch { return }
    fatalError("Unexpectedly accepted: " + message)
}
private func document(_ configuration: ThemeConfiguration) throws -> [String: Any] {
    guard let json = try JSONSerialization.jsonObject(with: configuration.encoded()) as? [String: Any] else {
        fatalError("Production encoder did not create a document")
    }
    return json
}
private func mutated(_ cfg: ThemeConfiguration, _ mutate: (inout [String: Any]) -> Void) throws -> Data {
    var json = try document(cfg)
    mutate(&json)
    return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
}
private func mutateConfiguration(_ json: inout [String: Any], _ mutation: (inout [String: Any]) -> Void) {
    var configuration = json["configuration"] as! [String: Any]
    mutation(&configuration)
    json["configuration"] = configuration
}
private func mutatePalette(_ json: inout [String: Any], _ name: String, _ mutation: (inout [String: Any]) -> Void) {
    mutateConfiguration(&json) { cfg in
        var palette = cfg[name] as! [String: Any]
        mutation(&palette)
        cfg[name] = palette
    }
}

var seed: UInt64 = 20261226
func nextRGB() -> String {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return String(format: "#%06X", UInt32((seed >> 32) & 0xffffff))
}
var example = ThemeConfiguration.standard
example.light[.background] = "#D8F2DA"
example.dark[.background] = "#143A47"
example.light[.primary] = "#123456"
example.dark[.primary] = "#FEDCBA"

// Exercise all real roles and every mode with independent, deterministic palettes.
for i in 0..<128 {
    var cfg = ThemeConfiguration.standard
    for role in ThemeColorRole.allCases {
        cfg.light[role] = nextRGB()
        cfg.dark[role] = nextRGB()
    }
    cfg.appearance = ThemeAppearance.allCases[i % ThemeAppearance.allCases.count]
    cfg.materialOpacity = Double(i % 17) / 16
    let bytes = try cfg.encoded()
    let reloaded = try ThemeConfiguration.decode(bytes)
    require(reloaded == cfg, "Roundtrip lost custom roles or opacity at \(i)")
    for dark in [false, true] {
        let palette = reloaded.effectivePalette(dark: dark)
        switch cfg.appearance {
        case .system: require(palette == (dark ? cfg.dark : cfg.light), "System mode ignored trait")
        case .light: require(palette == cfg.light, "Forced light palette ignored")
        case .dark: require(palette == cfg.dark, "Forced dark palette ignored")
        case .amoled:
            for role in ThemeColorRole.allCases {
                let wanted = (role == .background || role == .navigation) ? "#000000" : cfg.dark[role]
                require(palette[role] == wanted, "AMOLED altered the wrong role")
            }
            require(reloaded.dark == cfg.dark, "AMOLED mutated stored palette")
        }
    }
}
for good in ["#000000", "#FFFFFF", "ab01ef", "  #aB01eF\n"] {
    require(ThemeRGB.normalized(good) != nil, "Rejected valid RGB \(good)")
}
for bad in ["", "##123456", "12345678", "ABCD", "a12 45", "١٢٣٤٥٦", "#abcdef\0", "0xAABBCC", "\u{200B}abcdef", "🇺🇸abcd"] {
    require(ThemeRGB.normalized(bad) == nil, "Accepted invalid ASCII RGB")
    let old = example.light[.primary]
    example.light[.primary] = bad
    require(example.light[.primary] == old, "Invalid edit clobbered valid palette")
}
for amount in [0.0, 1.0, 0.5] {
    example.materialOpacity = amount
    require(example.materialOpacity == amount, "Valid opacity rejected")
}
for bad in [-0.0001, 1.0001, Double.infinity, -Double.infinity, Double.nan] {
    let old = example.materialOpacity
    example.materialOpacity = bad
    require(example.materialOpacity == old, "Invalid opacity clobbered valid value")
}

// Real structural mutations avoid brittle string replacements or mismatched pretty-printing.
for invalid in [0, -1, 2, "1", true, NSNull()] as [Any] {
    let malformed = try mutated(example) { $0["version"] = invalid }
    mustReject("bad version") { _ = try ThemeConfiguration.decode(malformed) }
}
let badVersion = try mutated(example) { $0.removeValue(forKey: "version") }
mustReject("missing version") { _ = try ThemeConfiguration.decode(badVersion) }
for role in ThemeColorRole.allCases {
    let absent = try mutated(example) { json in mutatePalette(&json, "light") { $0.removeValue(forKey: role.rawValue) } }
    if role == .healthyExpiry {
        let restored = try ThemeConfiguration.decode(absent)
        require(restored.light[.healthyExpiry] == ThemePalette.defaultHealthyExpiry, "Legacy palette lost its green badge")
        for previousRole in ThemeColorRole.allCases where previousRole != .healthyExpiry {
            require(restored.light[previousRole] == example.light[previousRole], "Migration changed legacy color")
        }
        require(restored.dark == example.dark, "Migration changed unrelated dark palette")
    } else {
        mustReject("missing \(role.rawValue)") { _ = try ThemeConfiguration.decode(absent) }
    }
    let wrong = try mutated(example) { json in mutatePalette(&json, "dark") { $0[role.rawValue] = 1234 } }
    mustReject("nonstring \(role.rawValue)") { _ = try ThemeConfiguration.decode(wrong) }
    let malformed = try mutated(example) { json in mutatePalette(&json, "light") { $0[role.rawValue] = "#12345Z" } }
    mustReject("invalid RGB \(role.rawValue)") { _ = try ThemeConfiguration.decode(malformed) }
}
let legacyDocument = try mutated(example) { json in
    mutatePalette(&json, "light") { $0.removeValue(forKey: "healthyExpiry") }
    mutatePalette(&json, "dark") { $0.removeValue(forKey: "healthyExpiry") }
}
let legacyRestored = try ThemeConfiguration.decode(legacyDocument)
require(legacyRestored == example, "Existing eight-role theme import did not preserve custom colors")
let legacyConfigJSON = (try JSONSerialization.jsonObject(with: legacyDocument) as! [String: Any])["configuration"]!
let savedLegacyID = UUID()
let savedLegacyJSON: [[String: Any]] = [["id": savedLegacyID.uuidString, "name": "Legacy palette", "configuration": legacyConfigJSON]]
let savedLegacyData = try JSONSerialization.data(withJSONObject: savedLegacyJSON)
let savedLegacy = try JSONDecoder().decode([SavedTheme].self, from: savedLegacyData)
require(savedLegacy.count == 1 && savedLegacy[0].id == savedLegacyID && savedLegacy[0].configuration == example,
        "Existing saved theme library did not migrate")
var expiryEdited = legacyRestored
expiryEdited.light[.healthyExpiry] = "#FF00D0"
expiryEdited.dark[.healthyExpiry] = "#11BBDD"
let expiryReloaded = try ThemeConfiguration.decode(expiryEdited.encoded())
require(expiryReloaded == expiryEdited, "Separate expiry colors failed roundtrip")
require(expiryEdited.light[.primary] == example.light[.primary] && expiryEdited.dark[.primary] == example.dark[.primary], "Expiry editing changed accent")
let extraRole = try mutated(example) { json in mutatePalette(&json, "dark") { $0["unknownColor"] = "#123456" } }
mustReject("extra palette role") { _ = try ThemeConfiguration.decode(extraRole) }
for invalid in [-0.0001, 1.0001, "NaN", "Infinity", true, NSNull()] as [Any] {
    let malformed = try mutated(example) { json in mutateConfiguration(&json) { $0["materialOpacity"] = invalid } }
    mustReject("malformed opacity") { _ = try ThemeConfiguration.decode(malformed) }
}
let invalidAppearance = try mutated(example) { json in mutateConfiguration(&json) { $0["appearance"] = "not-a-mode" } }
mustReject("unknown appearance") { _ = try ThemeConfiguration.decode(invalidAppearance) }
for bytes in [Data(), Data("{}".utf8), Data("null".utf8), Data("[]".utf8), Data([0xFF, 0xFE, 0x00])] {
    mustReject("incomplete/nonobject JSON") { _ = try ThemeConfiguration.decode(bytes) }
}
var atLimit = try example.encoded()
atLimit.append(Data(repeating: 0x20, count: ThemeConfiguration.maximumFileBytes - atLimit.count))
let atLimitConfiguration = try ThemeConfiguration.decode(atLimit)
require(atLimitConfiguration == example, "Valid exact byte-limit file rejected")
atLimit.append(0x20)
mustReject("one byte too large") { _ = try ThemeConfiguration.decode(atLimit) }

// Readability: check the real threshold, every built-in palette, and an intentionally poor role.
require(abs(ThemeRGB.contrast("#000000", "#FFFFFF") - 21) < 0.00001, "WCAG black/white")
require(ThemeRGB.contrast("#777777", "#FFFFFF") < 4.5, "Below AA threshold")
require(ThemeRGB.contrast("#767676", "#FFFFFF") > 4.5, "Above AA threshold")
require(ThemeRGB.contrast("#123ABC", "#123ABC") == 1, "Equal colors")
require(ThemeRGB.contrast("#123ABC", "#FEDCBA") == ThemeRGB.contrast("#FEDCBA", "#123ABC"), "Contrast is not symmetric")
require(ThemePreset.presets.count == 21 && Set(ThemePreset.presets.map(\.id)).count == 21, "Preset inventory")
for preset in ThemePreset.presets {
    require(preset.configuration.light.contrastWarnings.isEmpty && preset.configuration.dark.contrastWarnings.isEmpty,
            "Built-in palette below threshold: \(preset.name)")
}
var headerPalette = ThemePalette.standardDark
headerPalette[.navigation] = "#1C1C1E"
headerPalette[.text] = "#1C1C1E"
require(headerPalette.navigationTitleHex == "#FFFFFF", "Unreadable dark nav title fallback")
headerPalette[.navigation] = "#FFFFFF"
headerPalette[.text] = "#FFFFFF"
require(headerPalette.navigationTitleHex == "#000000", "Unreadable light nav title fallback")
headerPalette[.text] = "#263951"
require(headerPalette.navigationTitleHex == "#263951", "Readable custom nav title color lost")
var inaccessible = ThemePalette.standardLight
inaccessible[.text] = inaccessible[.background]
require(!inaccessible.contrastWarnings.isEmpty, "Missing contrast warning")

// Exercise actual injected defaults; no application, account or device state is used.
let suite = "SideStore.ThemeCrossRegression." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let prefs = ThemePreferences(defaults: defaults)
defaults.set("#nothex", forKey: ThemePreferences.legacyKey)
require(prefs.loadActive() == .standard, "Invalid legacy setting contaminated default")
defaults.set("12ab34", forKey: ThemePreferences.legacyKey)
let corrupted = Data("{broken".utf8)
defaults.set(corrupted, forKey: ThemePreferences.activeKey)
let recovered = prefs.loadActive()
require(recovered.light[.primary] == "#12AB34" && recovered.dark[.primary] == "#12AB34", "Corrupt active theme prevented legacy fallback")
require(defaults.data(forKey: ThemePreferences.activeKey) == corrupted, "Read silently overwrote corrupt data")
try prefs.saveActive(example)
let original = defaults.data(forKey: ThemePreferences.activeKey)!
defaults.set("#123123", forKey: ThemePreferences.legacyKey)
require(prefs.loadActive() == example, "Legacy overwrote valid new-format theme")
let anotherPrefs = ThemePreferences(defaults: UserDefaults(suiteName:suite)!)
require(anotherPrefs.loadActive() == example, "Recreated defaults failed to reload")
try anotherPrefs.saveActive(example)
require(defaults.object(forKey: ThemePreferences.legacyKey) == nil, "Successful active write did not retire legacy")
require(defaults.data(forKey: ThemePreferences.activeKey) == original, "Equivalent active write changed bytes")
var library = try prefs.saving(example, named: "Cross-regression", in: [])
let priorID = library[0].id
let before = defaults.data(forKey: ThemePreferences.libraryKey)!
for invalid in ["\n", "A\u{0001}B", String(repeating:"x", count:65),
                "a" + String(repeating:"\u{0301}",count:1024)] {
    mustReject("invalid/oversized Unicode theme name") { _ = try prefs.saving(example,named:invalid,in:library) }
    require(defaults.data(forKey: ThemePreferences.libraryKey) == before, "Rejected theme modified saved library")
}
library = try prefs.saving(.standard, named: "  CROSS-REGRESSION  ", in: library)
require(library.count == 1 && library[0].id == priorID && anotherPrefs.loadLibrary() == library, "Case-insensitive replacement or reload failed")
try prefs.saveActive(.standard)
require(anotherPrefs.loadLibrary() == library, "Reset deleted saved theme library")
defaults.set(corrupted, forKey: ThemePreferences.libraryKey)
require(prefs.loadLibrary().isEmpty && defaults.data(forKey: ThemePreferences.libraryKey) == corrupted, "Malformed library crashed or was silently rewritten")
print("PASS: 128 custom roundtrips, all roles/modes, structural JSON mutations, exact 64 KiB boundary, strict color/opacity, AA contrast, safe migration and saved-theme write rejection.")
