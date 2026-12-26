//
//  ThemePickerView.swift
//  SideStore
//
//  Configure appearance without changing app, source, or signing data.
//

import SwiftUI
#if !os(tvOS)
import UniformTypeIdentifiers
#endif

private enum ThemePreviewScreen: String, CaseIterable, Identifiable {
    case browse = "Browse", sources = "Sources", installed = "My Apps", news = "News", settings = "Settings"
    var id: Self { self }
}

private enum ThemeEditorAlert: Identifiable {
    case message(String), reset, overwrite(String), remove(UUID, String)
    var id: String {
        switch self {
        case .message(let text): return "message:" + text
        case .reset: return "reset"
        case .overwrite(let name): return "overwrite:" + name
        case .remove(let id, _): return "remove:" + id.uuidString
        }
    }
}

struct ThemePickerView: View {
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var editDark = false
    @State private var hasChosenVariant = false
    @State private var screen: ThemePreviewScreen = .browse
    @State private var saveName = ""
    @State private var notice: ThemeEditorAlert?
    @State private var showPresets = false
    #if !os(tvOS)
    @State private var showImport = false
    @State private var showExport = false
    @State private var exportFile: ThemeJSONDocument?
    @State private var importTask: Task<Void, Never>?
    #endif

    private var editingPalette: ThemePalette {
        editDark ? theme.configuration.dark : theme.configuration.light
    }

    private var previewPalette: ThemePalette {
        // Preview the variant being edited, even when it isn't the active one.
        // In AMOLED mode the app enforces a black backdrop without modifying dark's stored value.
        if editDark && theme.configuration.appearance == .amoled {
            return theme.configuration.effectivePalette(dark: true)
        }
        return editingPalette
    }

    private var uiPalette: ThemePalette {
        theme.configuration.effectivePalette(dark: systemScheme == .dark)
    }

    // A deliberately illegible theme can still be fixed in the editor. Preview keeps
    // the requested colors, but the editor controls switch to safe ink when needed.
    private var surface: Color { themeColor(uiPalette[.card]) }
    private var backdrop: Color { themeColor(uiPalette[.background]) }
    private var ink: Color { editorInk(uiPalette[.text], on: uiPalette[.card]) }
    private var quietInk: Color { editorInk(uiPalette[.secondaryText], on: uiPalette[.card]) }
    private var actionInk: Color { editorInk(uiPalette[.primary], on: uiPalette[.card]) }

