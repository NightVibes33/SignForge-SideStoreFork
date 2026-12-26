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
    case browse = "Browse", sources = "Sources", installed = "My Apps", news = "News", settings = "Settings", favorites = "Favorites"
    var id: Self { self }
    var key: String {
        switch self {
        case .browse: return "browse"
        case .sources: return "sources"
        case .installed: return "myApps"
        case .news: return "news"
        case .settings: return "settings"
        case .favorites: return "favorites"
        }
    }
}

private struct ThemeColorDraft {
    let original: String
    let preview: String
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
    @State private var editDark = false
    @State private var hasChosenVariant = false
    @State private var screen: ThemePreviewScreen = .browse
    @State private var draftColors: [ThemeColorRole: ThemeColorDraft] = [:]
    @State private var paletteRevision = 0
    @State private var saveName = ""
    @State private var notice: ThemeEditorAlert?
    @State private var showPresets = false
    @State private var showFullPreview = false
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
        // The non-active light/dark variant is always editable and previewable.
        var palette = editingPalette
        for (role, draft) in draftColors where draft.original == editingPalette[role] {
            palette[role] = draft.preview
        }
        if editDark && theme.configuration.appearance == .amoled {
            palette[.background] = "#000000"
            palette[.navigation] = "#000000"
        }
        return palette
    }

    private var previewIsClassic: Bool {
        theme.configuration.isClassicAppearance && previewPalette == editingPalette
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
            .fullScreenCover(isPresented: $showFullPreview) {
                ThemeFullScreenPreview(screen: $screen, configuration: theme.configuration,
                                       editedPalette: previewPalette, editedDark: editDark,
                                       editedIsClassic: previewIsClassic)
            }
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
            // The editor owns exactly one scrolling column. The preview is an
            // ordinary card in that column, not an overlay or pinned header.
            VStack(alignment: .leading, spacing: 16) {
                livePreview
                group("Appearance") { appearanceControls }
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
        .onChange(of: editDark) { _ in draftColors.removeAll() }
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
            caption("System follows your device. AMOLED uses the dark palette with black app and navigation backgrounds.")
            Toggle("News color borders", isOn: Binding(
                get: { theme.configuration.showsNewsColorBorders },
                set: {
                    theme.configuration.showsNewsColorBorders = $0
                    screen = .news
                }))
                .accessibilityIdentifier("theme.newsBorders")
            caption("Show the article publisher's color outline on custom-colored News cards. Classic News keeps its publisher-colored cards.")
        }
    }

    private var livePreview: some View {
        ThemeLivePreview(screen: $screen, palette: previewPalette, dark: editDark,
                         style: theme.configuration.glassStyle,
                         committedTint: theme.configuration.materialOpacity,
                         newsBorders: theme.configuration.showsNewsColorBorders,
                         classicNews: previewIsClassic,
                         surface: surface, ink: ink, quietInk: quietInk, actionInk: actionInk,
                         openFullPreview: { showFullPreview = true },
                         selectStyle: { theme.configuration.glassStyle = $0 },
                         commitTint: { value in
                             // Compose into the latest model; one write per completed gesture.
                             if theme.configuration.materialOpacity != value {
                                 theme.configuration.materialOpacity = value
                             }
                         })
    }

    private var paletteControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Palette to edit", selection: $editDark) {
                Text("Light").tag(false)
                Text("Dark").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("theme.editPalette")
            caption("The color wheel applies immediately; valid HEX entry previews while you type, then Apply saves it. Editing one palette leaves the other unchanged.")
            caption("Expiration badge customizes the healthy 6+ day countdown. Shorter expiry warnings and revoked/expired states keep their warning colors.")
            if editDark && theme.configuration.appearance == .amoled {
                caption("AMOLED overrides the background and navigation bars to black. Your dark palette is kept for Dark mode.")
            }
            ForEach(ThemeColorRole.allCases, id: \.rawValue) { role in
                Divider()
                ThemeColorInput(role: role, hex: editingPalette[role], ink: ink, quietInk: quietInk,
                                actionInk: actionInk, preview: { value in
                    if let value, value != editingPalette[role] {
                        draftColors[role] = ThemeColorDraft(original: editingPalette[role], preview: value)
                        if role == .healthyExpiry { screen = .installed }
                    } else { draftColors.removeValue(forKey: role) }
                }) { value in
                    let applied = theme.setColor(value, for: role, dark: editDark)
                    if applied {
                        draftColors.removeValue(forKey: role)
                        if role == .healthyExpiry { screen = .installed }
                    }
                    return applied
                }
                .id("\(editDark)-\(role.rawValue)-\(paletteRevision)")
            }
            SwiftUI.Button {
                showFullPreview = true
            } label: {
                Label("Open full SideStore preview", systemImage: "arrow.up.left.and.arrow.down.right")
                    .frame(minHeight: 44)
            }
            .foregroundColor(actionInk)
            .accessibilityIdentifier("theme.palette.openFull")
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
                        clearColorDrafts()
                    } label: {
                        HStack(spacing: 12) {
                            Image(preset.id == "classic" ? "App" : preset.id)
                                .resizable().frame(width: 32, height: 32).cornerRadius(7)
                                .accessibilityHidden(true)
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
            .disabled(trimmedName.isEmpty || trimmedName.count > 64 || trimmedName.utf8.count > 512)
            .accessibilityIdentifier("theme.saved.save")
            if trimmedName.count > 64 || trimmedName.utf8.count > 512 {
                caption("Use a name of 64 characters or fewer (up to 512 UTF-8 bytes).")
            }
            ForEach(theme.savedThemes, id: \.id) { saved in
                Divider()
                HStack {
                    SwiftUI.Button {
                        theme.applySavedTheme(id: saved.id)
                        clearColorDrafts()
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

    private func clearColorDrafts() {
        draftColors.removeAll()
        paletteRevision &+= 1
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
                         primaryButton: .destructive(Text("Reset")) { theme.resetToDefault(); clearColorDrafts() },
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
                clearColorDrafts()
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
    let preview: (String?) -> Void
    let commit: (String) -> Bool
    @State private var draft: String
    @FocusState private var hexFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(role: ThemeColorRole, hex: String, ink: Color, quietInk: Color,
         actionInk: Color, preview: @escaping (String?) -> Void,
         commit: @escaping (String) -> Bool) {
        self.role = role; self.hex = hex; self.ink = ink; self.quietInk = quietInk
        self.actionInk = actionInk; self.preview = preview; self.commit = commit
        _draft = State(initialValue: hex)
    }

    private var normalized: String? { ThemeRGB.normalized(draft) }

    private func apply() {
        if let candidate = normalized, commit(candidate) {
            draft = candidate
            hexFocused = false
        }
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
        .onChange(of: draft) { _ in preview(normalized) }
        .onChange(of: hex) { draft = $0; preview(nil) }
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
            .focused($hexFocused)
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

// Only this panel's local state changes on slider ticks. Expensive app-wide
// updates, disk writes and widget refreshes happen after a completed gesture.
private struct ThemeLivePreview: View {
    @Binding var screen: ThemePreviewScreen
    let palette: ThemePalette
    let dark: Bool
    let style: ThemeGlassStyle
    let committedTint: Double
    let newsBorders: Bool
    let classicNews: Bool
    let surface: Color
    let ink: Color
    let quietInk: Color
    let actionInk: Color
    let openFullPreview: () -> Void
    let selectStyle: (ThemeGlassStyle) -> Void
    let commitTint: (Double) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var tintDraft: Double
    @State private var editingTint = false
    @State private var dirtyTint = false
    @State private var expanded = true
    @State private var pendingCommit: Task<Void, Never>?

    init(screen: Binding<ThemePreviewScreen>, palette: ThemePalette, dark: Bool,
         style: ThemeGlassStyle, committedTint: Double, newsBorders: Bool, classicNews: Bool,
         surface: Color, ink: Color, quietInk: Color, actionInk: Color,
         openFullPreview: @escaping () -> Void,
         selectStyle: @escaping (ThemeGlassStyle) -> Void,
         commitTint: @escaping (Double) -> Void) {
        _screen = screen
        self.palette = palette; self.dark = dark; self.style = style
        self.committedTint = committedTint; self.newsBorders = newsBorders
        self.classicNews = classicNews; self.surface = surface
        self.ink = ink; self.quietInk = quietInk; self.actionInk = actionInk
        self.openFullPreview = openFullPreview; self.selectStyle = selectStyle; self.commitTint = commitTint
        _tintDraft = State(initialValue: committedTint)
    }

    private var isSolid: Bool { reduceTransparency || style == .opaque }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Live preview").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                SwiftUI.Button {
                    flushTint()
                    openFullPreview()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(minWidth: 44, minHeight: 32)
                }
                .accessibilityLabel("Open full SideStore preview")
                .accessibilityIdentifier("theme.preview.openFull")
                SwiftUI.Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .frame(minWidth: 44, minHeight: 32)
                }
                .accessibilityLabel(expanded ? "Hide screen preview" : "Show screen preview")
                .accessibilityIdentifier("theme.preview.toggle")
            }
            if expanded {
                Picker("Preview screen", selection: $screen) {
                    ForEach(ThemePreviewScreen.allCases) { Text($0.rawValue).tag($0) }
                }
                #if !os(tvOS)
                .pickerStyle(.menu)
                #endif
                .accessibilityIdentifier("theme.preview.screen")
                ThemeScreenSample(screen: screen, palette: palette, dark: dark,
                                  style: style, opacity: tintDraft, reduceTransparency: reduceTransparency,
                                  newsBorders: newsBorders, classicNews: classicNews && tintDraft == committedTint)
                    // The illustrative app controls are never gesture targets.
                    .allowsHitTesting(false)
                Text("\(dark ? "Dark" : "Light") thumbnail • open full preview for native layout")
                    .font(.caption).foregroundColor(quietInk)
            }
            Picker("Liquid Glass", selection: Binding(get: { style }, set: { value in
                flushTint()
                selectStyle(value)
            })) {
                ForEach(ThemeGlassStyle.allCases) { Text($0.title).tag($0) }
            }
            #if !os(tvOS)
            .pickerStyle(.menu)
            #endif
            .accessibilityIdentifier("theme.glassStyle")
            HStack {
                Text("Glass tint strength").font(.subheadline)
                Spacer()
                Text("\(Int((tintDraft * 100).rounded()))%").font(.subheadline.monospacedDigit())
            }
            #if !os(tvOS)
            Slider(value: Binding(get: { tintDraft }, set: changeTint),
                   in: 0...1, step: 0.05, onEditingChanged: finishEditing)
                .accessibilityLabel("Glass tint strength")
                .accessibilityIdentifier("theme.materialOpacity")
                .disabled(isSolid)
            #else
            HStack {
                SwiftUI.Button("Less tint") { changeTint(max(0, tintDraft - 0.1)); flushTint() }
                SwiftUI.Button("More tint") { changeTint(min(1, tintDraft + 0.1)); flushTint() }
            }
            .accessibilityIdentifier("theme.materialOpacity")
            .disabled(isSolid)
            #endif
            if expanded {
                Text(materialExplanation)
                    .font(.caption2).foregroundColor(quietInk).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundColor(ink)
        .tint(actionInk)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onChange(of: committedTint) { newValue in
            guard !editingTint else { return }
            pendingCommit?.cancel()
            pendingCommit = nil
            dirtyTint = false
            tintDraft = newValue
        }
        .onDisappear { flushTint() }
    }

    private var materialExplanation: String {
        if reduceTransparency { return "Reduce Transparency is on: solid surfaces keep your colors legible." }
        if style == .opaque { return "Opaque uses solid fills. Choose a glass style to adjust tint." }
        if #available(iOS 26.0, tvOS 26.0, *) {
            return "Slide to preview; release to apply throughout SideStore. System bars keep the OS's own glass."
        }
        return "Older iOS uses regular or thin materials instead of Liquid Glass. Tint applies on release."
    }

    private func changeTint(_ value: Double) {
        tintDraft = value
        dirtyTint = tintDraft != committedTint
        pendingCommit?.cancel()
        pendingCommit = nil
        // VoiceOver adjustments and some hardware inputs change the binding without
        // a drag lifecycle. Apply once after the short burst of discrete changes.
        guard dirtyTint, !editingTint else { return }
        pendingCommit = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            guard !editingTint else { return }
            flushTint()
        }
    }

    private func finishEditing(_ active: Bool) {
        pendingCommit?.cancel()
        pendingCommit = nil
        editingTint = active
        if !active { flushTint() }
    }

    private func flushTint() {
        pendingCommit?.cancel()
        pendingCommit = nil
        guard dirtyTint else { return }
        dirtyTint = false
        if tintDraft != committedTint { commitTint(tintDraft) }
    }
}

private enum ThemeDemoAction: Equatable {
    case free, update, healthy, warning, expired, activate, none

    var title: String {
        switch self {
        case .free: return "FREE"
        case .update: return "UPDATE"
        case .healthy: return "7 DAYS"
        case .warning: return "3 DAYS"
        case .expired: return "EXPIRED"
        case .activate: return "ACTIVATE"
        case .none: return ""
        }
    }

    var expiryLabelVisible: Bool { self == .healthy || self == .warning }

    func tint(palette: ThemePalette) -> UIColor? {
        switch self {
        case .healthy: return UIColor(hex: palette[.healthyExpiry])
        case .warning: return .refreshOrange
        case .expired: return .refreshRed
        case .activate: return UIColor(hex: palette[.secondary])
        default: return UIColor(hex: palette[.primary])
        }
    }
}

private struct ThemeDemoApp: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let icon: String
    let action: ThemeDemoAction
    var favorite = false
}

// Uses the real AppBannerView and PillButton (including the expiry countdown
// presentation). No StoreApp/Source/FavoriteRecord is provided to these views.
private struct ThemeBannerSample: UIViewRepresentable {
    let screen: ThemePreviewScreen
    let palette: ThemePalette
    let dark: Bool
    let style: ThemeGlassStyle
    let opacity: Double
    let opaque: Bool
    var demo: ThemeDemoApp? = nil

    final class Coordinator {
        var lastLayout: ThemePreviewScreen?
        var effectStyle: ThemeGlassStyle?
        var effectColor: String?
        var effectOpacity: Double?
        var effectDark: Bool?
        var effectOpaque: Bool?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AppBannerView {
        let view = AppBannerView(frame: .zero)
        view.iconImageView.image = UIImage(named: demo?.icon ?? "App") ?? UIImage(named: "App")
        view.isUserInteractionEnabled = false
        return view
    }

    @available(iOS 16.0, tvOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AppBannerView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: 88)
    }

    func updateUIView(_ view: AppBannerView, context: Context) {
        let isSource = screen == .sources
        let uiStyle: UIUserInterfaceStyle = dark ? .dark : .light
        if view.overrideUserInterfaceStyle != uiStyle { view.overrideUserInterfaceStyle = uiStyle }
        if context.coordinator.lastLayout != screen {
            view.style = isSource ? .source : .app
            view.iconImageView.style = isSource ? .circular : .icon
            view.button.style = isSource ? .custom : .pill
            for constraint in view.iconImageView.constraints where constraint.firstItem === view.iconImageView &&
                constraint.firstAttribute == .height && constraint.secondItem == nil {
                constraint.constant = isSource ? 44 : 60
            }
            let action = demo?.action ?? (isSource ? .none : (screen == .installed ? .healthy : .free))
            view.titleLabel.text = demo?.name ?? (isSource ? "SideStore Source" : "SideStore")
            view.subtitleLabel.text = demo?.subtitle ?? (isSource ? "App source" : (screen == .installed ? "Installed" : "Utilities"))
            view.buttonLabel.isHidden = !action.expiryLabelVisible
            view.buttonLabel.text = "Expires in"
            view.button.isHidden = isSource || action == .none
            view.button.setTitle(action.title, for: .normal)
            context.coordinator.lastLayout = screen
        }

        let sampleAccent = UIColor(hex: palette[.primary])
        if view.tintColor != sampleAccent { view.tintColor = sampleAccent }
        view.titleLabel.textColor = UIColor(hex: palette[.text])
        view.subtitleLabel.textColor = UIColor(hex: palette[.secondaryText])
        view.buttonLabel.textColor = UIColor(hex: palette[.secondaryText])
        let sampleAction = (demo?.action ?? (screen == .installed ? .healthy : .free)).tint(palette: palette)
        if view.button.tintColor != sampleAction { view.button.tintColor = sampleAction }

        let solid = opaque || style == .opaque
        let painter = context.coordinator
        let card = UIColor(hex: palette[.card]) ?? .secondarySystemBackground
        view.backgroundColor = .clear
        view.backgroundEffectView.backgroundColor = UIColor(hex: palette[.background])
        // Avoid re-creating glass objects for every unrelated palette/preview update.
        // A drag affects only this local thumbnail and the preview controls.
        if solid {
            view.backgroundEffectView.effect = nil
            view.backgroundEffectView.backgroundColor = .clear
            view.backgroundEffectView.contentView.backgroundColor = card
        } else {
            #if os(tvOS)
            let blur: UIBlurEffect.Style = .regular
            #else
            let blur: UIBlurEffect.Style
            switch style {
            case .regular: blur = .systemMaterial
            case .clear: blur = .systemUltraThinMaterial
            case .system, .opaque: blur = .systemChromeMaterial
            }
            #endif
            if painter.effectStyle != style || painter.effectDark != dark || painter.effectOpaque != solid ||
                !(view.backgroundEffectView.effect is UIBlurEffect) {
                view.backgroundEffectView.effect = UIBlurEffect(style: blur)
            }
            view.backgroundEffectView.backgroundColor = style == .system ? UIColor(hex: palette[.background]) : .clear
            view.backgroundEffectView.contentView.backgroundColor = card.withAlphaComponent(CGFloat(opacity))
        }
        painter.effectStyle = style; painter.effectColor = palette[.card]
        painter.effectOpacity = opacity; painter.effectDark = dark; painter.effectOpaque = solid
    }
}

private struct ThemeScreenSample: View {
    let screen: ThemePreviewScreen
    let palette: ThemePalette
    let dark: Bool
    let style: ThemeGlassStyle
    let opacity: Double
    let reduceTransparency: Bool
    let newsBorders: Bool
    let classicNews: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private func c(_ role: ThemeColorRole) -> Color { themeColor(palette[role]) }
    private var navInk: Color { themeColor(palette.navigationTitleHex) }
    private var publisherTint: Color { Color(uiColor: UIColor(hex: "#2659B9") ?? .systemBlue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            navigationSample
            Rectangle().fill(c(.separator)).frame(height: 1)
            Group {
                switch screen {
                case .browse, .sources, .installed, .favorites:
                    VStack(alignment: .leading, spacing: 6) {
                        banner
                        switch screen {
                        case .browse, .favorites:
                            HStack(spacing: 8) {
                                Label("Download progress", systemImage: "arrow.down.circle")
                                    .foregroundColor(c(.secondary))
                                    .font(.caption2)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                progressSample
                            }
                        case .installed:
                            HStack(spacing: 8) {
                                expiryBadge("3 days", color: .refreshOrange)
                                expiryBadge("Expired", color: .refreshRed)
                                Spacer(minLength: 4)
                                progressSample
                            }
                        case .sources:
                            HStack {
                                Label("App catalog", systemImage: "square.stack")
                                    .font(.caption)
                                    .foregroundColor(c(.secondaryText))
                                Spacer()
                                Label("Add", systemImage: "plus").font(.caption.bold())
                                    .foregroundColor(c(.secondary))
                            }
                        default: EmptyView()
                        }
                    }
                case .news: newsCard
                case .settings:
                    VStack(alignment: .leading, spacing: 0) {
                        sampleRow("Appearance", symbol: "paintpalette")
                        Rectangle().fill(c(.separator)).frame(height: 1)
                        sampleRow("Change App Icon", symbol: "app.badge")
                        Rectangle().fill(c(.separator)).frame(height: 1)
                        HStack {
                            Image(systemName: "bell").foregroundColor(c(.primary))
                            Text("Notifications").foregroundColor(c(.text))
                            Spacer()
                            ZStack(alignment: .trailing) {
                                Capsule().fill(c(.secondary))
                                    .frame(width: 35, height: 20)
                                Circle().fill(.white)
                                    .frame(width: 16, height: 16)
                                    .padding(2)
                            }
                            .accessibilityHidden(true)
                        }.padding(.horizontal, 9).padding(.vertical, 3)
                    }.font(.caption).background(c(.card)).cornerRadius(10)
                }
            }
            .padding(8)
            Rectangle().fill(c(.separator)).frame(height: 1)
            tabSample
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(c(.background))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(c(.separator), lineWidth: 1).allowsHitTesting(false))
        .environment(\.colorScheme, dark ? .dark : .light)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(screen.rawValue) style preview, \(dark ? "dark" : "light") palette")
        .accessibilityIdentifier("theme.preview.canvas")
    }

    private var navigationSample: some View {
        HStack(spacing: 8) {
            HStack(alignment: .top, spacing: 3) {
                Text(screen.rawValue).font(.headline.bold()).foregroundColor(navInk)
                    .lineLimit(1)
                if screen == .installed {
                    Circle().fill(Color(uiColor: .systemGreen))
                        .frame(width: 6, height: 6).padding(.top, 3)
                }
            }
            Spacer()
            Image(systemName: screen == .settings ? "ellipsis" : "plus")
                .font(.subheadline.bold()).foregroundColor(editorInk(palette[.primary], on: palette[.navigation]))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .modifier(ThemePassivePreviewSurface(style: style, tint: c(.navigation), strength: opacity,
                                                    reduceTransparency: reduceTransparency, radius: 18))
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .modifier(ThemePassivePreviewSurface(style: style, tint: c(.navigation), strength: opacity,
                                            reduceTransparency: reduceTransparency, radius: 0))
    }

    // This is a paint-only thumbnail, deliberately not an embedded UIKit
    // controller or nib. Native components are instantiated in the explicit
    // full-screen preview instead. No intrinsic UIKit width can overflow here.
    private var banner: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 9) {
                        appIcon
                        appTitle
                    }
                    if screen != .sources { bannerActions }
                }
            } else {
                HStack(spacing: 9) {
                    appIcon
                    appTitle
                    Spacer(minLength: 4)
                    if screen != .sources { bannerActions }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ThemePassivePreviewSurface(style: style, tint: c(.card), strength: opacity,
                                            reduceTransparency: reduceTransparency, radius: 16))
    }

    private var appIcon: some View {
        Image("App").resizable().scaledToFit().frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: screen == .sources ? 22 : 10, style: .continuous))
            .accessibilityHidden(true)
    }

    private var appTitle: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(screen == .sources ? "SideStore Source" : "SideStore")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(c(.text))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Text(screen == .sources ? "Last Updated: Today" : "SideStore Team")
                .font(.caption)
                .foregroundColor(c(.secondaryText))
                .lineLimit(2)
        }
        .layoutPriority(1)
    }

    private var bannerActions: some View {
        HStack(spacing: 8) {
            VStack(spacing: 3) {
                if screen == .installed {
                    Text("Expires in").font(.caption2).foregroundColor(c(.secondaryText))
                }
                previewAction(screen == .installed ? "7 DAYS" : "FREE",
                              role: screen == .installed ? .healthyExpiry : .primary)
            }
            if screen == .browse || screen == .favorites {
                Image(systemName: screen == .favorites ? "heart.fill" : "heart")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(screen == .favorites ? c(.primary) : c(.secondaryText))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func previewAction(_ title: String, role: ThemeColorRole) -> some View {
        Text(title).font(.caption.bold())
            .foregroundColor(editorInk(palette[.text], on: palette[role]))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(c(role), in: Capsule())
    }

    private func expiryBadge(_ title: String, color: UIColor) -> some View {
        let hex = rgbHex(color.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))) ?? "#D93A36"
        return Text(title).font(.caption2.bold())
            .foregroundColor(editorInk("#FFFFFF", on: hex))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(themeColor(hex), in: Capsule())
    }

    private var progressSample: some View {
        HStack(spacing: 5) {
            Capsule().fill(c(.separator))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule().fill(c(.primary))
                            .frame(width: geo.size.width * 0.65)
                    }
                }
                .frame(width: 42, height: 5)
            Text("65%").font(.caption2.monospacedDigit()).foregroundColor(c(.secondaryText))
        }
    }

    private var newsCard: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(
                    LinearGradient(colors: [publisherTint, Color(uiColor: UIColor(hex: "#142751") ?? .systemIndigo)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
                Image("App").resizable().scaledToFit().frame(width: 30, height: 30)
                    .cornerRadius(6)
            }.frame(width: 72, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text("SideStore News").font(.caption2.bold())
                    .foregroundColor(classicNews ? .white : c(.secondary))
                Text("Release notes").font(.subheadline.bold())
                    .foregroundColor(classicNews ? .white : c(.text))
                Text("Latest from your sources").font(.caption2)
                    .foregroundColor(classicNews ? .white.opacity(0.75) : c(.secondaryText))
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(classicNews ? publisherTint : c(.card), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(newsBorders && !classicNews ? publisherTint : .clear, lineWidth: 1))
    }

    private var tabSample: some View {
        HStack(spacing: 2) {
            if screen != .favorites { tabIcon(.news, symbol: "newspaper") }
            tabIcon(.sources, symbol: "square.stack")
            tabIcon(.browse, symbol: "bag")
            tabIcon(.installed, symbol: "square.grid.2x2")
            if screen == .favorites {
                tabIcon(.favorites, symbol: "heart.fill")
                tabGlyph("More", symbol: "ellipsis", selected: false)
            } else { tabIcon(.settings, symbol: "gearshape") }
        }
        .padding(4)
        .modifier(ThemePassivePreviewSurface(style: style, tint: c(.navigation), strength: opacity,
                                            reduceTransparency: reduceTransparency, radius: 20))
        .padding(5)
        .background(c(.background))
    }

    private func tabIcon(_ tab: ThemePreviewScreen, symbol: String) -> some View {
        tabGlyph(tab.rawValue, symbol: symbol, selected: tab == screen)
    }

    private func tabGlyph(_ title: String, symbol: String, selected: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).font(.caption.weight(.semibold))
            Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.65)
        }
        .foregroundColor(selected ? c(.primary) : c(.secondaryText))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background {
            if selected {
                Capsule().fill(c(.primary).opacity(0.14))
            }
        }
    }

    private func sampleRow(_ title: String, symbol: String) -> some View {
        HStack {
            Image(systemName: symbol).foregroundColor(c(.primary))
            Text(title).foregroundColor(c(.text))
            Spacer()
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(c(.secondaryText))
        }.padding(9)
    }
}

