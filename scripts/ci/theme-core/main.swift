import Foundation

// Native regression checks for the production Foundation model, no fake palettes.
private func check(_ ok: Bool, _ message: String) {
    precondition(ok, message)
}
private func rejected(_ action: () throws -> Void) -> Bool {
    do { try action(); return false } catch { return true }
}

let presetIDs = Set(ThemePreset.presets.map(\.id))
check(ThemePreset.presets.count == 21 && presetIDs.count == 21, "Missing/duplicate theme.")
guard let raw = FileManager.default.contents(atPath: "AltStore/Resources/AltIcons.plist"),
      let icons = try PropertyListSerialization.propertyList(from:raw, options:[], format:nil) as? [String:Any],
      let themed = icons["themed"] as? [[String:String]]
else { fatalError("Missing icon inventory") }
check(Set(themed.compactMap { $0["name"] }) == Set(ThemePreset.presets.dropFirst().map(\.name)), "Icon and preset names must match.")
for preset in ThemePreset.presets {
    let cfg = preset.configuration
    check(cfg.light.contrastWarnings.isEmpty, "\(preset.name) light: \(cfg.light.contrastWarnings)")
    check(cfg.dark.contrastWarnings.isEmpty, "\(preset.name) dark: \(cfg.dark.contrastWarnings)")
    check(try ThemeConfiguration.decode(cfg.encoded()) == cfg, "Theme round trip failed.")
}
check(ThemeRGB.contrast("#000000", "#FFFFFF") == 21, "WCAG luminance.")
check(ThemeRGB.normalized("Ab01EF") == "#AB01EF", "HEX normalization.")
check(ThemeRGB.normalized(" \t\r\n#Ab01EF\u{000B}\u{000C}") == "#AB01EF", "Ordinary boundary spacing.")
check(ThemeRGB.hexDigits("#AB01EFCC", allowAlpha:true) == "AB01EFCC", "Legacy RGBA support.")
for invalid in ["", "#", "fff", "#f00f00ff", "ABCZEF", "a1234?", "AB CD0", "ａａａａａａ",
                "#abcdef\u{0000}", "\u{0000}#abcdef", "\u{200B}#abcdef", "#abcdef\u{200B}",
                "\u{FEFF}#abcdef", "#abcdef\u{00A0}", "#ab\u{200B}cdef", "##abcdef", "# abcdef"] {
    check(ThemeRGB.normalized(invalid) == nil, "Accepted invalid HEX code points: \(invalid.unicodeScalars.map(\.value))")
    if invalid != "#f00f00ff" {
        check(ThemeRGB.hexDigits(invalid, allowAlpha:true) == nil, "Legacy RGBA accepted malformed digits.")
    }
}
var cfg = ThemeConfiguration.standard
let initialOpacity = cfg.materialOpacity
for invalid in [Double.nan, .infinity, -Double.infinity, -0.001, 1.001] {
    cfg.materialOpacity = invalid
    check(cfg.materialOpacity == initialOpacity, "Rejected invalid direct opacity write without publication recursion.")
}
cfg.light[.card] = "#AACCEE"; cfg.dark[.card] = "#263951"
check(cfg.effectivePalette(dark:false)[.card] == "#AACCEE", "Independent light palette.")
check(cfg.effectivePalette(dark:true)[.card] == "#263951", "Independent dark palette.")
cfg.appearance = .dark
check(cfg.effectivePalette(dark:false) == cfg.dark, "Forced dark.")
cfg.appearance = .light
check(cfg.effectivePalette(dark:true) == cfg.light, "Forced light.")
cfg.appearance = .amoled
check(cfg.effectivePalette(dark:false)[.background] == "#000000" &&
      cfg.effectivePalette(dark:false)[.navigation] == "#000000" &&
      cfg.dark[.background] != "#000000", "AMOLED should not modify saved dark colors.")
cfg.dark[.text] = cfg.dark[.card]
check(!cfg.dark.contrastWarnings.isEmpty, "Missing readability feedback.")
let file = try cfg.encoded()
let json = String(decoding:file, as:UTF8.self)
for bad in [json.replacingOccurrences(of:"\"version\" : 1",with:"\"version\" : 13"),
            json.replacingOccurrences(of:"#AACCEE",with:"#ZX00ZZ"),
            json.replacingOccurrences(of:"0.82",with:"1.01"), "{}", "[]"] {
    check(rejected { _ = try ThemeConfiguration.decode(Data(bad.utf8)) }, "Accepted malformed or incompatible theme.")
}
check(rejected { _ = try ThemeConfiguration.decode(Data(count:65537)) }, "Unbounded import.")
let suite = "SideStore.ThemeTests.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName:suite)!
defer { defaults.removePersistentDomain(forName:suite) }
let prefs = ThemePreferences(defaults:defaults)
defaults.set("ef1234", forKey:ThemePreferences.legacyKey)
let migrated = prefs.loadActive()
check(migrated.light[.primary] == "#EF1234" && migrated.dark[.primary] == "#EF1234", "Migration lost legacy accent.")
try prefs.saveActive(migrated)
check(defaults.object(forKey:ThemePreferences.legacyKey) == nil, "Legacy key not retired.")
try prefs.saveActive(cfg)
check(ThemePreferences(defaults:UserDefaults(suiteName:suite)!).loadActive() == cfg, "Theme lost after relaunch.")
var list = try prefs.saving(cfg,named:"  My theme  ",in:[])
let originalID = list[0].id
list = try prefs.saving(migrated,named:"MY THEME",in:list)
check(list.count == 1 && list[0].id == originalID && prefs.loadLibrary() == list, "Named theme identity/replace fault.")
check(rejected { _ = try prefs.saving(cfg,named:"\n",in:list) }, "Empty name.")
let prior = defaults.data(forKey:ThemePreferences.libraryKey)
let oversizeName = "a" + String(repeating:"\u{0301}",count:1000)
check(oversizeName.count == 1 && rejected { _ = try prefs.saving(cfg,named:oversizeName,in:list) },
      "One giant grapheme should not exhaust library storage.")
check(rejected { try prefs.saveLibrary([list[0],list[0]]) }, "Duplicate library IDs.")
check(defaults.data(forKey:ThemePreferences.libraryKey) == prior, "Rejected write replaced the prior library.")
for i in 1..<64 { list = try prefs.saving(cfg,named:"Theme \(i)",in:list) }
check(rejected { _ = try prefs.saving(cfg,named:"Excess",in:list) }, "Unbounded library.")
try prefs.saveActive(.standard)
check(prefs.loadActive() == .standard && prefs.loadLibrary().count == 64, "Reset deleted saved themes.")
try prefs.saveLibrary([])
check(prefs.loadLibrary().isEmpty, "Delete persistence.")
print("PASS: 21 presets/42 readable palettes; 20 icon pairings; modes, migration, persistence, library, strict versioned import/export.")
