//
// FavoritesView.swift
// SideStore
//

import SwiftUI
@preconcurrency import UIKit
import Nuke
#if !os(tvOS)
import UniformTypeIdentifiers
#endif

private enum FavoritesFilter: String, CaseIterable, Identifiable {
    case all = "All", installed = "Installed", notInstalled = "Not installed", unavailable = "Unavailable"
    var id: Self { self }

    func includes(_ item: FavoriteCatalogSnapshot?) -> Bool {
        switch self {
        case .all: return true
        case .installed: return item?.installation.isInstalled == true
        case .notInstalled: return item?.installation == .notInstalled
        case .unavailable: return item.map { $0.availability != .available } ?? false
        }
    }
}

private struct FavoritesColors {
    let palette: ThemePalette

    func color(_ role: ThemeColorRole) -> Color { Color(uiColor: UIColor(hex: palette[role]) ?? .label) }
    private func readable(_ foreground: ThemeColorRole, on background: ThemeColorRole) -> Color {
        if ThemeRGB.contrast(palette[foreground], palette[background]) >= 4.5 { return color(foreground) }
        let bg = palette[background]
        let hex = ThemeRGB.contrast("#FFFFFF", bg) > ThemeRGB.contrast("#000000", bg) ? "#FFFFFF" : "#000000"
        return Color(uiColor: UIColor(hex: hex) ?? .label)
    }

    var background: Color { color(.background) }
    var card: Color { color(.card) }
    var ink: Color { readable(.text, on: .card) }
    var quiet: Color { readable(.secondaryText, on: .card) }
    var action: Color { readable(.primary, on: .card) }
    var rootInk: Color { readable(.text, on: .background) }
    var rootQuiet: Color { readable(.secondaryText, on: .background) }
}

private enum FavoriteNotice: Identifiable {
    case message(String)
    case remove(FavoriteKey, String)
    case merge(Data, Int)

    var id: String {
        switch self {
        case .message(let message): return message
        case .remove: return "remove"
        case .merge: return "merge"
        }
    }
}

@MainActor
struct FavoritesView: View {
    @ObservedObject private var manager = FavoritesManager.shared
    @ObservedObject private var theme = ThemeManager.shared
    @ObservedObject var catalog: FavoritesCatalog
    let onOpen: (FavoriteKey) -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var sortOrder = FavoriteSort.recent
    @State private var filter = FavoritesFilter.all
    @State private var notice: FavoriteNotice?
    #if !os(tvOS)
    @State private var showImporter = false
    @State private var showExporter = false
    @State private var exportDocument: FavoritesJSONDocument?
    @State private var importTask: Task<Void, Never>?
    #endif

    init(catalog: FavoritesCatalog, onOpen: @escaping (FavoriteKey) -> Void) {
        self.catalog = catalog
        self.onOpen = onOpen
    }

    private var colors: FavoritesColors {
        FavoritesColors(palette: theme.configuration.effectivePalette(dark: scheme == .dark))
    }