// A strictly visual surface for the inline thumbnail. No glass-effect
// interaction container, gesture, scroll view or adjustable control is hosted
// inside the editor's scrolling card. The selected style and tint remain visible.
private struct ThemePassivePreviewSurface: ViewModifier {
    let style: ThemeGlassStyle
    let tint: Color
    let strength: Double
    let reduceTransparency: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            if reduceTransparency || style == .opaque {
                shape.fill(tint)
            } else {
                ZStack {
                    shape.fill(style == .regular ? Material.regular : Material.ultraThin)
                    shape.fill(tint.opacity(strength))
                }
            }
        }
    }
}

// Native glass is only used on the preview's illustrative control/chrome
// surfaces. The actual OS bars retain their own OS-controlled glass behavior.
private struct ThemeGlassControlSample: ViewModifier {
    let style: ThemeGlassStyle
    let tint: Color
    let strength: Double
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if reduceTransparency || style == .opaque {
            content.background(tint, in: Capsule())
        } else if #available(iOS 26.0, tvOS 26.0, *), style != .system {
            content.glassEffect((style == .clear ? Glass.clear : Glass.regular).tint(strength > 0 ? tint.opacity(strength) : nil), in: Capsule())
        } else {
            content.background {
                Capsule().fill(style == .clear ? Material.ultraThin : Material.regular)
                    .overlay(Capsule().fill(tint.opacity(strength)))
            }
        }
    }
}

