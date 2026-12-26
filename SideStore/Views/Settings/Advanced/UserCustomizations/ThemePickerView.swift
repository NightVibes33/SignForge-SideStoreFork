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
    @Environment(\.dynamicTypeSize) private var typeSize
    #if !os(tvOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var editDark = false
    @State private var hasChosenVariant = false
    @State private var screen: ThemePreviewScreen = .browse
    @State private var draftColors: [ThemeColorRole: ThemeColorDraft] = [:]
    @State private var colorEntryFocused: ThemeColorRole?
    @State private var paletteRevision = 0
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

    private var pinsPreview: Bool {
        #if os(tvOS)
        return false
        #else
        return !typeSize.isAccessibilitySize && verticalSizeClass != .compact
        #endif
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
            LazyVStack(alignment: .leading, spacing: 16,
                       pinnedViews: pinsPreview ? [.sectionHeaders] : []) {
                Section {
                    group("Appearance") { appearanceControls }
                    group("Palette") { paletteControls }
                    group("Icon palettes") { presetControls }
                    group("My themes") { libraryControls }
                } header: {
                    livePreview
                        .padding(.vertical, 4)
                        .background(backdrop)
                }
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
        .onChange(of: editDark) { _ in draftColors.removeAll(); colorEntryFocused = nil }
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
                         compactWhileEditing: colorEntryFocused != nil,
                         surface: surface, ink: ink, quietInk: quietInk, actionInk: actionInk,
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
                }, focusChanged: { focused in
                    if focused { colorEntryFocused = role }
                    else if colorEntryFocused == role { colorEntryFocused = nil }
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
        colorEntryFocused = nil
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
    let focusChanged: (Bool) -> Void
    let commit: (String) -> Bool
    @State private var draft: String
    @FocusState private var hexFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(role: ThemeColorRole, hex: String, ink: Color, quietInk: Color,
         actionInk: Color, preview: @escaping (String?) -> Void,
         focusChanged: @escaping (Bool) -> Void, commit: @escaping (String) -> Bool) {
        self.role = role; self.hex = hex; self.ink = ink; self.quietInk = quietInk
        self.actionInk = actionInk; self.preview = preview; self.focusChanged = focusChanged; self.commit = commit
        _draft = State(initialValue: hex)
    }

    private var normalized: String? { ThemeRGB.normalized(draft) }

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
        .onChange(of: hexFocused) { focusChanged($0) }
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
            .onSubmit { apply(); hexFocused = false }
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
    let compactWhileEditing: Bool
    let surface: Color
    let ink: Color
    let quietInk: Color
    let actionInk: Color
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
         compactWhileEditing: Bool,
         surface: Color, ink: Color, quietInk: Color, actionInk: Color,
         selectStyle: @escaping (ThemeGlassStyle) -> Void,
         commitTint: @escaping (Double) -> Void) {
        _screen = screen
        self.palette = palette; self.dark = dark; self.style = style
        self.committedTint = committedTint; self.newsBorders = newsBorders
        self.classicNews = classicNews; self.compactWhileEditing = compactWhileEditing; self.surface = surface
        self.ink = ink; self.quietInk = quietInk; self.actionInk = actionInk
        self.selectStyle = selectStyle; self.commitTint = commitTint
        _tintDraft = State(initialValue: committedTint)
    }

    private var isSolid: Bool { reduceTransparency || style == .opaque }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Live preview").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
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
                Text("\(dark ? "Dark" : "Light") preview • sample content, no app actions")
                    .font(.caption).foregroundColor(quietInk)
            }
            if !compactWhileEditing {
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

// Uses the real AppBannerView and PillButton (including the expiry countdown
// presentation). No StoreApp/Source/FavoriteRecord is provided to these views.
private struct ThemeBannerSample: UIViewRepresentable {
    let screen: ThemePreviewScreen
    let palette: ThemePalette
    let dark: Bool
    let style: ThemeGlassStyle
    let opacity: Double
    let opaque: Bool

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
        view.iconImageView.image = UIImage(named: "App")
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AppBannerView, context: Context) {
        let isSource = screen == .sources
        let uiStyle: UIUserInterfaceStyle = dark ? .dark : .light
        if view.overrideUserInterfaceStyle != uiStyle { view.overrideUserInterfaceStyle = uiStyle }
        if context.coordinator.lastLayout != screen {
            view.style = isSource ? .source : .app
            view.iconImageView.style = isSource ? .circular : .icon
            view.titleLabel.text = isSource ? "SideStore Source" : "SideStore"
            view.subtitleLabel.text = isSource ? "App source" : (screen == .installed ? "Installed" : "Utilities")
            view.buttonLabel.isHidden = screen != .installed
            view.buttonLabel.text = "Expires in"
            view.button.isHidden = isSource
            view.button.setTitle(screen == .installed ? "7 DAYS" : "FREE", for: .normal)
            context.coordinator.lastLayout = screen
        }

        let sampleAccent = UIColor(hex: palette[.primary])
        if view.tintColor != sampleAccent { view.tintColor = sampleAccent }
        view.titleLabel.textColor = UIColor(hex: palette[.text])
        view.subtitleLabel.textColor = UIColor(hex: palette[.secondaryText])
        view.buttonLabel.textColor = UIColor(hex: palette[.secondaryText])
        let sampleAction = UIColor(hex: palette[screen == .installed ? .healthyExpiry : .primary])
        if view.button.tintColor != sampleAction { view.button.tintColor = sampleAction }

        let solid = opaque || style == .opaque
        let painter = context.coordinator
        let card = UIColor(hex: palette[.card]) ?? .secondarySystemBackground
        view.backgroundColor = .clear
        view.backgroundEffectView.backgroundColor = UIColor(hex: palette[.background])
        // Avoid re-creating glass objects for every unrelated palette/preview update.
        // A drag affects only this local thumbnail and the preview controls.
        let changedEffect = painter.effectStyle != style || painter.effectColor != palette[.card] ||
            painter.effectOpacity != opacity || painter.effectDark != dark || painter.effectOpaque != solid
        if solid {
            view.backgroundEffectView.effect = nil
            view.backgroundEffectView.contentView.backgroundColor = card
        } else if #available(iOS 26.0, tvOS 26.0, *), style != .system {
            let desiredTint = card.withAlphaComponent(CGFloat(opacity))
            if changedEffect || (view.backgroundEffectView.effect as? UIGlassEffect)?.tintColor != desiredTint {
                let effect = UIGlassEffect(style: style == .clear ? .clear : .regular)
                effect.tintColor = desiredTint
                view.backgroundEffectView.effect = effect
            }
            view.backgroundEffectView.contentView.backgroundColor = .clear
        } else {
            #if os(tvOS)
            let blur: UIBlurEffect.Style = dark ? .dark : .light
            #else
            let blur: UIBlurEffect.Style = style == .clear
                ? (dark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
                : (dark ? .systemMaterialDark : .systemMaterialLight)
            #endif
            if painter.effectStyle != style || painter.effectDark != dark || painter.effectOpaque != solid ||
                !(view.backgroundEffectView.effect is UIBlurEffect) {
                view.backgroundEffectView.effect = UIBlurEffect(style: blur)
            }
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
                                Label("Favorites", systemImage: screen == .favorites ? "heart.fill" : "heart")
                                    .foregroundColor(screen == .favorites ? c(.primary) : c(.secondaryText))
                                    .font(.caption2)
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
                            Toggle("Notifications", isOn: .constant(true))
                                .labelsHidden().tint(c(.secondary))
                        }.padding(.horizontal, 9).padding(.vertical, 3)
                    }.font(.caption).background(c(.card)).cornerRadius(10)
                }
            }
            .padding(8)
            Rectangle().fill(c(.separator)).frame(height: 1)
            tabSample
        }
        .background(c(.background))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(c(.separator), lineWidth: 1))
        .environment(\.colorScheme, dark ? .dark : .light)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(screen.rawValue) style preview, \(dark ? "dark" : "light") palette")
        .accessibilityIdentifier("theme.preview.canvas")
    }

    private var navigationSample: some View {
        HStack(spacing: 8) {
            Text(screen.rawValue).font(.headline.bold()).foregroundColor(navInk)
                .lineLimit(1)
            Spacer()
            Image(systemName: screen == .settings ? "ellipsis" : "plus")
                .font(.subheadline.bold()).foregroundColor(editorInk(palette[.primary], on: palette[.navigation]))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .modifier(ThemeGlassControlSample(style: style, tint: c(.navigation), strength: opacity,
                                                  reduceTransparency: reduceTransparency))
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(c(.navigation))
    }

    @ViewBuilder
    private var banner: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image("App").resizable().frame(width: 36, height: 36).cornerRadius(8)
                    Text(screen == .sources ? "SideStore Source" : "SideStore").foregroundColor(c(.text)).font(.headline)
                }
                if screen != .sources {
                    previewAction(screen == .installed ? "7 DAYS" : "FREE",
                                  role: screen == .installed ? .healthyExpiry : .primary)
                }
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(c(.card)).cornerRadius(12)
        } else {
            ThemeBannerSample(screen: screen, palette: palette, dark: dark, style: style,
                              opacity: opacity, opaque: reduceTransparency)
                    .frame(height: 88)
                .id(screen)
                .accessibilityHidden(true)
        }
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
        HStack(spacing: 0) {
            if screen != .favorites { tabIcon(.news, symbol: "newspaper", selected: screen) }
            tabIcon(.sources, symbol: "square.stack", selected: screen)
            tabIcon(.browse, symbol: "bag", selected: screen)
            tabIcon(.installed, symbol: "square.grid.2x2", selected: screen)
            if screen == .favorites {
                tabIcon(.favorites, symbol: "heart.fill", selected: screen)
                Image(systemName: "ellipsis").font(.caption.bold())
                    .foregroundColor(c(.secondaryText)).frame(maxWidth: .infinity)
            } else { tabIcon(.settings, symbol: "gearshape", selected: screen) }
        }.padding(.horizontal, 7).padding(.vertical, 5)
            .modifier(ThemeGlassControlSample(style: style, tint: c(.navigation), strength: opacity,
                                              reduceTransparency: reduceTransparency))
            .padding(5)
            .background(c(.navigation))
    }

    private func tabIcon(_ tab: ThemePreviewScreen, symbol: String, selected: ThemePreviewScreen) -> some View {
        Image(systemName: symbol).font(.caption.bold())
            .foregroundColor(tab == selected ? c(.primary) : c(.secondaryText))
            .frame(maxWidth: .infinity)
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
            content.glassEffect((style == .clear ? Glass.clear : Glass.regular).tint(tint.opacity(strength)), in: Capsule())
        } else {
            content.background {
                Capsule().fill(style == .clear ? Material.ultraThin : Material.regular)
                    .overlay(Capsule().fill(tint.opacity(strength)))
            }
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