    var body: some View {
        let rows = manager.filteredRecords(query: query, sort: sortOrder).filter { filter.includes(catalog.snapshots[$0.id]) }

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                controls
                if let error = manager.loadError {
                    information(title: "Favorites storage", message: error.localizedDescription, symbol: "exclamationmark.triangle")
                    SwiftUI.Button("Retry loading favorites") { manager.reload(); catalog.refresh(force: true) }
                        .buttonStyle(.bordered)
                }
                if let error = catalog.errorMessage {
                    information(title: "Unable to check the local catalog", message: error, symbol: "exclamationmark.triangle")
                }
                if manager.records.isEmpty && manager.loadError == nil {
                    information(title: "Nothing saved yet", message: "Tap the heart on an app in Browse or in its details to save it here.", symbol: "heart")
                } else if rows.isEmpty {
                    information(title: "No matching favorites", message: catalog.isRefreshing ? "Checking availability in your sources…" : "Try a different search or filter.", symbol: "magnifyingglass")
                } else {
                    ForEach(rows) { record in
                        FavoriteRow(saved: record, live: catalog.snapshots[record.id], colors: colors,
                                    canRemove: manager.loadError == nil,
                                    onOpen: { onOpen(record.id) },
                                    onRemove: { notice = .remove(record.id, record.name) })
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 800)
            .frame(maxWidth: .infinity)
        }
        .background(colors.background.ignoresSafeArea())
        .tint(colors.color(.primary))
        .accessibilityIdentifier("favorites.list")
        .onReceive(NotificationCenter.default.publisher(for: FavoritesManager.changedNotification)) { _ in catalog.refresh() }
        .alert(item: $notice, content: alert)
        #if !os(tvOS)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): prepareImport(url)
            case .failure(let error): report(error)
            }
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .json,
                      defaultFilename: "SideStore Favorites") { result in
            exportDocument = nil
            if case .failure(let error) = result { report(error) }
        }
        .onDisappear { importTask?.cancel() }
        #endif
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(colors.quiet)
                TextField("Search favorites", text: $query)
                    .foregroundColor(colors.ink)
                    #if !os(tvOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                    .accessibilityIdentifier("favorites.search")
                if !query.isEmpty {
                    SwiftUI.Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .foregroundColor(colors.quiet)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(12)
            .background(colors.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Sort").foregroundColor(colors.ink)
                    Spacer()
                    Picker("Sort favorites", selection: $sortOrder) {
                        ForEach(FavoriteSort.allCases) { option in Text(option.title).tag(option) }
                    }
                    #if !os(tvOS)
                    .pickerStyle(.menu)
                    #endif
                    .tint(colors.action)
                    .accessibilityIdentifier("favorites.sort")
                }
                Divider().overlay(colors.color(.separator))
                HStack {
                    Text("Show").foregroundColor(colors.ink)
                    Spacer()
                    Picker("Filter favorites", selection: $filter) {
                        ForEach(FavoritesFilter.allCases) { option in Text(option.rawValue).tag(option) }
                    }
                    #if !os(tvOS)
                    .pickerStyle(.menu)
                    #endif
                    .tint(colors.action)
                    .accessibilityIdentifier("favorites.filter")
                }
            }
            .padding(12)
            .background(colors.card)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            #if !os(tvOS)
            HStack {
                SwiftUI.Button {
                    showImporter = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("favorites.import")
                SwiftUI.Button {
                    do {
                        exportDocument = FavoritesJSONDocument(data: try manager.exportFavorites())
                        showExporter = true
                    } catch { report(error) }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("favorites.export")
            }
            .buttonStyle(.bordered)
            .tint(colors.color(.primary))
            .disabled(manager.loadError != nil)
            #endif

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(manager.records.count) saved").font(.subheadline.weight(.semibold)).foregroundColor(colors.rootInk)
                    if catalog.isRefreshing {
                        Text("Checking local catalog…").font(.caption).foregroundColor(colors.rootQuiet)
                    } else if let date = catalog.lastChecked {
                        (Text("Local catalog checked ") + Text(date, style: .relative) + Text(" ago"))
                            .font(.caption).foregroundColor(colors.rootQuiet)
                    }
                }
                Spacer()
                if catalog.isRefreshing { ProgressView().accessibilityLabel("Checking favorites") }
                SwiftUI.Button {
                    catalog.refresh(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(minWidth: 40, minHeight: 44)
                }
                .accessibilityLabel("Check favorite availability")
                .accessibilityIdentifier("favorites.refresh")
            }
        }
    }

    private func information(title: String, message: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: symbol).font(.title2).foregroundColor(colors.action)
            Text(title).font(.headline).foregroundColor(colors.ink)
            Text(message).font(.subheadline).foregroundColor(colors.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func report(_ error: Error) {
        if !(error is CancellationError) { notice = .message(error.localizedDescription) }
    }

    private func alert(_ choice: FavoriteNotice) -> Alert {
        switch choice {
        case .message(let message):
            return Alert(title: Text("Favorites"), message: Text(message), dismissButton: .default(Text("OK")))
        case .remove(let key, let name):
            return Alert(title: Text("Remove favorite?"), message: Text("\(name) will be removed from your favorites. Its installation and source will not be changed."),
                         primaryButton: .destructive(Text("Remove")) {
                             do { try manager.remove(key); catalog.refresh() } catch { report(error) }
                         }, secondaryButton: .cancel())
        case .merge(let data, let count):
            return Alert(title: Text("Import favorites?"),
                         message: Text("This file was validated and contains \(count) new favorites. Existing favorites will be kept. Apps and sources will not be installed or added."),
                         primaryButton: .default(Text("Merge")) {
                             do {
                                 try manager.importFavorites(data)
                                 catalog.refresh(force: true)
                             } catch { report(error) }
                         }, secondaryButton: .cancel())
        }
    }

    #if !os(tvOS)
    private func prepareImport(_ url: URL) {
        importTask?.cancel()
        importTask = Task { @MainActor in
            do {
                let reader = Task.detached(priority: .userInitiated) { try readFavoritesFile(url) }
                let data = try await withTaskCancellationHandler(operation: { try await reader.value },
                                                                onCancel: { reader.cancel() })
                try Task.checkCancellation()
                let count = try manager.previewImport(data)
                if count == 0 {
                    notice = .message("All favorites in this file are already in your library.")
                } else {
                    notice = .merge(data, count)
                }
            } catch { report(error) }
        }
    }
    #endif
}