// MARK: - Expanded SideStore preview
//
// This is a separate, entirely local UIKit tab/navigation hierarchy. It uses
// real app components but never creates the normal controllers (which would
// launch source fetches, certificate reconciliation, account reads, etc.).
private struct ThemeExpandedAppearance: Equatable {
    let palette: ThemePalette
    let dark: Bool
    let glassStyle: ThemeGlassStyle
    let tint: Double
    let newsBorders: Bool
    let classicNews: Bool

    func ui(_ role: ThemeColorRole) -> UIColor { UIColor(hex: palette[role]) ?? .label }
    func color(_ role: ThemeColorRole) -> Color { Color(uiColor: ui(role)) }
    var uiStyle: UIUserInterfaceStyle { dark ? .dark : .light }
    var titleInk: UIColor { UIColor(hex: palette.navigationTitleHex) ?? ui(.text) }
}

private struct ThemeFullScreenPreview: View {
    @Binding var screen: ThemePreviewScreen
    let configuration: ThemeConfiguration
    let editedPalette: ThemePalette
    let editedDark: Bool
    let editedIsClassic: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var previewDark: Bool
    @State private var favoritesLayout: Bool
    @State private var inlineTitles = false

    init(screen: Binding<ThemePreviewScreen>, configuration: ThemeConfiguration,
         editedPalette: ThemePalette, editedDark: Bool, editedIsClassic: Bool) {
        _screen = screen
        self.configuration = configuration; self.editedPalette = editedPalette
        self.editedDark = editedDark; self.editedIsClassic = editedIsClassic
        _previewDark = State(initialValue: editedDark)
        _favoritesLayout = State(initialValue: FavoritesTabPreference.isEnabled() || screen.wrappedValue == .favorites)
    }

