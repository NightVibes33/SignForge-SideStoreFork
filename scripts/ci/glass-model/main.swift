import Foundation

func check(_ ok: Bool, _ message: String) { precondition(ok, message) }
func rejects(_ body: () throws -> Void) -> Bool {
    do { try body(); return false } catch { return true }
}
func mutate(_ configuration: ThemeConfiguration, _ change: (inout [String:Any]) -> Void) throws -> Data {
    var json = try JSONSerialization.jsonObject(with: configuration.encoded()) as! [String:Any]
    var settings = json["configuration"] as! [String:Any]
    change(&settings)
    json["configuration"] = settings
    return try JSONSerialization.data(withJSONObject:json,options:[.sortedKeys])
}

check(ThemeGlassStyle.allCases.map(\.rawValue) == ["system","regular","clear","opaque"], "Missing/renamed styles.")
check(ThemeConfiguration.standard.glassStyle == .system && ThemeConfiguration.standard.showsNewsColorBorders,
      "Changed default user appearance.")
let defaultsSuite = "SideStore.GlassModel.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName:defaultsSuite)!
defer { defaults.removePersistentDomain(forName:defaultsSuite) }
let store = ThemePreferences(defaults:defaults)
var sample = ThemeConfiguration.standard
sample.light[.primary] = "#123456"
sample.dark[.secondary] = "#AABB00"
sample.light[.healthyExpiry] = "#F3A422"
sample.dark[.background] = "#004477"
sample.appearance = .amoled
sample.materialOpacity = 0.34

// Both previously released 8-role and 9-role V1 documents need to retain all
// available palette values, selected appearance and tint strength.
let oldNine = try mutate(sample) { $0.removeValue(forKey:"glassStyle"); $0.removeValue(forKey:"showsNewsColorBorders") }
let decodedNine = try ThemeConfiguration.decode(oldNine)
check(decodedNine == sample, "Previous release settings lost colors, opacity or appearance.")
defaults.set(oldNine,forKey:ThemePreferences.activeKey)
check(store.loadActive() == sample, "Previous active settings were reset instead of migrated.")
let oldEight = try mutate(sample) {
    $0.removeValue(forKey:"glassStyle"); $0.removeValue(forKey:"showsNewsColorBorders")
    for key in ["light","dark"] {
        var palette = $0[key] as! [String:Any]
        palette.removeValue(forKey:"healthyExpiry")
        $0[key] = palette
    }
}
let decodedEight = try ThemeConfiguration.decode(oldEight)
for role in ThemeColorRole.allCases where role != .healthyExpiry {
    check(decodedEight.light[role] == sample.light[role] && decodedEight.dark[role] == sample.dark[role], "Old palette lost existing role.")
}
check(decodedEight.light[.healthyExpiry] == ThemePalette.defaultHealthyExpiry && decodedEight.dark[.healthyExpiry] == ThemePalette.defaultHealthyExpiry,
      "Old palette did not acquire default healthy expiry.")
check(decodedEight.appearance == sample.appearance && decodedEight.materialOpacity == sample.materialOpacity, "Old appearance lost.")
let savedID = UUID()
let oldConfig = (try JSONSerialization.jsonObject(with:oldNine) as! [String:Any])["configuration"]!
let library = try JSONSerialization.data(withJSONObject:[["id":savedID.uuidString,"name":"Legacy","configuration":oldConfig]])
defaults.set(library,forKey:ThemePreferences.libraryKey)
var saved = store.loadLibrary()
check(saved.count == 1 && saved[0].id == savedID && saved[0].configuration == sample, "Legacy saved theme lost.")

for style in ThemeGlassStyle.allCases {
    for borders in [false,true] {
        var config = sample
        config.glassStyle = style
        config.showsNewsColorBorders = borders
        check(try ThemeConfiguration.decode(config.encoded()) == config, "New fields not in theme document.")
        try store.saveActive(config)
        check(ThemePreferences(defaults:UserDefaults(suiteName:defaultsSuite)!).loadActive() == config, "New fields lost across launches.")
        saved = try store.saving(config,named:"Saved \(style.rawValue) \(borders)",in:saved)
        check(store.loadLibrary() == saved, "Saved theme lost new settings.")
        let after = config.applyingPreset(ThemePreset.presets[1])
        check(after.light == ThemePreset.presets[1].configuration.light && after.dark == ThemePreset.presets[1].configuration.dark, "Applying preset failed to replace palettes.")
        check(after.appearance == config.appearance && after.materialOpacity == config.materialOpacity &&
              after.glassStyle == style && after.showsNewsColorBorders == borders, "Palette preset overwrote independent preferences.")
        let widget = config.widgetAppearanceConfiguration
        check(widget.light == config.light && widget.dark == config.dark &&
              widget.appearance == config.appearance && widget.materialOpacity == config.materialOpacity, "Widget lost intended palettes.")
        check(widget.glassStyle == .system && widget.showsNewsColorBorders, "App-only changes leaked into widget presentation.")
        var classic = ThemeConfiguration.standard
        classic.glassStyle = style; classic.showsNewsColorBorders = borders
        check(classic.isClassicAppearance && classic.widgetAppearanceConfiguration == .standard, "App-only flags misclassified Classic colors.")
        check((classic == .standard) == (style == .system && borders), "Equatable did not include the new settings.")
    }
}
for invalid in ["unknown","Regular","",17,true,NSNull(),["style":"clear"]] as [Any] {
    check(rejects { _ = try ThemeConfiguration.decode(mutate(sample){ $0["glassStyle"] = invalid }) }, "Accepted malformed glass style.")
}
for invalid in [1,0,"true","false",NSNull(),["value":true]] as [Any] {
    check(rejects { _ = try ThemeConfiguration.decode(mutate(sample){ $0["showsNewsColorBorders"] = invalid }) }, "Accepted malformed News preference.")
}
var nonClassic = ThemeConfiguration.standard
nonClassic.dark[.card] = "#123ABC"
check(!nonClassic.isClassicAppearance, "Actual color changes classified as Classic.")
try store.saveActive(.standard)
check(store.loadActive() == .standard && store.loadLibrary() == saved, "Reset lost saved themes.")
print("PASS: four glass styles, both News border values, legacy active and named themes (8/9 roles), strict import types, restart persistence, preset preservation, widget isolation and Classic classification")