    var body: some View {
        content
            .alert(item: $notice, content: makeAlert)
            #if !os(tvOS)
            .fileImporter(isPresented: $showImport, allowedContentTypes: [.json]) { result in
                switch result {
                case .failure(let error): report(error)
                case .success(let url): importFromFiles(url)
                }
            }
            .fileExporter(isPresented: $showExport, document: exportFile, contentType: .json,
                          defaultFilename: "SideStore Theme") { result in
                exportFile = nil
                if case .failure(let error) = result { report(error) }
            }
            .onDisappear { importTask?.cancel() }
            #endif
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                group("Appearance") { appearanceControls }
                group("Live preview") { previewControls }
                group("Palette") { paletteControls }
                group("Icon palettes") { presetControls }
                group("My themes") { libraryControls }
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(backdrop.ignoresSafeArea())
        .tint(actionInk)
        .navigationTitle("Theme Editor")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier("theme.editor")
        .onAppear {
            guard !hasChosenVariant else { return }
            hasChosenVariant = true
            switch theme.configuration.appearance {
            case .system: editDark = systemScheme == .dark
            case .light: editDark = false
            case .dark, .amoled: editDark = true
            }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
        .foregroundColor(ink)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(surface))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundColor(quietInk).fixedSize(horizontal: false, vertical: true)
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("App appearance", selection: Binding(
                get: { theme.configuration.appearance },
                set: {
                    theme.configuration.appearance = $0
                    switch $0 {
                    case .system: editDark = systemScheme == .dark
                    case .light: editDark = false
                    case .dark, .amoled: editDark = true
                    }
                })) {
                ForEach([ThemeAppearance.system, .light, .dark, .amoled], id: \.self) {
                    Text($0.title).tag($0)
                }
            }
            #if !os(tvOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("theme.appearance")
            caption("System follows your device. AMOLED uses the dark palette with a pure black app background.")
            HStack {
                Text("Material opacity")
                Spacer()
                Text("\(Int((theme.configuration.materialOpacity * 100).rounded()))%")
                    .monospacedDigit()
            }
            #if !os(tvOS)
            Slider(value: $theme.configuration.materialOpacity, in: 0...1, step: 0.05)
                .accessibilityLabel("Material opacity")
                .accessibilityIdentifier("theme.materialOpacity")
            #else
            HStack {
                SwiftUI.Button("Less opaque") {
                    theme.configuration.materialOpacity = max(0, theme.configuration.materialOpacity - 0.1)
                }
                SwiftUI.Button("More opaque") {
                    theme.configuration.materialOpacity = min(1, theme.configuration.materialOpacity + 0.1)
                }
            }
            #endif
            if reduceTransparency {
                caption("Reduce Transparency is on. Translucent surfaces use a solid fill.")
            }
        }
    }

    private var previewControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Preview screen", selection: $screen) {
                ForEach(ThemePreviewScreen.allCases) { Text($0.rawValue).tag($0) }
            }
            #if !os(tvOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("theme.preview.screen")
            ThemeScreenSample(screen: screen, palette: previewPalette, dark: editDark,
                              opacity: theme.configuration.materialOpacity,
                              reduceTransparency: reduceTransparency)
            caption("Sample content · \(editDark ? "Dark" : "Light") palette. No downloads or installs.")
        }
    }

    private var paletteControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Palette to edit", selection: $editDark) {
                Text("Light").tag(false)
                Text("Dark").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("theme.editPalette")
            caption("Changes apply immediately. Editing one palette leaves the other unchanged.")
            if editDark && theme.configuration.appearance == .amoled {
                caption("AMOLED overrides the background to black. Your dark background color is kept for Dark mode.")
            }
            ForEach(ThemeColorRole.allCases, id: \.rawValue) { role in
                Divider()
                ThemeColorInput(role: role, hex: editingPalette[role], ink: ink, quietInk: quietInk,
                                actionInk: actionInk) { value in
                    theme.setColor(value, for: role, dark: editDark)
                }
                .id("\(editDark)-\(role.rawValue)")
            }
            if !previewPalette.contrastWarnings.isEmpty {
                Label("Contrast check", systemImage: "exclamationmark.triangle").font(.subheadline.bold())
                ForEach(previewPalette.contrastWarnings, id: \.self) { caption($0) }
            }
        }
    }

    private var presetControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            SwiftUI.Button {
                showPresets.toggle()
            } label: {
                HStack {
                    Text("Choose a preset")
                    Spacer()
                    Image(systemName: showPresets ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }.foregroundColor(actionInk).frame(minHeight: 44)
            }
            .accessibilityValue(showPresets ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("theme.presets.toggle")
            if showPresets {
                ForEach(ThemePreset.presets) { preset in
                    SwiftUI.Button {
                        theme.applyPreset(preset)
                    } label: {
                        HStack(spacing: 12) {
                            HStack(spacing: -3) {
                                ForEach([ThemeColorRole.primary, .secondary, .background], id: \.rawValue) { role in
                                    Circle().fill(themeColor((editDark ? preset.configuration.dark : preset.configuration.light)[role]))
                                        .frame(width: 16, height: 16)
                                        .overlay(Circle().strokeBorder(quietInk.opacity(0.45), lineWidth: 1))
                                }
                            }.accessibilityHidden(true)
                            Text(preset.name)
                            Spacer()
                            if preset.configuration.light == theme.configuration.light &&
                                preset.configuration.dark == theme.configuration.dark {
                                Image(systemName: "checkmark").accessibilityLabel("Selected")
                            }
                        }
                        .foregroundColor(ink).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("theme.preset.\(preset.id)")
                }
            }
        }
    }

    private var trimmedName: String { saveName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var libraryControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Theme name", text: $saveName)
                .accessibilityLabel("Theme name")
                .accessibilityIdentifier("theme.saved.name")
            SwiftUI.Button("Save current theme") {
                let name = trimmedName
                if theme.savedThemes.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    notice = .overwrite(name)
                } else {
                    save(name)
                }
            }
            .foregroundColor(actionInk)
            .disabled(trimmedName.isEmpty || trimmedName.count > 64)
            .accessibilityIdentifier("theme.saved.save")
            if trimmedName.count > 64 { caption("Use a name of 64 characters or fewer.") }
            ForEach(theme.savedThemes, id: \.id) { saved in
                Divider()
                HStack {
                    SwiftUI.Button {
                        theme.applySavedTheme(id: saved.id)
                    } label: {
                        Label(saved.name, systemImage: "paintpalette")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .foregroundColor(actionInk)
                    .accessibilityLabel("Apply \(saved.name)")
                    SwiftUI.Button {
                        notice = .remove(saved.id, saved.name)
                    } label: {
                        Image(systemName: "trash").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Delete \(saved.name)")
                }
            }
            #if !os(tvOS)
            Divider()
            SwiftUI.Button {
                showImport = true
            } label: { Label("Import theme from Files", systemImage: "square.and.arrow.down") }
                .foregroundColor(actionInk).accessibilityIdentifier("theme.import")
            SwiftUI.Button {
                do {
                    exportFile = ThemeJSONDocument(data: try theme.exportTheme())
                    showExport = true
                } catch { report(error) }
            } label: { Label("Export current theme", systemImage: "square.and.arrow.up") }
                .foregroundColor(actionInk).accessibilityIdentifier("theme.export")
            #endif
            Divider()
            SwiftUI.Button("Reset to SideStore defaults") { notice = .reset }
                .foregroundColor(actionInk).accessibilityIdentifier("theme.reset")
        }
    }

    private func save(_ name: String) {
        do {
            try theme.saveTheme(named: name)
            saveName = ""
        } catch { report(error) }
    }

    private func makeAlert(_ choice: ThemeEditorAlert) -> Alert {
        switch choice {
        case .message(let text):
            return Alert(title: Text("Theme Editor"), message: Text(text), dismissButton: .default(Text("OK")))
        case .reset:
            return Alert(title: Text("Reset appearance?"), message: Text("Your saved themes will be kept."),
                         primaryButton: .destructive(Text("Reset")) { theme.resetToDefault() },
                         secondaryButton: .cancel())
        case .overwrite(let name):
            return Alert(title: Text("Replace \(name)?"), message: Text("Save the current palette over this theme."),
                         primaryButton: .destructive(Text("Replace")) { save(name) }, secondaryButton: .cancel())
        case .remove(let id, let name):
            return Alert(title: Text("Delete \(name)?"), message: Text("Your active appearance will not change."),
                         primaryButton: .destructive(Text("Delete")) { theme.deleteSavedTheme(id: id) },
                         secondaryButton: .cancel())
        }
    }

    private func report(_ error: Error) {
        let ns = error as NSError
        guard !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError),
              !(error is CancellationError) else { return }
        notice = .message(error.localizedDescription)
    }

    #if !os(tvOS)
    private func importFromFiles(_ url: URL) {
        importTask?.cancel()
        importTask = Task { @MainActor in
            do {
                let reader = Task.detached(priority: .userInitiated) { try readThemeFile(url) }
                let data = try await withTaskCancellationHandler(operation: { try await reader.value },
                                                                 onCancel: { reader.cancel() })
                try Task.checkCancellation()
                try theme.importTheme(data)
                notice = .message("Theme imported and applied.")
            } catch { report(error) }
        }
    }
    #endif
}