    private var appearance: ThemeExpandedAppearance {
        var palette = previewDark == editedDark ? editedPalette : (previewDark ? configuration.dark : configuration.light)
        if previewDark && configuration.appearance == .amoled {
            palette[.background] = "#000000"; palette[.navigation] = "#000000"
        }
        return ThemeExpandedAppearance(palette: palette, dark: previewDark,
                                       glassStyle: configuration.glassStyle,
                                       tint: configuration.materialOpacity,
                                       newsBorders: configuration.showsNewsColorBorders,
                                       classicNews: previewDark == editedDark ? editedIsClassic : configuration.isClassicAppearance)
    }

    var body: some View {
        let sample = appearance
        let cardHex = sample.palette[.card]
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SideStore preview").font(.headline)
                        Text("Local sample data · no real app actions").font(.caption)
                            .foregroundColor(editorInk(sample.palette[.secondaryText], on: cardHex))
                    }
                    Spacer()
                    SwiftUI.Button("Done") { dismiss() }
                        .font(.body.weight(.semibold))
                        .accessibilityIdentifier("theme.preview.full.close")
                }
                HStack(spacing: 12) {
                    Picker("Preview palette", selection: $previewDark) {
                        Text("Light").tag(false)
                        Text("Dark").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("theme.preview.full.palette")
                    #if !os(tvOS)
                    Menu {
                        SwiftUI.Button(favoritesLayout ? "Original five tabs" : "Show Favorites + More") {
                            favoritesLayout.toggle()
                            if !favoritesLayout && screen == .favorites { screen = .browse }
                        }
                        SwiftUI.Button(inlineTitles ? "Large titles" : "Inline titles") {
                            inlineTitles.toggle()
                        }
                    } label: {
                        Label("Layout", systemImage: "rectangle.split.3x1")
                    }
                    .accessibilityIdentifier("theme.preview.full.layout")
                    #else
                    SwiftUI.Button(favoritesLayout ? "Original tabs" : "Favorites tabs") {
                        favoritesLayout.toggle()
                        if !favoritesLayout && screen == .favorites { screen = .browse }
                    }.accessibilityIdentifier("theme.preview.full.layout")
                    #endif
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .foregroundColor(editorInk(sample.palette[.text], on: cardHex))
            .tint(editorInk(sample.palette[.primary], on: cardHex))
            .background(sample.color(.card))

            GeometryReader { geometry in
                ThemeExpandedTabHost(screen: $screen, appearance: sample,
                                     favoritesLayout: favoritesLayout, inlineTitles: inlineTitles,
                                     reduceTransparency: reduceTransparency)
                    .frame(width: max(0, min(geometry.size.width, 500)),
                           height: max(0, geometry.size.height))
                    .clipped()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(sample.color(.background))
            .layoutPriority(1)
        }
        .background(sample.color(.background).ignoresSafeArea())
        .preferredColorScheme(previewDark ? .dark : .light)
    }
}

