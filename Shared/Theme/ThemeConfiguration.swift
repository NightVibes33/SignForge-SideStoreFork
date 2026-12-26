import Foundation

public enum ThemeAppearance: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, light, dark, amoled
    public var id: Self { self }
    public var title: String { self == .amoled ? "AMOLED Black" : rawValue.capitalized }
}

/// An app-owned material preference; System leaves native appearance alone.
public enum ThemeGlassStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, regular, clear, opaque
    public var id: Self { self }
    public var title: String {
        switch self {
        case .system: return "System"
        case .regular: return "Regular"
        case .clear: return "Clear"
        case .opaque: return "Opaque"
        }
    }
}

public enum ThemeColorRole: String, Codable, CaseIterable, Identifiable, Sendable {
    case primary, secondary, background, card, text, secondaryText, separator, navigation, healthyExpiry
    public var id: Self { self }
    public var title: String {
        switch self {
        case .primary: return "Primary accent"
        case .secondary: return "Secondary accent"
        case .secondaryText: return "Secondary text"
        case .card: return "Cards"
        case .navigation: return "Navigation bars"
        case .healthyExpiry: return "Expiration badge (6+ days)"
        default: return rawValue.capitalized
        }
    }
}

public enum ThemeError: Error, LocalizedError {
    case invalidColor, invalidTheme, unsupportedVersion, tooLarge, invalidName, libraryFull
    public var errorDescription: String? {
        switch self {
        case .invalidColor: return "Enter a six-digit RGB color, for example #A405FA."
        case .invalidTheme: return "This file is not a valid SideStore theme. Nothing was changed."
        case .unsupportedVersion: return "This theme uses an unsupported format version."
        case .tooLarge: return "Theme files must be 64 KB or smaller."
        case .invalidName: return "Use 1–64 characters for the theme name (up to 512 UTF-8 bytes)."
        case .libraryFull: return "Your library already has 64 themes. Remove one before adding another."
        }
    }
}

public enum ThemeRGB {
    /// Trim ordinary ASCII spacing at boundaries only. Foundation's broader
    /// whitespace set can include invisible Unicode format characters.
    static func hexDigits(_ input: String, allowAlpha: Bool = false) -> String? {
        func isASCIISpace(_ byte: UInt8) -> Bool {
            byte == 0x20 || (0x09...0x0D).contains(byte)
        }
        let bytes = input.utf8
        var first = bytes.startIndex
        var last = bytes.endIndex
        while first != last && isASCIISpace(bytes[first]) {
            first = bytes.index(after: first)
        }
        while first != last {
            let previous = bytes.index(before: last)
            guard isASCIISpace(bytes[previous]) else { break }
            last = previous
        }
        if first != last && bytes[first] == 0x23 { first = bytes.index(after: first) }
        let digits = bytes[first..<last]
        let count = digits.count
        guard count == 6 || (allowAlpha && count == 8),
              digits.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else { return nil }
        return String(decoding: digits, as: UTF8.self).uppercased()
    }

    /// Accept exactly six ASCII RGB digits and an optional leading '#'.
    public static func normalized(_ input: String) -> String? {
        guard let digits = hexDigits(input) else { return nil }
        return "#" + digits
    }

    static func channels(_ hex: String) -> [Double] {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return [Double((value >> 16) & 255), Double((value >> 8) & 255), Double(value & 255)]
    }