private struct ThemeColorInput: View {
    let role: ThemeColorRole
    let hex: String
    let ink: Color
    let quietInk: Color
    let actionInk: Color
    let commit: (String) -> Bool
    @State private var draft: String
    @Environment(\.dynamicTypeSize) private var typeSize

    init(role: ThemeColorRole, hex: String, ink: Color, quietInk: Color,
         actionInk: Color, commit: @escaping (String) -> Bool) {
        self.role = role; self.hex = hex; self.ink = ink; self.quietInk = quietInk
        self.actionInk = actionInk; self.commit = commit
        _draft = State(initialValue: hex)
    }

    private var normalized: String? {
        var value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.utf8.count == 6, value.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return "#" + value.uppercased()
    }

    private func apply() {
        if let candidate = normalized, commit(candidate) { draft = candidate }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if !os(tvOS)
            ColorPicker(selection: Binding(
                get: { themeColor(hex) },
                set: { if let value = rgbHex(UIColor($0)), commit(value) { draft = value } }
            ), supportsOpacity: false) { Text(role.title).foregroundColor(ink) }
                .accessibilityIdentifier("theme.role.\(role.rawValue)")
            #else
            Text(role.title)
            #endif
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) { hexField; applyButton }
            } else {
                HStack(spacing: 12) { hexField; applyButton }
            }
            if normalized == nil {
                Text("Enter six hex digits, for example #19D3B5.").font(.footnote).foregroundColor(quietInk)
            }
        }
        .onChange(of: hex) { draft = $0 }
    }

    private var hexField: some View {
        TextField("#RRGGBB", text: $draft)
            .font(.system(.body, design: .monospaced))
            .foregroundColor(ink)
            #if !os(tvOS)
            .keyboardType(.asciiCapable)
            .textInputAutocapitalization(.characters)
            .disableAutocorrection(true)
            .submitLabel(.done)
            #endif
            .onSubmit { apply() }
            .frame(minHeight: 44)
            .accessibilityLabel("\(role.title) hex code")
            .accessibilityIdentifier("theme.hex.\(role.rawValue)")
    }

    private var applyButton: some View {
        SwiftUI.Button("Apply", action: apply)
            .foregroundColor(actionInk)
            .frame(minWidth: 44, minHeight: 44)
            .disabled(normalized == nil || normalized == hex.uppercased())
            .accessibilityLabel("Apply \(role.title) hex")
            .accessibilityIdentifier("theme.commit.\(role.rawValue)")
    }
}