private struct ThemeExpandedTabHost: UIViewControllerRepresentable {
    @Binding var screen: ThemePreviewScreen
    let appearance: ThemeExpandedAppearance
    let favoritesLayout: Bool
    let inlineTitles: Bool
    let reduceTransparency: Bool

    func makeCoordinator() -> Coordinator { Coordinator(selection: $screen) }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.delegate = context.coordinator
        context.coordinator.buildPages(appearance: appearance, reduceTransparency: reduceTransparency)
        context.coordinator.apply(to: controller, screen: screen, appearance: appearance,
                                  favoritesLayout: favoritesLayout, inlineTitles: inlineTitles,
                                  reduceTransparency: reduceTransparency)
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.selection = $screen
        context.coordinator.apply(to: controller, screen: screen, appearance: appearance,
                                  favoritesLayout: favoritesLayout, inlineTitles: inlineTitles,
                                  reduceTransparency: reduceTransparency)
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var selection: Binding<ThemePreviewScreen>
        private var hosts: [ThemePreviewScreen: UIHostingController<ThemeExpandedPage>] = [:]
        private var navigation: [ThemePreviewScreen: ThemeExpandedNavigationController] = [:]
        private var lastFavoritesLayout: Bool?
        private var lastSelection: ThemePreviewScreen?
        private var lastAppearance: ThemeExpandedAppearance?
        private var lastInlineTitles: Bool?
        private var lastReduceTransparency: Bool?

        init(selection: Binding<ThemePreviewScreen>) { self.selection = selection }

        func buildPages(appearance: ThemeExpandedAppearance, reduceTransparency: Bool) {
            for page in ThemePreviewScreen.allCases {
                let host = UIHostingController(rootView: ThemeExpandedPage(screen: page, appearance: appearance,
                                                                           reduceTransparency: reduceTransparency))
                host.title = page.rawValue
                host.navigationItem.title = page.rawValue
                let nav = ThemeExpandedNavigationController(rootViewController: host)
                nav.sampleScreen = page
                nav.tabBarItem = makeTab(page)
                // These are display-only toolbar controls. Their handlers cannot
                // invoke any install, refresh, source, or account operations.
                if page == .installed {
                    host.navigationItem.leftBarButtonItem = inertItem("plus", label: "Add app (preview)")
                } else if page == .sources {
                    host.navigationItem.rightBarButtonItem = inertItem("plus", label: "Add source (preview)")
                } else if page == .favorites {
                    host.navigationItem.rightBarButtonItem = inertItem("ellipsis.circle", label: "Favorite options (preview)")
                }
                hosts[page] = host
                navigation[page] = nav
            }
        }

        private func inertItem(_ symbol: String, label: String) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain,
                                       target: nil, action: nil)
            item.isEnabled = true
            item.accessibilityLabel = label
            return item
        }

        private func makeTab(_ page: ThemePreviewScreen) -> UITabBarItem {
            let image: UIImage?
            switch page {
            case .news: image = UIImage(named: "News") ?? UIImage(systemName: "newspaper")
            case .sources: image = UIImage(named: "Sources") ?? UIImage(systemName: "square.stack")
            case .browse: image = UIImage(systemName: "bag")
            case .installed: image = UIImage(named: "MyApps") ?? UIImage(systemName: "square.grid.2x2")
            case .settings: image = UIImage(named: "Settings") ?? UIImage(systemName: "gearshape")
            case .favorites: image = UIImage(systemName: "heart.fill")
            }
            let template = image?.withRenderingMode(.alwaysTemplate)
            let item = UITabBarItem(title: page.rawValue, image: template, selectedImage: template)
            item.accessibilityIdentifier = "theme.preview.full.tab.\(page.key)"
            return item
        }

        func apply(to controller: UITabBarController, screen: ThemePreviewScreen,
                   appearance: ThemeExpandedAppearance, favoritesLayout: Bool,
                   inlineTitles: Bool, reduceTransparency: Bool) {
            let layoutChanged = lastFavoritesLayout != favoritesLayout
            if layoutChanged {
                // Match FavoritesTabPreference's phone orders. UIKit supplies
                // the genuine More screen for the sixth tab; no fake bar slots.
                let order: [ThemePreviewScreen] = favoritesLayout
                    ? [.sources, .browse, .installed, .favorites, .news, .settings]
                    : [.news, .sources, .browse, .installed, .settings]
                controller.setViewControllers(order.compactMap { navigation[$0] }, animated: false)
                #if !os(tvOS)
                controller.customizableViewControllers = []
                #endif
                lastFavoritesLayout = favoritesLayout
                lastSelection = nil
            }
            if layoutChanged || lastAppearance != appearance || lastInlineTitles != inlineTitles ||
                lastReduceTransparency != reduceTransparency {
                let interface = appearance.uiStyle
                controller.overrideUserInterfaceStyle = interface
                controller.view.backgroundColor = appearance.ui(.background)
                configureTabBar(controller.tabBar, appearance: appearance, opaque: reduceTransparency)
                // More is native UIKit as well; use the preview palette.
                #if !os(tvOS)
                configureNavigation(controller.moreNavigationController, appearance: appearance,
                                    inline: true, opaque: reduceTransparency)
                #endif
                for (page, host) in hosts {
                    host.rootView = ThemeExpandedPage(screen: page, appearance: appearance,
                                                      reduceTransparency: reduceTransparency)
                    host.overrideUserInterfaceStyle = interface
                    host.view.backgroundColor = appearance.ui(.background)
                    guard let nav = navigation[page] else { continue }
                    configureNavigation(nav, appearance: appearance, inline: inlineTitles, opaque: reduceTransparency)
                    host.navigationItem.largeTitleDisplayMode = inlineTitles ? .never : .always
                    if page == .installed {
                        // Inline title shows the same readiness dot as the main app.
                        host.navigationItem.titleView = nav.inlineMyAppsTitle(ink: appearance.titleInk)
                    }
                    nav.view.setNeedsLayout()
                }
                lastAppearance = appearance
                lastInlineTitles = inlineTitles
                lastReduceTransparency = reduceTransparency
            }

            if lastSelection != screen {
                let target = !favoritesLayout && screen == .favorites ? .browse : screen
                if let nav = navigation[target], controller.viewControllers?.contains(where: { $0 === nav }) == true {
                    controller.selectedViewController = nav
                }
                lastSelection = screen
            }
        }

        private func configureNavigation(_ nav: UINavigationController, appearance: ThemeExpandedAppearance,
                                         inline: Bool, opaque: Bool) {
            let bar = nav.navigationBar
            nav.overrideUserInterfaceStyle = appearance.uiStyle
            nav.view.backgroundColor = appearance.ui(.background)
            #if !os(tvOS)
            bar.prefersLargeTitles = !inline
            #endif
            let chrome = UINavigationBarAppearance()
            let solid = opaque || appearance.glassStyle == .opaque
            if solid { chrome.configureWithOpaqueBackground() } else { chrome.configureWithDefaultBackground() }
            chrome.backgroundColor = appearance.ui(.navigation).withAlphaComponent(solid ? 1 : CGFloat(appearance.tint))
            if solid { chrome.backgroundEffect = nil }
            chrome.shadowColor = appearance.ui(.separator)
            chrome.titleTextAttributes[.foregroundColor] = appearance.titleInk
            #if !os(tvOS)
            chrome.largeTitleTextAttributes[.foregroundColor] = appearance.titleInk
            bar.scrollEdgeAppearance = chrome
            bar.compactAppearance = chrome
            bar.compactScrollEdgeAppearance = chrome
            #endif
            bar.standardAppearance = chrome
            bar.tintColor = appearance.ui(.primary)
        }

        private func configureTabBar(_ bar: UITabBar, appearance: ThemeExpandedAppearance, opaque: Bool) {
            bar.tintColor = appearance.ui(.primary)
            #if !os(tvOS)
            let chrome = UITabBarAppearance()
            let solid = opaque || appearance.glassStyle == .opaque
            if solid { chrome.configureWithOpaqueBackground() } else { chrome.configureWithDefaultBackground() }
            chrome.backgroundColor = appearance.ui(.navigation).withAlphaComponent(solid ? 1 : CGFloat(appearance.tint))
            if solid { chrome.backgroundEffect = nil }
            chrome.shadowColor = appearance.ui(.separator)
            bar.unselectedItemTintColor = appearance.ui(.secondaryText)
            for states in [chrome.stackedLayoutAppearance, chrome.inlineLayoutAppearance, chrome.compactInlineLayoutAppearance] {
                states.normal.iconColor = appearance.ui(.secondaryText)
                states.normal.titleTextAttributes = [.foregroundColor: appearance.ui(.secondaryText)]
                states.selected.iconColor = appearance.ui(.primary)
                states.selected.titleTextAttributes = [.foregroundColor: appearance.ui(.primary)]
            }
            bar.standardAppearance = chrome
            bar.scrollEdgeAppearance = chrome
            #endif
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            // More's own list and navigation are intentionally left to UIKit.
            guard let page = navigation.first(where: { $0.value === viewController })?.key else { return }
            lastSelection = page
            if selection.wrappedValue != page { selection.wrappedValue = page }
        }
    }
}