@MainActor
private struct FavoriteRow: View {
    let saved: FavoriteRecord
    let live: FavoriteCatalogSnapshot?
    let colors: FavoritesColors
    let canRemove: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void

    private var app: FavoriteRecord { live?.record ?? saved }
    private var available: Bool { live?.availability == .available }
    private var status: String {
        guard let live else { return "Saved · Availability not yet checked" }
        switch live.availability {
        case .missingSource: return "Saved · Source not added"
        case .unavailableApp: return "Saved · App unavailable from this source"
        case .available: return live.installation.title
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                // Imported/stale bookmark icons NEVER trigger a network
                // request. We only load an icon from the exact live catalog.
                FavoriteArtwork(url: live?.record?.iconURL, colors: colors)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name).font(.headline).foregroundColor(colors.ink)
                        .lineLimit(2)
                    Text(live?.sourceName ?? saved.sourceName).font(.subheadline).foregroundColor(colors.quiet)
                        .lineLimit(2)
                    Text(app.version.map { "Version \($0)" } ?? "Version unavailable")
                        .font(.caption).foregroundColor(colors.quiet)
                    Text(status).font(.caption.weight(.semibold)).foregroundColor(colors.ink)
                    if live?.sourceHasError == true {
                        Label("Source has a sync error; showing local data", systemImage: "exclamationmark.triangle")
                            .font(.caption2).foregroundColor(colors.quiet)
                    } else if let release = live?.releaseDate {
                        (Text("Release: ") + Text(release, style: .date))
                            .font(.caption2).foregroundColor(colors.quiet)
                    }
                }
                Spacer(minLength: 4)
                SwiftUI.Button(action: onRemove) {
                    Image(systemName: FavoriteHeartGlyph.symbolName(saved: true))
                        .symbolRenderingMode(.monochrome)
                        .foregroundColor(colors.action)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canRemove)
                .accessibilityLabel("Remove \(app.name) from favorites")
                .accessibilityValue(Text(FavoriteHeartGlyph.accessibilityValue(saved: true)))
                .accessibilityAddTraits(.isSelected)
                .accessibilityIdentifier("favorites.remove")
            }

            if available {
                SwiftUI.Button(action: onOpen) {
                    HStack {
                        Text(live?.installation.isInstalled == true ? "View Details" : "View & Install")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .foregroundColor(colors.action)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the source app details and its existing install controls.")
                .accessibilityIdentifier("favorites.openDetails")
            }
        }
        .padding(14)
        .background(colors.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(colors.color(.separator).opacity(0.6), lineWidth: 0.5))
    }
}

@MainActor
private struct FavoriteArtwork: View {
    let url: URL?
    let colors: FavoritesColors
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 13)
                .fill(colors.color(.secondary).opacity(0.12))
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app.dashed").font(.title2)
                    .foregroundColor(colors.quiet)
            }
        }
        .frame(width: 60, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url else { return }
            var request = ImageRequest(url: url)
            request.thumbnail = .init(maxPixelSize: 192)
            guard let loaded = try? await ImagePipeline.shared.image(for: request), !Task.isCancelled else { return }
            image = loaded
        }
    }
}

#if !os(tvOS)
private struct FavoritesJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= FavoritesManager.maximumFileBytes
        else { throw FavoritesError.tooLarge }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private func readFavoritesFile(_ url: URL) throws -> Data {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    try Task.checkCancellation()
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var fileResult: Result<Data, Error>?
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
        fileResult = Result {
            let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true else { throw FavoritesError.invalidDocument }
            let limit = FavoritesManager.maximumFileBytes
            if let size = info.fileSize, size > limit { throw FavoritesError.tooLarge }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var data = Data()
            while data.count <= limit {
                try Task.checkCancellation()
                let chunk = try handle.read(upToCount: min(16_384, limit + 1 - data.count))
                guard let chunk, !chunk.isEmpty else { break }
                data.append(chunk)
            }
            guard data.count <= limit else { throw FavoritesError.tooLarge }
            return data
        }
    }
    if let error = coordinationError { throw error }
    guard let fileResult else { throw FavoritesError.invalidDocument }
    return try fileResult.get()
}
#endif