// Uses the real in-app banner and pill from the Browse/My Apps screens. Only
// local preview labels and the bundled icon are supplied, never a live StoreApp
// or Source (which would trigger off-screen requests or real action handlers).
private struct ThemeBannerSample: UIViewRepresentable {
    let screen: ThemePreviewScreen
    let palette: ThemePalette
    let dark: Bool
    let opacity: Double
    let opaque: Bool

    func makeUIView(context: Context) -> AppBannerView {
        let view = AppBannerView(frame: .zero)
        view.iconImageView.image = UIImage(named: "App")
        view.buttonLabel.isHidden = true
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AppBannerView, context: Context) {
        let isSource = screen == .sources
        view.overrideUserInterfaceStyle = dark ? .dark : .light
        view.style = isSource ? .source : .app
        view.iconImageView.style = isSource ? .circular : .icon
        view.titleLabel.text = isSource ? "SideStore Source" : "SideStore"
        view.subtitleLabel.text = isSource ? "App source" : (screen == .installed ? "Installed" : "Utilities")
        view.tintColor = UIColor(hex: palette[.primary])
        view.titleLabel.textColor = UIColor(hex: palette[.text])
        view.subtitleLabel.textColor = UIColor(hex: palette[.secondaryText])
        view.backgroundColor = UIColor(hex: palette[.card])
        view.backgroundEffectView.effect = opaque ? nil : UIBlurEffect(style: dark ? .dark : .light)
        view.backgroundEffectView.backgroundColor = .clear
        view.backgroundEffectView.contentView.backgroundColor = UIColor(hex: palette[.card])?.withAlphaComponent(opaque ? 1 : CGFloat(opacity))
        view.button.isHidden = isSource
        view.button.setTitle(screen == .installed ? "OPEN" : "FREE", for: .normal)
        view.button.tintColor = UIColor(hex: palette[.primary])
    }
}

private struct ThemeScreenSample: View {
    let screen: ThemePreviewScreen
    let palette: ThemePalette
    let dark: Bool
    let opacity: Double
    let reduceTransparency: Bool
    @ScaledMetric(relativeTo: .body) private var bannerHeight: CGFloat = 88