    static func mix(_ a: String, _ b: String, _ amount: Double) -> String {
        let bytes = zip(channels(a), channels(b)).map { Int(($0.0 * (1 - amount) + $0.1 * amount).rounded()) }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    public static func luminance(_ hex: String) -> Double {
        let c = channels(hex).map { value -> Double in
            let s = value / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
    }

    public static func contrast(_ a: String, _ b: String) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    // Built-in accent text appears on several surfaces; select the closest shade
    // meeting AA on all of them. Never silently rewrite a user's custom colors.
    static func readable(_ color: String, on surfaces: [String], toward endpoint: String) -> String {
        for i in 0...100 {
            let candidate = mix(color, endpoint, Double(i) / 100)
            if surfaces.allSatisfy({ contrast(candidate, $0) >= 4.5 }) { return candidate }
        }
        return endpoint
    }
}

public struct ThemePalette: Codable, Equatable, Sendable {
    private var colors: [String: String]
    public static let defaultHealthyExpiry = "#34C759"

    public init(primary: String, secondary: String, background: String, card: String, text: String,
                secondaryText: String, separator: String, navigation: String,
                healthyExpiry: String = ThemePalette.defaultHealthyExpiry) {
        let values: [ThemeColorRole: String] = [.primary:primary, .secondary:secondary, .background:background,
                                               .card:card, .text:text, .secondaryText:secondaryText,
                                               .separator:separator, .navigation:navigation, .healthyExpiry:healthyExpiry]
        self.colors = Dictionary(uniqueKeysWithValues: ThemeColorRole.allCases.map {
            ($0.rawValue, ThemeRGB.normalized(values[$0] ?? "") ?? "#000000")
        })
    }

    public subscript(_ role: ThemeColorRole) -> String {
        get { colors[role.rawValue] ?? "#000000" }
        set { if let verified = ThemeRGB.normalized(newValue) { colors[role.rawValue] = verified } }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String:String].self)
        // Existing eight-role documents and saved palettes gain the original green
        // expiry color without resetting any custom colors. Unknown and missing
        // original roles remain invalid, as do malformed explicit expiry values.
        let currentKeys = Set(ThemeColorRole.allCases.map(\.rawValue))
        let legacyKeys = currentKeys.subtracting([ThemeColorRole.healthyExpiry.rawValue])
        let keys = Set(raw.keys)
        guard keys == currentKeys || keys == legacyKeys else { throw ThemeError.invalidTheme }
        var validated: [String:String] = [:]
        for role in ThemeColorRole.allCases {
            if role == .healthyExpiry && keys == legacyKeys {
                validated[role.rawValue] = Self.defaultHealthyExpiry
                continue
            }
            guard let s = raw[role.rawValue], let hex = ThemeRGB.normalized(s) else { throw ThemeError.invalidColor }
            validated[role.rawValue] = hex
        }
        self.colors = validated
    }
    public func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(colors)
    }

    /// Navigation is essential even when a custom palette has low contrast.
    /// Preserve the chosen ink when legible; otherwise use the higher-contrast
    /// black/white foreground. This does not mutate the user's stored palette.
    public var navigationTitleHex: String {
        let foreground = self[.text], background = self[.navigation]
        if ThemeRGB.contrast(foreground, background) >= 4.5 { return foreground }
        return ThemeRGB.contrast("#000000", background) >= ThemeRGB.contrast("#FFFFFF", background) ? "#000000" : "#FFFFFF"
    }

    public var contrastWarnings: [String] {
        let surfaces: [ThemeColorRole] = [.background, .card, .navigation]
        let labels: [ThemeColorRole] = [.text, .secondaryText, .primary, .secondary]
        return labels.compactMap { label in
            let failures = surfaces.filter { ThemeRGB.contrast(self[label], self[$0]) < 4.5 }
            guard !failures.isEmpty else { return nil }
            return "\(label.title) is below 4.5:1 on " +
                   failures.map { $0.title.lowercased() }.joined(separator: ", ") + "."
        }
    }

    public static let standardLight = ThemePalette(primary: "#9300E3", secondary: "#006259", background: "#FFFFFF", card: "#F2F2F7", text: "#161419", secondaryText: "#59545F", separator: "#C9C5CF", navigation: "#FAF8FC")
    public static let standardDark = ThemePalette(primary: "#C98AFF", secondary: "#64E1CE", background: "#1C1C1E", card: "#2C2C2E", text: "#FAF9FC", secondaryText: "#C6C2CC", separator: "#625C69", navigation: "#242126")
}