// Readiness dot is preview-only. Native nav bar owns its large title; use
// public bounds/layout margins rather than inspecting private title subviews.
private final class ThemeExpandedNavigationController: UINavigationController {
    var sampleScreen: ThemePreviewScreen = .browse
    private let readinessDot = UIView()

    func inlineMyAppsTitle(ink: UIColor) -> UIView {
        let label = UILabel()
        label.text = "My Apps"; label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.textColor = ink
        let dot = UIView()
        dot.backgroundColor = .systemGreen; dot.layer.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 6),
                                     dot.heightAnchor.constraint(equalToConstant: 6)])
        let stack = UIStackView(arrangedSubviews: [label, dot])
        stack.axis = .horizontal; stack.alignment = .top; stack.spacing = 3
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = "My Apps, sample ready"
        return stack
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        #if !os(tvOS)
        let bar = navigationBar
        let showDot = sampleScreen == .installed && bar.prefersLargeTitles && bar.bounds.height >= 76
        if !showDot { readinessDot.isHidden = true; return }
        if readinessDot.superview !== bar {
            readinessDot.backgroundColor = .systemGreen; readinessDot.layer.cornerRadius = 3.5
            readinessDot.isUserInteractionEnabled = false
            readinessDot.isAccessibilityElement = true
            readinessDot.accessibilityLabel = "Sample ready"
            bar.addSubview(readinessDot)
        }
        let font = UIFont.systemFont(ofSize: 34, weight: .bold)
        let titleWidth = ("My Apps" as NSString).size(withAttributes: [.font:font]).width
        let leading = max(20, bar.layoutMargins.left)
        let x = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? bar.bounds.width - leading - titleWidth - 7
            : leading + titleWidth - 2
        readinessDot.frame = CGRect(x: x, y: bar.bounds.height - 39, width: 7, height: 7)
        readinessDot.isHidden = false
        #endif
    }
}

private struct ThemeExpandedPage: View {
    let screen: ThemePreviewScreen
    let appearance: ThemeExpandedAppearance
    let reduceTransparency: Bool

    private func c(_ role: ThemeColorRole) -> Color { appearance.color(role) }

