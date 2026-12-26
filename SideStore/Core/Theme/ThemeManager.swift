//
//  ThemeManager.swift
//  SideStore
//
import UIKit
import Combine
#if os(iOS) && canImport(WidgetKit)
import WidgetKit
#endif

@available(iOS 17.0, tvOS 17.0, *)
struct SideStorePaletteRevisionTrait: UITraitDefinition {
    static let defaultValue: Int = 0
    static let affectsColorAppearance = true
}

extension ThemePreset {
    public var color: UIColor { UIColor(hex: hex) ?? .defaultAltPrimary }
}

/// UIKit may resolve a dynamic color from a non-main queue. Keep that read tiny
/// and synchronized; never reach into @Published, UIKit scenes or defaults there.
final class SideStorePaletteSnapshot: @unchecked Sendable {
    static let shared = SideStorePaletteSnapshot()
    private let lock = NSLock()
    private var current: ThemeConfiguration
    private init() { current = ThemePreferences(defaults: .standard).loadActive() }
    func replace(_ value: ThemeConfiguration) {
        lock.lock(); current = value; lock.unlock()
    }
    var value: ThemeConfiguration {
        lock.lock(); defer { lock.unlock() }; return current
    }

    static func dynamic(_ role: ThemeColorRole) -> UIColor {
        UIColor { traits in
            if #available(iOS 17.0, tvOS 17.0, *) { _ = traits[SideStorePaletteRevisionTrait.self] }
            return resolve(role, traits: traits)
        }
    }
    static func resolve(_ role: ThemeColorRole, traits: UITraitCollection) -> UIColor {
        let palette = shared.value.effectivePalette(dark: traits.userInterfaceStyle == .dark)
        return UIColor(hex: palette[role]) ?? .label
    }
}

@MainActor
public final class ThemeManager: ObservableObject {
    public static let shared = ThemeManager()
    public nonisolated static let themeDidChangeNotification = Notification.Name("SideStoreThemeDidChangeNotification")

    @Published public var configuration: ThemeConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            if !configuration.materialOpacity.isFinite || !(0...1).contains(configuration.materialOpacity) {
                configuration.materialOpacity = oldValue.materialOpacity
            }
            SideStorePaletteSnapshot.shared.replace(configuration)
            if let data = try? preferences.saveActive(configuration) {
                publishWidgetSnapshot(data)
            }
            NotificationCenter.default.post(name: Self.themeDidChangeNotification, object: primaryColor)
        }
    }
    @Published public private(set) var savedThemes: [SavedTheme]
    private let preferences: ThemePreferences
    private var widgetReload: Task<Void, Never>?

    private init() {
        let storage = ThemePreferences(defaults: .standard)
        preferences = storage
        let initial = storage.loadActive()
        configuration = initial
        savedThemes = storage.loadLibrary()
        SideStorePaletteSnapshot.shared.replace(initial)
        if let encoded = try? storage.saveActive(initial) { publishWidgetSnapshot(encoded) }
    }

    /// Supports existing callers that still edit only one shared accent.
    public var primaryColor: UIColor {
        get { dynamicColor(role: .primary) }
        set {
            let c = newValue.resolvedColor(with: .current)
            var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0
            guard c.getRed(&r, green:&g, blue:&b, alpha:nil) else { return }
            let hex = String(format:"#%02X%02X%02X", Self.byte(r), Self.byte(g), Self.byte(b))
            var next = configuration
            next.light[.primary] = hex; next.dark[.primary] = hex
            configuration = next
        }
    }
    private static func byte(_ x: CGFloat) -> Int { Int((max(0,min(1,x)) * 255).rounded()) }

    public func color(role: ThemeColorRole, traits: UITraitCollection) -> UIColor {
        SideStorePaletteSnapshot.resolve(role, traits: traits)
    }
    public func dynamicColor(role: ThemeColorRole) -> UIColor { SideStorePaletteSnapshot.dynamic(role) }

    @discardableResult
    public func setColor(_ hex: String, for role: ThemeColorRole, dark: Bool) -> Bool {
        guard let valid = ThemeRGB.normalized(hex) else { return false }
        var next = configuration
        if dark { next.dark[role] = valid } else { next.light[role] = valid }
        configuration = next
        return true
    }
    public func applyPreset(_ preset: ThemePreset) {
        var next = preset.configuration
        next.appearance = configuration.appearance
        next.materialOpacity = configuration.materialOpacity
        configuration = next
    }
    public func resetToDefault() { configuration = .standard }

    /// Export only display preferences, never accounts, devices or other defaults.
    public func exportTheme() throws -> Data { try configuration.encoded() }
    public func importTheme(_ data: Data) throws {
        let validated = try ThemeConfiguration.decode(data)
        configuration = validated
    }
    public func saveTheme(named name: String) throws {
        savedThemes = try preferences.saving(configuration, named: name, in: savedThemes)
    }
    public func applySavedTheme(id: UUID) {
        if let entry = savedThemes.first(where: { $0.id == id }) { configuration = entry.configuration }
    }
    public func deleteSavedTheme(id: UUID) {
        let next = savedThemes.filter { $0.id != id }
        guard next != savedThemes else { return }
        do { try preferences.saveLibrary(next) } catch { return }
        savedThemes = next
    }

    private func publishWidgetSnapshot(_ encoded: Data) {
        #if os(iOS) && canImport(WidgetKit)
        guard let group = WidgetDataManager.sharedDefaults else { return }
        let key = ThemeConfiguration.widgetDefaultsKey
        let next: Data? = configuration == .standard ? nil : encoded
        guard group.data(forKey: key) != next else { return }
        if let next { group.set(next, forKey:key) } else { group.removeObject(forKey:key) }
        widgetReload?.cancel()
        widgetReload = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
            WidgetCenter.shared.reloadAllTimelines()
        }
        #endif
    }
}

public extension UIColor {
    convenience init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.first == "#" { digits.removeFirst() }
        guard [6, 8].contains(digits.utf8.count),
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let rgb = UInt32(digits, radix:16) else { return nil }
        let rgba = digits.count == 6 ? (rgb << 8) | 255 : rgb
        self.init(red:CGFloat((rgba >> 24) & 255)/255, green:CGFloat((rgba >> 16) & 255)/255,
                  blue:CGFloat((rgba >> 8) & 255)/255, alpha:CGFloat(rgba & 255)/255)
    }
    var rgbComponents: (r: Int, g: Int, b: Int) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Int(r * 255), Int(g * 255), Int(b * 255))
    }

    var hslComponents: (h: Int, s: Int, l: Int) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)

        let maxVal = max(r, max(g, b))
        let minVal = min(r, min(g, b))
        let delta = maxVal - minVal

        var h: CGFloat = 0
        var s: CGFloat = 0
        let l: CGFloat = (maxVal + minVal) / 2.0

        if delta != 0 {
            s = l > 0.5 ? delta / (2.0 - maxVal - minVal) : delta / (maxVal + minVal)

            if maxVal == r {
                h = (g - b) / delta + (g < b ? 6 : 0)
            } else if maxVal == g {
                h = (b - r) / delta + 2
            } else {
                h = (r - g) / delta + 4
            }
            h /= 6.0
        }

        return (Int(h * 360), Int(s * 100), Int(l * 100))
    }
}