public struct ThemeConfiguration: Codable, Equatable, Sendable {
    public var light: ThemePalette
    public var dark: ThemePalette
    public var appearance: ThemeAppearance
    public var glassStyle: ThemeGlassStyle
    public var showsNewsColorBorders: Bool
    private var storedOpacity: Double
    /// App-owned tint strength, not a change to Apple's glass shader.
    /// Invalid editor assignments are ignored; malformed imports throw before mutation.
    public var materialOpacity: Double {
        get { storedOpacity }
        set { if newValue.isFinite && (0...1).contains(newValue) { storedOpacity = newValue } }
    }
    private enum CodingKeys: String, CodingKey {
        case light, dark, appearance, glassStyle, showsNewsColorBorders
        case storedOpacity = "materialOpacity"
    }

    public static let standard = ThemeConfiguration(light: .standardLight, dark: .standardDark,
                                                     appearance: .system, materialOpacity: 0.82)
    public static let widgetDefaultsKey = "SideStore.Appearance.Widget.v1"

    public init(light: ThemePalette, dark: ThemePalette, appearance: ThemeAppearance, materialOpacity: Double,
                glassStyle: ThemeGlassStyle = .system, showsNewsColorBorders: Bool = true) {
        self.light = light; self.dark = dark; self.appearance = appearance
        self.glassStyle = glassStyle; self.showsNewsColorBorders = showsNewsColorBorders
        self.storedOpacity = materialOpacity.isFinite && (0...1).contains(materialOpacity) ? materialOpacity : 0.82
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let amount = try fields.decode(Double.self, forKey: .storedOpacity)
        guard amount.isFinite, (0...1).contains(amount) else { throw ThemeError.invalidTheme }
        light = try fields.decode(ThemePalette.self, forKey: .light)
        dark = try fields.decode(ThemePalette.self, forKey: .dark)
        appearance = try fields.decode(ThemeAppearance.self, forKey: .appearance)
        // V1 documents predating these independent preferences omitted them.
        // Missing means default; explicitly malformed or null data must fail.
        glassStyle = fields.contains(.glassStyle) ? try fields.decode(ThemeGlassStyle.self, forKey: .glassStyle) : .system
        showsNewsColorBorders = fields.contains(.showsNewsColorBorders) ? try fields.decode(Bool.self, forKey: .showsNewsColorBorders) : true
        storedOpacity = amount
    }

    /// Color classification only: toggling News decoration or choosing a new
    /// material must not discard the original colors of otherwise classic views.
    /// Material rendering independently consults glassStyle.
    public var isClassicAppearance: Bool {
        light == Self.standard.light && dark == Self.standard.dark &&
            appearance == Self.standard.appearance && materialOpacity == Self.standard.materialOpacity
    }

    /// Widget host materials are OS-controlled and News options are app-only.
    public var widgetAppearanceConfiguration: ThemeConfiguration {
        var snapshot = self
        snapshot.glassStyle = .system
        snapshot.showsNewsColorBorders = true
        return snapshot
    }

    /// Selecting a color preset changes colors, not independent appearance controls.
    public func applyingPreset(_ preset: ThemePreset) -> ThemeConfiguration {
        var result = self
        result.light = preset.configuration.light
        result.dark = preset.configuration.dark
        return result
    }

    public func effectivePalette(dark systemIsDark: Bool) -> ThemePalette {
        switch appearance {
        case .system: return systemIsDark ? dark : light
        case .light: return light
        case .dark: return dark
        case .amoled:
            var palette = dark
            palette[.background] = "#000000"
            palette[.navigation] = "#000000"
            return palette
        }
    }

    public static let maximumFileBytes = 64 * 1024
    private struct Document: Codable { let version: Int; let configuration: ThemeConfiguration }