    var body: some View {
        Group {
            if screen == .settings {
                ThemeExpandedSettingsTable(appearance: appearance)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        switch screen {
                        case .browse: browsePage
                        case .installed: myAppsPage
                        case .sources: sourcesPage
                        case .news: newsPage
                        case .favorites: favoritesPage
                        case .settings: EmptyView()
                        }
                    }
                    .padding(.horizontal, screen == .news ? 4 : 20)
                    .padding(.top, 8).padding(.bottom, 24)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(c(.background).ignoresSafeArea())
        .foregroundColor(c(.text))
        .tint(c(.primary))
        .environment(\.colorScheme, appearance.dark ? .dark : .light)
        .accessibilityIdentifier("theme.preview.full.page.\(screen.key)")
    }

    private let sideStore = ThemeDemoApp(id: "sidestore", name: "SideStore", subtitle: "SideStore Team",
                                        icon: "App", action: .free, favorite: true)
    private let utilities = ThemeDemoApp(id: "utilities", name: "Sample Utilities", subtitle: "Utilities",
                                         icon: "Toxic", action: .free)
    private let player = ThemeDemoApp(id: "player", name: "Sample Player", subtitle: "Entertainment",
                                      icon: "Galaxy", action: .free, favorite: true)

    private func banner(_ app: ThemeDemoApp, on page: ThemePreviewScreen, heart: Bool = false) -> some View {
        HStack(spacing: 0) {
            ThemeBannerSample(screen: page, palette: appearance.palette, dark: appearance.dark,
                              style: appearance.glassStyle, opacity: appearance.tint,
                              opaque: reduceTransparency, demo: app)
                .frame(maxWidth: .infinity)
                .frame(height: 88)
                .clipped()
                .id(app.id + "-" + page.key)
            if heart {
                Image(systemName: app.favorite ? "heart.fill" : "heart")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(app.favorite ? c(.primary) : c(.secondaryText))
                    .frame(width: 44, height: 88)
                    .accessibilityLabel(app.favorite ? "Sample favorite" : "Sample not favorited")
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            // Leave the real banner material visible; only the separate heart slot
            // needs an app-owned card backing.
            if heart { RoundedRectangle(cornerRadius: 22).fill(c(.card).opacity(appearance.tint)) }
        }
        .clipped()
    }

    private func heading(_ title: String, action: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let action { Text(action).font(.subheadline.weight(.medium)).foregroundColor(c(.primary)) }
        }
    }

    private var browsePage: some View {
        Group {
            VStack(alignment: .leading, spacing: 10) {
                ThemeExpandedSearchField(appearance: appearance, placeholder: "Search")
                    .frame(height: 45)
                heading("Recently Updated")
                banner(sideStore, on: .browse, heart: true)
                banner(utilities, on: .browse, heart: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                heading("Categories")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    category("Games", symbol: "gamecontroller.fill", tint: .systemBlue)
                    category("Entertainment", symbol: "play.rectangle.fill", tint: .systemPurple)
                    category("Utilities", symbol: "gearshape.fill", tint: .systemOrange)
                    category("Lifestyle", symbol: "sparkles", tint: .systemTeal)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                heading("Featured Apps")
                HStack(spacing: 8) {
                    Image("App").resizable().frame(width: 26, height: 26).clipShape(Circle())
                    Text("SideStore Source").font(.headline)
                    Spacer()
                    Text("See All").font(.subheadline).foregroundColor(c(.primary))
                }
                banner(player, on: .browse, heart: true)
                Text("Sample app description").font(.subheadline).foregroundColor(c(.secondaryText))
                HStack(spacing: 10) {
                    artworkTile("Galaxy")
                    artworkTile("Aurora")
                }
            }
        }
    }

    private func category(_ title: String, symbol: String, tint: UIColor) -> some View {
        ThemeExpandedCategory(title: title, symbol: symbol, tint: tint)
            .frame(height: 90)
            .accessibilityLabel(title)
    }

    private func artworkTile(_ icon: String) -> some View {
        Image(icon).resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity)
    }

    private var myAppsPage: some View {
        Group {
            VStack(alignment: .leading, spacing: 10) {
                Text("No Updates Available").font(.headline)
                    .foregroundColor(c(.text))
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
                    .modifier(ThemeGlassControlSample(style: appearance.glassStyle, tint: c(.card),
                                                      strength: appearance.tint, reduceTransparency: reduceTransparency))
                ThemeExpandedInstalledHeader(title: "Active", action: "Refresh All", appearance: appearance)
                    .frame(height: 44)
                banner(ThemeDemoApp(id: "active1", name: "SideStore", subtitle: "0.7.0",
                                    icon: "App", action: .healthy), on: .installed)
                banner(ThemeDemoApp(id: "active2", name: "Sample Player", subtitle: "1.2",
                                    icon: "Galaxy", action: .warning), on: .installed)
                banner(ThemeDemoApp(id: "active3", name: "Sample Utilities", subtitle: "1.0",
                                    icon: "Toxic", action: .expired), on: .installed)
                HStack {
                    Text("Refreshing apps").font(.caption).foregroundColor(c(.secondaryText))
                    ProgressView(value: 0.65).tint(c(.primary))
                    Text("65%").font(.caption.monospacedDigit()).foregroundColor(c(.secondaryText))
                }.padding(.vertical, 3)
                HStack {
                    Spacer()
                    Text("View App IDs").font(.subheadline).foregroundColor(c(.primary))
                    Spacer()
                }.padding(.top, 8)
            }
            VStack(alignment: .leading, spacing: 10) {
                ThemeExpandedInstalledHeader(title: "Inactive", action: "?", appearance: appearance)
                    .frame(height: 44)
                banner(ThemeDemoApp(id: "inactive1", name: "Sample Tools", subtitle: "1.0",
                                    icon: "CyberCircuit", action: .activate), on: .installed)
            }
        }
    }

    private var sourcesPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            banner(ThemeDemoApp(id: "s1", name: "SideStore Source", subtitle: "Last Updated: Today",
                                icon: "App", action: .none), on: .sources)
            banner(ThemeDemoApp(id: "s2", name: "Sample Utilities Source", subtitle: "Last Updated: Yesterday",
                                icon: "Toxic", action: .none), on: .sources)
            banner(ThemeDemoApp(id: "s3", name: "Sample Games Source", subtitle: "Last Updated: Today",
                                icon: "Galaxy", action: .none), on: .sources)
            Text("View Recommended Sources").font(.body.weight(.medium))
                .foregroundColor(c(.primary)).frame(maxWidth: .infinity).padding(.vertical, 12)
        }
    }

    private var newsPage: some View {
        Group {
            VStack(spacing: 8) {
                ThemeExpandedNewsCard(appearance: appearance, articleTitle: "SideStore updates",
                                      caption: "Explore what's new in this sample release.",
                                      artworkName: "Galaxy", publisherTintHex: "#304D9F")
                    .aspectRatio(1.08, contentMode: .fit)
                banner(sideStore, on: .browse).padding(.horizontal, 16)
            }
            VStack(spacing: 8) {
                ThemeExpandedNewsCard(appearance: appearance, articleTitle: "Discover new apps",
                                      caption: "Find useful apps and explore your sources.",
                                      artworkName: "Aurora", publisherTintHex: "#206C59")
                    .aspectRatio(1.08, contentMode: .fit)
                banner(player, on: .browse).padding(.horizontal, 16)
            }
        }
    }

    private var favoritesPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            ThemeExpandedSearchField(appearance: appearance, placeholder: "Search Favorites")
                .frame(height: 45)
            banner(sideStore, on: .favorites, heart: true)
            banner(player, on: .favorites, heart: true)
        }
    }
}

private struct ThemeExpandedSearchField: UIViewRepresentable {
    let appearance: ThemeExpandedAppearance
    let placeholder: String

    func makeUIView(context: Context) -> UISearchBar {
        let field = UISearchBar()
        #if !os(tvOS)
        field.searchBarStyle = .minimal
        #endif
        field.isUserInteractionEnabled = false
        return field
    }

    @available(iOS 16.0, tvOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISearchBar, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 45
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ field: UISearchBar, context: Context) {
        field.overrideUserInterfaceStyle = appearance.uiStyle
        field.placeholder = placeholder
        field.tintColor = appearance.ui(.primary)
        #if !os(tvOS)
        field.searchTextField.backgroundColor = appearance.ui(.card)
        field.searchTextField.textColor = appearance.ui(.text)
        field.searchTextField.attributedPlaceholder = NSAttributedString(string: placeholder,
                                     attributes: [.foregroundColor: appearance.ui(.secondaryText)])
        #endif
    }
}

private struct ThemeExpandedCategory: UIViewRepresentable {
    let title: String
    let symbol: String
    let tint: UIColor

    func makeUIView(context: Context) -> LargeIconCollectionViewCell {
        LargeIconCollectionViewCell(frame: .zero)
    }

    @available(iOS 16.0, tvOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LargeIconCollectionViewCell, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 90
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ cell: LargeIconCollectionViewCell, context: Context) {
        cell.contentView.backgroundColor = tint
        cell.textLabel.text = title
        cell.imageView.image = UIImage(systemName: symbol)
        cell.isUserInteractionEnabled = false
    }
}

private struct ThemeExpandedInstalledHeader: UIViewRepresentable {
    let title: String
    let action: String
    let appearance: ThemeExpandedAppearance

    func makeUIView(context: Context) -> InstalledAppsCollectionHeaderView {
        InstalledAppsCollectionHeaderView(frame: .zero)
    }

    @available(iOS 16.0, tvOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: InstalledAppsCollectionHeaderView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 44
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ view: InstalledAppsCollectionHeaderView, context: Context) {
        view.layoutMargins = .zero // enclosing preview layout supplies actual 20pt margins
        view.textLabel.text = title
        view.textLabel.textColor = appearance.ui(.text)
        view.button.tintColor = appearance.ui(.primary)
        view.button.setTitle(action, for: .normal)
        view.isUserInteractionEnabled = false
    }
}

// Load the actual News cell nib with local artwork. Do not call its model
// configuration path; this deliberately cannot start image requests.
private struct ThemeExpandedNewsCard: UIViewRepresentable {
    let appearance: ThemeExpandedAppearance
    let articleTitle: String
    let caption: String
    let artworkName: String
    let publisherTintHex: String