    private func c(_ role: ThemeColorRole) -> Color { themeColor(palette[role]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(screen.rawValue).font(.title2.bold()).foregroundColor(c(.text))
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(c(.navigation))
            Rectangle().fill(c(.separator)).frame(height: 1)
            Group {
                switch screen {
                case .browse, .sources, .installed:
                    ThemeBannerSample(screen: screen, palette: palette, dark: dark,
                                      opacity: opacity, opaque: reduceTransparency)
                        .frame(height: bannerHeight)
                        .accessibilityHidden(true)
                case .news:
                    VStack(alignment: .leading, spacing: 6) {
                        Label("SideStore", systemImage: "newspaper").font(.caption.bold()).foregroundColor(c(.secondary))
                        Text("Release notes").font(.headline).foregroundColor(c(.text))
                        Text("Latest from your sources").font(.subheadline).foregroundColor(c(.secondaryText))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding().background(c(.card))
                    .cornerRadius(14)
                case .settings:
                    VStack(alignment: .leading, spacing: 0) {
                        sampleRow("Appearance", symbol: "paintpalette")
                        Rectangle().fill(c(.separator)).frame(height: 1)
                        sampleRow("Change App Icon", symbol: "app.badge")
                    }.background(c(.card)).cornerRadius(14)
                }
            }.padding(10)
        }
        .background(c(.background))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(c(.separator), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(screen.rawValue) style preview, \(dark ? "dark" : "light") palette")
        .accessibilityIdentifier("theme.preview.canvas")
    }

    private func sampleRow(_ title: String, symbol: String) -> some View {
        HStack {
            Image(systemName: symbol).foregroundColor(c(.primary))
            Text(title).foregroundColor(c(.text))
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(c(.secondaryText))
        }.padding(10)
    }
}

private func themeColor(_ hex: String) -> Color { Color(uiColor: UIColor(hex: hex) ?? .label) }

private func rgbHex(_ color: UIColor) -> String? {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
    func byte(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
}

// WCAG sRGB relative luminance, used only for the editor's recovery controls.
// The preview remains literal so a poor custom color pair is visible and fixable.
private func editorInk(_ foreground: String, on background: String) -> Color {
    func luminance(_ hex: String) -> Double {
        guard let rgb = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return 0 }
        func lin(_ channel: UInt32) -> Double {
            let s = Double(channel & 255) / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(rgb >> 16) + 0.7152 * lin(rgb >> 8) + 0.0722 * lin(rgb)
    }
    let fg = luminance(foreground), bg = luminance(background)
    if (max(fg, bg) + 0.05) / (min(fg, bg) + 0.05) >= 4.5 { return themeColor(foreground) }
    return (bg + 0.05) / 0.05 >= 1.05 / (bg + 0.05) ? .black : .white
}

#if !os(tvOS)
private struct ThemeJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let value = configuration.file.regularFileContents, value.count <= 65_536
        else { throw CocoaError(.fileReadCorruptFile) }
        self.data = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private enum ThemeFileError: LocalizedError {
    case tooLarge, notFile
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Theme files must be 64 KB or smaller."
        case .notFile: return "Choose a regular JSON theme file."
        }
    }
}

private func readThemeFile(_ url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    try Task.checkCancellation()
    // Coordinate with iCloud Drive / third-party providers off the main thread.
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var fileResult: Result<Data, Error>?
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
        fileResult = Result {
            let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true else { throw ThemeFileError.notFile }
            let limit = 65_536
            if let size = info.fileSize, size > limit { throw ThemeFileError.tooLarge }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var data = Data()
            while data.count <= limit {
                try Task.checkCancellation()
                let chunk = try handle.read(upToCount: min(8192, limit + 1 - data.count))
                guard let chunk, !chunk.isEmpty else { break }
                data.append(chunk)
            }
            guard data.count <= limit else { throw ThemeFileError.tooLarge }
            return data
        }
    }
    if let error = coordinationError { throw error }
    guard let fileResult else { throw ThemeFileError.notFile }
    return try fileResult.get()
}
#endif