    public func encoded() throws -> Data {
        guard (0...1).contains(materialOpacity), materialOpacity.isFinite else { throw ThemeError.invalidTheme }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(Document(version: 1, configuration: self))
    }
    public static func decode(_ data: Data) throws -> ThemeConfiguration {
        guard data.count <= maximumFileBytes else { throw ThemeError.tooLarge }
        // Inspect the version before trying to decode its potentially different schema.
        struct Header: Decodable { let version: Int }
        do {
            let decoder = JSONDecoder()
            guard try decoder.decode(Header.self, from: data).version == 1 else { throw ThemeError.unsupportedVersion }
            let doc = try decoder.decode(Document.self, from: data)
            guard doc.configuration.materialOpacity.isFinite,
                  (0...1).contains(doc.configuration.materialOpacity) else { throw ThemeError.invalidTheme }
            return doc.configuration
        } catch let error as ThemeError { throw error }
        catch { throw ThemeError.invalidTheme }
    }
}

public struct SavedTheme: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var configuration: ThemeConfiguration
}

public struct ThemePreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let hex: String
    public let configuration: ThemeConfiguration

    private init(_ name: String, _ accent: String, _ secondary: String, _ base: String) {
        self.id = name.replacingOccurrences(of: " ", with: "")
        self.name = name
        self.hex = accent
        func palette(_ dark: Bool) -> ThemePalette {
            let endpoint = dark ? "#FFFFFF" : "#000000"
            let paper = ThemeRGB.mix(base, dark ? "#08090C" : "#FFFFFF", dark ? 0.77 : 0.955)
            let card = ThemeRGB.mix(base, dark ? "#202126" : "#FFFFFF", dark ? 0.75 : 0.88)
            let nav = ThemeRGB.mix(base, dark ? "#0F1014" : "#FFFFFF", dark ? 0.70 : 0.91)
            let surfaces = [paper, card, nav]
            return ThemePalette(primary:ThemeRGB.readable(accent, on:surfaces, toward:endpoint),
                                secondary:ThemeRGB.readable(secondary, on:surfaces, toward:endpoint),
                                background: paper, card: card,
                                text: ThemeRGB.mix(base, endpoint, 0.92),
                                secondaryText: ThemeRGB.readable(ThemeRGB.mix(base,endpoint,0.51), on:surfaces, toward:endpoint),
                                separator: ThemeRGB.mix(base, dark ? "#77777C" : "#AEABB4", 0.65),
                                navigation:nav, healthyExpiry:accent)
        }
        self.configuration = ThemeConfiguration(light:palette(false), dark:palette(true), appearance:.system, materialOpacity:0.82)
    }

    private init(classic: Void) {
        id = "classic"; name = "SideStore Classic"; hex = "#A405FA"; configuration = .standard
    }

    public static let presets: [ThemePreset] = [
        ThemePreset(classic: ()),
        ThemePreset("Toxic", "#9BEC2A", "#D6DD49", "#365B09"),
        ThemePreset("Carbon Chrome", "#A9BCCD", "#718FA8", "#3A4752"),
        ThemePreset("Gold", "#E4AC39", "#FFD37A", "#6F461B"),
        ThemePreset("Galaxy", "#AB78FF", "#FB90D3", "#483587"),
        ThemePreset("Lava", "#FF7237", "#FFAE48", "#7A271B"),
        ThemePreset("Space", "#739BEE", "#BCCEFF", "#1E2B57"),
        ThemePreset("Neon", "#26EDD7", "#FF5CCA", "#125B61"),
        ThemePreset("Ice", "#42D1F4", "#7EA6F2", "#346B85"),
        ThemePreset("Ruby", "#F34462", "#FF91A3", "#73152D"),
        ThemePreset("Iridescent", "#B084F9", "#49DDCA", "#624F80"),
        ThemePreset("Thunderstorm", "#A79AFF", "#E1C86F", "#47466A"),
        ThemePreset("Ocean Abyss", "#14B5CF", "#68DCA7", "#145466"),
        ThemePreset("Obsidian Eclipse", "#E69F4E", "#AB8CCD", "#3F3447"),
        ThemePreset("Cyber Circuit", "#45EE82", "#57D1DE", "#1B5C4A"),
        ThemePreset("Rose Quartz", "#E68FA8", "#EBC59A", "#874C61"),
        ThemePreset("Amethyst", "#AB62EF", "#D598F4", "#633784"),
        ThemePreset("Sandstone", "#CC9765", "#E0BB7F", "#80664B"),
        ThemePreset("Aurora", "#4CE6AD", "#9292FF", "#296F65"),
        ThemePreset("Liquid Mercury", "#BFCBD5", "#81C0CC", "#545F6B"),
        ThemePreset("Sakura", "#FA9BB8", "#CA719F", "#935A72")
    ]
}