    @MainActor
    final class Coordinator {
        var cell: NewsCollectionViewCell?
        var fallbackTitle: UILabel?
        var fallbackCaption: UILabel?
        var fallbackArtwork: UIImageView?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let bundle = Bundle(for: NewsCollectionViewCell.self)
        if bundle.url(forResource: "NewsCollectionViewCell", withExtension: "nib") != nil,
           let cell = UINib(nibName: "NewsCollectionViewCell", bundle: bundle)
            .instantiate(withOwner: nil, options: nil).first as? NewsCollectionViewCell {
            context.coordinator.cell = cell
            cell.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                cell.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                cell.topAnchor.constraint(equalTo: container.topAnchor),
                cell.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        } else {
            // Catalyst/TV layouts with no matching nib still remain readable.
            let title = UILabel(); title.font = .preferredFont(forTextStyle: .title2); title.numberOfLines = 2
            let sub = UILabel(); sub.font = .preferredFont(forTextStyle: .subheadline); sub.numberOfLines = 0
            let image = UIImageView(); image.contentMode = .scaleAspectFill; image.clipsToBounds = true
            let stack = UIStackView(arrangedSubviews: [title, sub, image])
            stack.axis = .vertical; stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
                stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
                stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20)
            ])
            context.coordinator.fallbackTitle = title
            context.coordinator.fallbackCaption = sub
            context.coordinator.fallbackArtwork = image
        }
        container.isUserInteractionEnabled = false
        container.clipsToBounds = true
        return container
    }

    @available(iOS 16.0, tvOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let height = proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 315
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ container: UIView, context: Context) {
        container.overrideUserInterfaceStyle = appearance.uiStyle
        let publisher = UIColor(hex: publisherTintHex) ?? .systemBlue
        let surface = appearance.classicNews ? publisher : appearance.ui(.card)
        let ink = appearance.classicNews ? UIColor.white : appearance.ui(.text)
        let quiet = appearance.classicNews ? UIColor.white.withAlphaComponent(0.75) : appearance.ui(.secondaryText)
        let stroke = appearance.newsBorders && !appearance.classicNews
        let image = UIImage(named: artworkName) ?? UIImage(named: "App")
        if let cell = context.coordinator.cell {
            cell.titleLabel.text = articleTitle
            cell.captionLabel.text = caption
            cell.titleLabel.textColor = ink
            cell.captionLabel.textColor = quiet
            cell.captionLabel.alpha = 1
            cell.imageView.image = image
            cell.imageView.contentMode = .scaleAspectFill
            cell.contentBackgroundView.backgroundColor = surface
            cell.contentBackgroundView.layer.borderColor = stroke ? publisher.cgColor : nil
            cell.contentBackgroundView.layer.borderWidth = stroke ? 1 : 0
        } else {
            container.backgroundColor = surface
            container.layer.cornerRadius = 30
            container.layer.borderColor = stroke ? publisher.cgColor : nil
            container.layer.borderWidth = stroke ? 1 : 0
            context.coordinator.fallbackTitle?.text = articleTitle
            context.coordinator.fallbackTitle?.textColor = ink
            context.coordinator.fallbackCaption?.text = caption
            context.coordinator.fallbackCaption?.textColor = quiet
            context.coordinator.fallbackArtwork?.image = image
        }
    }
}

// An actual inset-grouped UITableView matching the main Settings rows, but with
// fixed local values, no account/store/provisioning data, and inert controls.
private struct ThemeExpandedSettingsTable: UIViewRepresentable {
    let appearance: ThemeExpandedAppearance

    func makeCoordinator() -> Coordinator { Coordinator(appearance: appearance) }

    func makeUIView(context: Context) -> UITableView {
        #if os(tvOS)
        let table = UITableView(frame: .zero, style: .grouped)
        #else
        let table = UITableView(frame: .zero, style: .insetGrouped)
        #endif
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.allowsSelection = false
        table.rowHeight = max(51, UIFont.preferredFont(forTextStyle: .body).lineHeight + 24)
        table.estimatedRowHeight = 51
        return table
    }

    func updateUIView(_ table: UITableView, context: Context) {
        let coordinator = context.coordinator
        coordinator.appearance = appearance
        table.overrideUserInterfaceStyle = appearance.uiStyle
        table.backgroundColor = appearance.ui(.background)
        table.separatorColor = appearance.ui(.separator)
        table.rowHeight = max(51, UIFont.preferredFont(forTextStyle: .body).lineHeight + 24)
        table.tintColor = appearance.ui(.primary)
        // Only sample rows, never the real Settings table or its operations.
        table.reloadData()
    }

    @MainActor
    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var appearance: ThemeExpandedAppearance
        private struct Row {
            let title: String
            var toggle: Bool? = nil
            var navigates = true
        }
        private let sections: [(String, [Row])] = [
            ("Account", [Row(title: "Sign in with Apple ID")]),
            ("Support SideStore", [Row(title: "Support the team")]),
            ("General", [Row(title: "Change App Icon"), Row(title: "Favorites"),
                         Row(title: "Background Refresh", toggle: true),
                         Row(title: "Disable Idle Timeout", toggle: false),
                         Row(title: "Allow Siri To Refresh Apps…")]),
            ("Techy Things", [Row(title: "Health Check"), Row(title: "View Error Log"),
                              Row(title: "Storage Explorer"), Row(title: "Clear Data Cache…")]),
            ("Advanced", [Row(title: "Pairing File Management"), Row(title: "Anisette Servers"),
                          Row(title: "Connection Config"), Row(title: "Backup & Restore"),
                          Row(title: "User Customizations"), Row(title: "Developer Options")])
        ]

        init(appearance: ThemeExpandedAppearance) { self.appearance = appearance }

        func numberOfSections(in tableView: UITableView) -> Int { sections.count }
        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            sections[section].1.count
        }
        func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
            sections[section].0
        }
        func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
            (view as? UITableViewHeaderFooterView)?.textLabel?.textColor = appearance.ui(.secondaryText)
        }
        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "ThemeLocalSetting") ??
                UITableViewCell(style: .value1, reuseIdentifier: "ThemeLocalSetting")
            let row = sections[indexPath.section].1[indexPath.row]
            cell.backgroundColor = appearance.ui(.card)
            cell.textLabel?.text = row.title
            cell.textLabel?.textColor = appearance.ui(.text)
            cell.textLabel?.font = .preferredFont(forTextStyle: .body)
            cell.textLabel?.adjustsFontForContentSizeCategory = true
            cell.detailTextLabel?.text = nil
            cell.detailTextLabel?.textColor = appearance.ui(.secondaryText)
            cell.accessoryView = nil
            cell.accessoryType = row.navigates ? .disclosureIndicator : .none
            cell.selectionStyle = .none
            cell.tintColor = appearance.ui(.primary)
            if let enabled = row.toggle {
                cell.accessoryType = .none
                #if !os(tvOS)
                let control = UISwitch()
                control.isOn = enabled; control.onTintColor = appearance.ui(.primary)
                control.isUserInteractionEnabled = false
                control.accessibilityLabel = row.title
                cell.accessoryView = control
                #else
                cell.detailTextLabel?.text = enabled ? "On" : "Off"
                #endif
            }
            return cell
        }
    }
}

private func themeColor(_ hex: String) -> Color { Color(uiColor: UIColor(hex: hex) ?? .label) }

private func rgbHex(_ color: UIColor) -> String? {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard color.getRed(&r, green: &g, blue: &b, alpha: &a),
          r.isFinite, g.isFinite, b.isFinite else { return nil }
    func byte(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
    return ThemeRGB.normalized(String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b)))
}

// WCAG sRGB relative luminance, used only for the editor's recovery controls.
// The preview remains literal so a poor custom color pair is visible and fixable.
private func editorInk(_ foreground: String, on background: String) -> Color {
    if ThemeRGB.contrast(foreground, background) >= 4.5 { return themeColor(foreground) }
    return ThemeRGB.contrast("#000000", background) >= ThemeRGB.contrast("#FFFFFF", background) ? .black : .white
}

#if !os(tvOS)
private struct ThemeJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let value = configuration.file.regularFileContents, value.count <= ThemeConfiguration.maximumFileBytes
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
            let limit = ThemeConfiguration.maximumFileBytes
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