/// Local, versioned settings only; the injected defaults suite makes migration,
/// repeat launches and reset testable without starting UIKit or a database.
struct ThemePreferences {
    let defaults: UserDefaults
    static let activeKey = "SideStore.Appearance.Current.v1"
    static let legacyKey = "userCustomThemeHex"
    static let libraryKey = "SideStore.Appearance.Library.v1"
    static let maximumLibraryBytes = 1024 * 1024

    private static func validName(_ value: String) -> Bool {
        (1...64).contains(value.count) && value.utf8.count <= 512 &&
            value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
            !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    func loadActive() -> ThemeConfiguration {
        if let data = defaults.data(forKey: Self.activeKey), let value = try? ThemeConfiguration.decode(data) {
            return value
        }
        var value = ThemeConfiguration.standard
        if let old = defaults.string(forKey: Self.legacyKey), let hex = ThemeRGB.normalized(old) {
            value.light[.primary] = hex; value.dark[.primary] = hex
        }
        return value
    }

    @discardableResult func saveActive(_ configuration: ThemeConfiguration) throws -> Data {
        let data = try configuration.encoded()
        defaults.set(data, forKey: Self.activeKey)
        defaults.removeObject(forKey: Self.legacyKey)
        return data
    }

    func loadLibrary() -> [SavedTheme] {
        guard let blob = defaults.data(forKey: Self.libraryKey), blob.count <= Self.maximumLibraryBytes,
              let values = try? JSONDecoder().decode([SavedTheme].self, from: blob) else { return [] }
        var seen = Set<UUID>()
        return Array(values.prefix(64)).filter { item in
            Self.validName(item.name) && item.configuration.materialOpacity.isFinite &&
                (0...1).contains(item.configuration.materialOpacity) && seen.insert(item.id).inserted
        }
    }

    func saving(_ configuration: ThemeConfiguration, named name: String, in existing: [SavedTheme]) throws -> [SavedTheme] {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validName(clean) else { throw ThemeError.invalidName }
        var list = existing
        if let i = list.firstIndex(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
            list[i].name = clean; list[i].configuration = configuration
        } else {
            guard list.count < 64 else { throw ThemeError.libraryFull }
            list.append(SavedTheme(id: UUID(), name: clean, configuration: configuration))
        }
        try saveLibrary(list)
        return list
    }

    func saveLibrary(_ values: [SavedTheme]) throws {
        guard values.count <= 64 else { throw ThemeError.libraryFull }
        var ids = Set<UUID>()
        for item in values {
            guard Self.validName(item.name) else { throw ThemeError.invalidName }
            guard ids.insert(item.id).inserted else { throw ThemeError.invalidTheme }
            _ = try item.configuration.encoded()
        }
        let blob = try JSONEncoder().encode(values)
        guard blob.count <= Self.maximumLibraryBytes else { throw ThemeError.tooLarge }
        defaults.set(blob, forKey: Self.libraryKey)
    }
}
