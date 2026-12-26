//
//  ConsoleLogView.swift
//  SideStore
//
//  Created by Magesh K on 29/12/24.
//  Copyright © 2024 SideStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import Darwin

enum LogSource: Equatable {
    case console
    case widget
    case imported(url: URL)
}

// MARK: - Console read coordination (Foundation only)
struct ConsoleReadGate {
    private(set) var generation = UUID()
    private var reading = false
    private var pending = false
    mutating func reset() { self = Self() }
    mutating func begin() -> UUID? {
        if reading { pending = true; return nil }
        reading = true
        return generation
    }
    mutating func readAgain(_ token: UUID) -> Bool {
        guard token == generation else { return false }
        if pending { pending = false; return true }
        reading = false
        return false
    }
}

enum ConsoleByteWindow {
    static func range(size: UInt64, offset: UInt64, initial: Bool, limit: UInt64) -> (start: UInt64, reset: Bool, truncated: Bool) {
        let reset = initial || size < offset
        let start = reset ? 0 : offset
        let truncated = size - start > limit
        return (truncated ? size - limit : start, reset || truncated, truncated)
    }
}
// Preserve split UTF-8 scalars and unfinished rows between append notifications.
struct ConsoleLineBuffer {
    private var tail = Data()

    mutating func append(_ data: Data, limit: Int) -> (replacesTail: Bool, lines: [String]) {
        let replacesTail = !tail.isEmpty
        var bytes = tail
        bytes.append(data)
        let boundary = Self.lastNewlineBoundary(in: bytes)
        let complete = bytes[..<boundary]
        // A single unbounded line must not defeat the read-size cap.
        tail = Data(bytes[boundary...].suffix(limit))
        var lines = String(decoding: complete, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        if !tail.isEmpty {
            lines.append(String(decoding: tail, as: UTF8.self))
        }
        return (replacesTail, lines)
    }

    // Search UTF-8 delimiters without decoding the still-incomplete tail. This
    // preserves Character.isNewline behavior (including NEL, LS and PS).
    private static func lastNewlineBoundary(in bytes: Data) -> Data.Index {
        var index = bytes.endIndex
        while index > bytes.startIndex {
            index -= 1
            switch bytes[index] {
            case 10, 11, 12, 13:
                return index + 1
            case 0x85 where index >= bytes.startIndex + 1 && bytes[index - 1] == 0xC2:
                return index + 1
            case 0xA8, 0xA9:
                if index >= bytes.startIndex + 2 && bytes[index - 1] == 0x80 && bytes[index - 2] == 0xE2 {
                    return index + 1
                }
            default:
                continue
            }
        }
        return bytes.startIndex
    }
}

struct ConsoleFileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init?(_ descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

// Device/inode identifies replacements; a short boundary sample detects in-place
// truncate-and-rewrite operations whose new file is already larger than the old offset.
struct ConsoleReadCursor {
    let identity: ConsoleFileIdentity
    let offset: UInt64
    let suffix: Data

    static let sampleSize = 64
}
// MARK: - End console read coordination

@MainActor
class ConsoleLogViewModel: ObservableObject {
    @Published var logLines: [String] = []
    @Published var activeSource: LogSource = .console
    @Published var importedURL: URL? = nil
    
    @Published var searchTerm: String = "" { didSet { performSearch() } }
    @Published var currentSearchIndex: Int = 0
    @Published var searchResults: [Int] = []  // Stores indices of matching lines
    
    private var readGate = ConsoleReadGate()
    private let safeSizeLimit: UInt64 = 15 * 1024 * 1024
    
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var watchedFileIdentity: ConsoleFileIdentity?
    let consoleLogURL: URL
    let widgetLogURL: URL
    private var currentSecurityScopedURL: URL?
    private var readCursor: ConsoleReadCursor?
    private var lineBuffer = ConsoleLineBuffer()
    
    var activeLogURL: URL {
        switch activeSource {
        case .console:
            return consoleLogURL
        case .widget:
            return widgetLogURL
        case .imported(let url):
            return url
        }
    }
    
    var activeHeaderTitle: String {
        switch activeSource {
        case .console:
            return "Console Log"
        case .widget:
            return "Widget Log"
        case .imported(let url):
            return url.lastPathComponent
        }
    }
    
    init(logURL: URL) {
        self.consoleLogURL = logURL
        
        self.widgetLogURL = WidgetLogManager.widgetLogURL
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("widget.log")
        
        startFileWatcher() // Start monitoring the initial log file for changes
        
        let token = readGate.generation
        Task { [weak self] in
            guard let self, token == self.readGate.generation else { return }
            await self.reloadLogData(isInitial: true)
        }
    }
    
    func setSource(_ source: LogSource) {
        guard activeSource != source else { return }
        activeSource = source
        resetAndReload()
    }
    
    func importLog(from url: URL) {
        // Access security-scoped resource if needed
        let opened = url.startAccessingSecurityScopedResource()
        currentSecurityScopedURL?.stopAccessingSecurityScopedResource()
        currentSecurityScopedURL = opened ? url : nil
        
        self.importedURL = url
        self.activeSource = .imported(url: url)
        resetAndReload()
    }
    
    func clearImportedLog() {
        if case .imported = activeSource {
            activeSource = .console
        }
        currentSecurityScopedURL?.stopAccessingSecurityScopedResource()
        currentSecurityScopedURL = nil
        importedURL = nil
        resetAndReload()
    }
    
    private func resetAndReload() {
        readGate.reset()
        cancelFileWatchers()
        readCursor = nil
        lineBuffer = ConsoleLineBuffer()
        logLines = []
        searchTerm = ""
        searchResults = []
        currentSearchIndex = 0
        
        startFileWatcher()
        let token = readGate.generation
        Task { [weak self] in
            guard let self, token == self.readGate.generation else { return }
            await self.reloadLogData(isInitial: true)
        }
    }
    
    private func startFileWatcher() {
        // A rename/delete can leave an FD observing the original inode forever.
        // Watch its containing directory as well so a recreated path is noticed.
        let parent = activeLogURL.deletingLastPathComponent()
        let descriptor = open(parent.path, O_EVTONLY)
        if descriptor != -1 {
            directoryWatcher = makeWatcher(descriptor: descriptor, directory: true)
        }
        refreshFileWatcher()
    }

    @discardableResult
    private func refreshFileWatcher() -> Bool {
        let descriptor = open(activeLogURL.path, O_EVTONLY)
        guard descriptor != -1 else {
            let changed = fileWatcher != nil
            fileWatcher?.cancel()
            fileWatcher = nil
            watchedFileIdentity = nil
            return changed
        }
        guard let identity = ConsoleFileIdentity(descriptor) else {
            close(descriptor)
            return false
        }
        guard identity != watchedFileIdentity || fileWatcher == nil else {
            close(descriptor)
            return false
        }
        fileWatcher?.cancel()
        watchedFileIdentity = identity
        fileWatcher = makeWatcher(descriptor: descriptor)
        return true
    }

    private func makeWatcher(descriptor: Int32, directory: Bool = false) -> DispatchSourceFileSystemObject {
        let queue = DispatchQueue(label: "com.sidestore.logWatcher", qos: .background)
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
            eventMask: [.write, .extend, .rename, .delete, .revoke], queue: queue)
        let token = readGate.generation
        watcher.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, token == self.readGate.generation else { return }
                let changed = self.refreshFileWatcher()
                // Ordinary activity in the containing directory is unrelated.
                guard !directory || changed else { return }
                await self.reloadLogData(isInitial: false)
            }
        }
        watcher.setCancelHandler { close(descriptor) }
        watcher.resume()
        return watcher
    }

    private func cancelFileWatchers() {
        fileWatcher?.cancel()
        directoryWatcher?.cancel()
        fileWatcher = nil
        directoryWatcher = nil
        watchedFileIdentity = nil
    }

    private func reloadLogData(isInitial: Bool) async {
        guard let token = readGate.begin() else { return }
        var initial = isInitial
        repeat {
            await readOnce(isInitial: initial, token: token)
            initial = false
        } while readGate.readAgain(token)
    }

    private func readOnce(isInitial: Bool, token: UUID) async {
        let targetURL = self.activeLogURL
        let previousCursor = self.readCursor
        let previousBuffer = self.lineBuffer
        let safeSizeLimit = self.safeSizeLimit

        let result = await Task.detached(priority: .userInitiated) {
            () -> (lines: [String], cursor: ConsoleReadCursor, buffer: ConsoleLineBuffer, isReset: Bool, replacesTail: Bool)? in
            do {
                let fileHandle = try FileHandle(forReadingFrom: targetURL)
                defer { try? fileHandle.close() }
                guard let identity = ConsoleFileIdentity(fileHandle.fileDescriptor) else { return nil }
                let currentSize = try fileHandle.seekToEnd()
                let lastReadOffset = previousCursor?.offset ?? 0
                var initial = isInitial || previousCursor?.identity != identity

                if !initial, let cursor = previousCursor, currentSize >= cursor.offset, !cursor.suffix.isEmpty {
                    try fileHandle.seek(toOffset: cursor.offset - UInt64(cursor.suffix.count))
                    let precedingBytes = try fileHandle.read(upToCount: cursor.suffix.count)
                    // Same inode, but a rotation/rewrite changed the old boundary.
                    initial = precedingBytes != cursor.suffix
                }

                let window = ConsoleByteWindow.range(size: currentSize, offset: lastReadOffset, initial: initial, limit: safeSizeLimit)
                if currentSize == window.start && !window.reset { return nil }

                try fileHandle.seek(toOffset: window.start)
                // Do not read past sampled EOF or advance past bytes actually read.
                let data = currentSize > window.start
                    ? (try fileHandle.read(upToCount: Int(currentSize - window.start)) ?? Data())
                    : Data()
                if data.isEmpty && !window.reset { return nil }

                var buffer = window.reset ? ConsoleLineBuffer() : previousBuffer
                let decoded = buffer.append(data, limit: Int(safeSizeLimit))
                var lines = decoded.lines
                if window.truncated {
                    let limit = ByteCountFormatter.string(fromByteCount: Int64(safeSizeLimit), countStyle: .file)
                    lines.insert("--- [File truncated: showing last \(limit) of log] ---", at: 0)
                }
                let sample: Data
                if data.count >= ConsoleReadCursor.sampleSize || window.reset {
                    sample = Data(data.suffix(ConsoleReadCursor.sampleSize))
                } else {
                    sample = Data(((previousCursor?.suffix ?? Data()) + data).suffix(ConsoleReadCursor.sampleSize))
                }
                let cursor = ConsoleReadCursor(identity: identity, offset: window.start + UInt64(data.count), suffix: sample)
                return (lines, cursor, buffer, window.reset, decoded.replacesTail)
            } catch {
                debugLog("Error reading log file at \(targetURL.path): \(error)")
                return nil
            }
        }.value

        guard token == readGate.generation, let result = result else { return }

        self.readCursor = result.cursor
        self.lineBuffer = result.buffer
        if result.isReset {
            self.logLines = result.lines
            performSearch()
        } else {
            if result.replacesTail && !logLines.isEmpty {
                self.logLines.removeLast()
            }
            let base = self.logLines.count
            self.logLines.append(contentsOf: result.lines)
            if !searchTerm.isEmpty {
                if result.replacesTail { self.searchResults.removeAll { $0 >= base } }
                self.searchResults += result.lines.indices.compactMap { result.lines[$0].localizedCaseInsensitiveContains(searchTerm) ? base + $0 : nil }
                currentSearchIndex = min(currentSearchIndex, max(0, searchResults.count - 1))
            }
        }
    }

    deinit {
        fileWatcher?.cancel()
        directoryWatcher?.cancel()
        currentSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }
    
    func performSearch() {
        currentSearchIndex = 0
        guard !searchTerm.isEmpty else { searchResults = []; return }
        searchResults = logLines.enumerated()
            .filter { $0.element.localizedCaseInsensitiveContains(searchTerm) }
            .map { $0.offset }
    }
    
    func nextSearchResult() {
        guard !searchResults.isEmpty else { return }
        currentSearchIndex = (currentSearchIndex + 1) % searchResults.count
    }
    
    func previousSearchResult() {
        guard !searchResults.isEmpty else { return }
        currentSearchIndex = (currentSearchIndex - 1 + searchResults.count) % searchResults.count
    }
}


public struct ConsoleLogView: View {
    
    @StateObject private var viewModel: ConsoleLogViewModel
    @State private var scrollToBottom: Bool = false  // State variable to trigger scroll
    @State private var searchBarState: Bool = false
    @FocusState private var isSearchFieldFocused: Bool
    
    @State private var scrollToIndex: Int?
    @State private var showTimestamp: Bool = false
    @State private var showShareSheet: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var fontSize: CGFloat = 12
    @State private var visibleIndices: Set<Int> = []
    @State private var showCopiedBanner: Bool = false
    #if os(tvOS)
    @State private var showTvMenu: Bool = false
    #endif
    
    private let resultHighlightColor = Color.orange
    private let resultHighlightOpacity = 0.5
    private let otherResultsColor = Color.yellow
    private let otherResultsOpacity = 0.3

    init(logURL: URL) {
        self._viewModel = StateObject(wrappedValue: ConsoleLogViewModel(logURL: logURL))
    }
    
    public var body: some View {
       VStack {
           
           // Custom Header Bar (similar to QuickLook's preview screen)
           HStack(spacing: 12) {
               Text(viewModel.activeHeaderTitle)
                   .font(.system(size: 22, weight: .semibold))
                   .foregroundColor(.white)
                   .lineLimit(1)
               Spacer()
               
               if(!searchBarState){
                   SwiftUI.Button(action: {
                       searchBarState.toggle()
                   }) {
                       Image(systemName: "magnifyingglass")
                           .foregroundColor(.white)
                           .imageScale(.large)
                   }
               }

                SwiftUI.Button(action: {
                    fontSize = max(6, fontSize - 1)
                }) {
                    Image(systemName: "minus")
                        .foregroundColor(.white)
                        .imageScale(.medium)
                }
                
                SwiftUI.Button(action: {
                    fontSize = min(30, fontSize + 1)
                }) {
                    Image(systemName: "plus")
                        .foregroundColor(.white)
                        .imageScale(.medium)
                }
                
                SwiftUI.Button(action: {
                    showTimestamp.toggle()
                }) {
                    Image(systemName: showTimestamp ? "clock.fill" : "clock")
                        .foregroundColor(.white)
                        .font(.system(size: 19))
                }

                SwiftUI.Button(action: {
                    #if !os(tvOS)
                    showShareSheet = true
                    #else
                    if let topVC = UIApplication.shared.topViewController() {
                        TVWebFileTransferManager.shared.startExport(fileURL: viewModel.activeLogURL, title: "Export Log", presentingVC: topVC)
                    }
                    #endif
                }) {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundColor(.white)
                        .font(.system(size: 19))
                }
                
                #if !os(tvOS)
                Menu {
                    SwiftUI.Button(action: {
                        viewModel.setSource(.console)
                    }) {
                        HStack {
                            Text("Console Log")
                            if viewModel.activeSource == .console {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    
                    SwiftUI.Button(action: {
                        viewModel.setSource(.widget)
                    }) {
                        HStack {
                            Text("Widget Log")
                            if viewModel.activeSource == .widget {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    
                    if let importedURL = viewModel.importedURL {
                        SwiftUI.Button(action: {
                            viewModel.setSource(.imported(url: importedURL))
                        }) {
                            HStack {
                                Text("Imported Log\n(\(importedURL.lastPathComponent))")
                                if case .imported = viewModel.activeSource {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    
                    Divider()
                    
                    if viewModel.importedURL == nil {
                        SwiftUI.Button(action: {
                            showFileImporter = true
                        }) {
                            Label("Import Log...", systemImage: "square.and.arrow.down")
                        }
                    } else {
                        SwiftUI.Button(role: .destructive, action: {
                            viewModel.clearImportedLog()
                        }) {
                            Label("Remove Imported", systemImage: "xmark.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundColor(.white)
                        .imageScale(.large)
                } primaryAction: {
                    scrollToBottom.toggle()
                }
                #else
                SwiftUI.Button(action: {
                    showTvMenu = true
                }) {
                    Image(systemName: "ellipsis")
                        .foregroundColor(.white)
                        .imageScale(.large)
                }
                #endif
           }
           .padding(15)
           .padding(.top, 5)
           .padding(.bottom, 2.5)
           .background(Color.black.opacity(0.9))
           .overlay(
               Rectangle()
                   .frame(height: 1)
                   .foregroundColor(Color.gray.opacity(0.2)), alignment: .bottom
           )

           if(searchBarState){
               // Search bar
              HStack {
                  Image(systemName: "magnifyingglass")
                      .foregroundColor(.gray)
                      .padding(.trailing, 4)

                   TextField("Search", text: $viewModel.searchTerm)
                       #if !os(tvOS)
                       .textFieldStyle(RoundedBorderTextFieldStyle())
                       #endif
                       #if !os(tvOS)
                       .keyboardShortcut("f", modifiers: .command) // Focus search field
                       #endif
                   
                   if !viewModel.searchTerm.isEmpty {
                       // Search navigation buttons
                       SwiftUI.Button(action: {
                           viewModel.previousSearchResult()
                           scrollToIndex = viewModel.searchResults[safe: viewModel.currentSearchIndex]
                       }) {
                           Image(systemName: "chevron.up")
                       }
                       #if !os(tvOS)
                       .keyboardShortcut(.return, modifiers: [.command, .shift])
                       #endif
                       .disabled(viewModel.searchResults.isEmpty)
                       
                       SwiftUI.Button(action: {
                           viewModel.nextSearchResult()
                           scrollToIndex = viewModel.searchResults[safe: viewModel.currentSearchIndex]
                       }) {
                           Image(systemName: "chevron.down")
                       }
                       #if !os(tvOS)
                       .keyboardShortcut(.return, modifiers: .command)
                       #endif
                       .disabled(viewModel.searchResults.isEmpty)

                       // Results counter
                       Text("\(viewModel.searchResults.isEmpty ? 0 : viewModel.currentSearchIndex + 1)/\(viewModel.searchResults.count)")
                           .foregroundColor(.gray)
                           .font(.caption)
                   }
                  
                  SwiftUI.Button(action: {
                      searchBarState.toggle()
                  }) {
                      Image(systemName: "xmark")
                  }
              }
              .padding(.horizontal, 15)
           }

           

           // Main Log Display (scrollable area)
            ScrollView(.vertical) {
                ScrollViewReader { proxy in
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(viewModel.logLines.indices, id: \.self) { index in
                            let line = viewModel.logLines[index]
                            let displayLine = showTimestamp ? line : stripTimestamp(from: line)
                             Text(displayLine)
                                 .font(.system(size: fontSize, design: .monospaced))
                                 .foregroundColor(.white)
                                 #if !os(tvOS)
                                 .textSelection(.enabled)
                                 #endif
                                .background(
                                    viewModel.searchResults.contains(index) ?
                                    otherResultsColor.opacity(otherResultsOpacity) : Color.clear
                                )
                                .background(
                                    viewModel.searchResults[safe: viewModel.currentSearchIndex] == index ?
                                    resultHighlightColor.opacity(resultHighlightOpacity) : Color.clear
                                )
                                .onAppear {
                                    visibleIndices.insert(index)
                                }
                                .onDisappear {
                                    visibleIndices.remove(index)
                                }
                        }
                    }
                    .onChange(of: scrollToIndex) { newIndex in
                        if let index = newIndex {
                            withAnimation {
                                proxy.scrollTo(index, anchor: .center)
                            }
                        }
                    }
                    .onChange(of: scrollToBottom) { _ in
                        viewModel.logLines.indices.last.map { last in
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
            }
        }
        .background(Color.black)  // Set background color to mimic QL's dark theme
        .edgesIgnoringSafeArea(.all)
        #if !os(tvOS)
        .sheet(isPresented: $showShareSheet) {
            ActivityViewController(activityItems: [viewModel.activeLogURL])
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText, .text, .data, UTType(filenameExtension: "log") ?? .plainText],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let selectedURL = urls.first else { return }
                viewModel.importLog(from: selectedURL)
            case .failure(let error):
                debugLog("Failed to select log file: \(error)")
            }
        }
        #else
        .confirmationDialog("Logs Menu", isPresented: $showTvMenu) {
            SwiftUI.Button("Console Log") { viewModel.setSource(.console) }
            SwiftUI.Button("Widget Log") { viewModel.setSource(.widget) }
            if let importedURL = viewModel.importedURL {
                SwiftUI.Button("Imported Log (\(importedURL.lastPathComponent))") { viewModel.setSource(.imported(url: importedURL)) }
            }
            if viewModel.importedURL == nil {
                SwiftUI.Button("Import Log...") {
                    if let topVC = UIApplication.shared.topViewController() {
                        TVWebFileTransferManager.shared.startImport(acceptedExtensions: ["log", "txt"], title: "Import Log File", presentingVC: topVC) { fileURL in
                            guard let fileURL = fileURL else { return }
                            viewModel.importLog(from: fileURL)
                        }
                    }
                }
            } else {
                SwiftUI.Button("Remove Imported", role: .destructive) { viewModel.clearImportedLog() }
            }
            SwiftUI.Button("Scroll to Bottom") { scrollToBottom.toggle() }
        }
        #endif
        .overlay(
            Group {
                if showCopiedBanner {
                    Text("Copied Visible Logs to Clipboard")
                        .font(.caption)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.gray.opacity(0.9))
                        .foregroundColor(.white)
                        .cornerRadius(20)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .padding(.top, 50)
                }
            },
            alignment: .top
        )
    }

    private func copyVisibleLogs() {
        let sortedIndices = visibleIndices.sorted()
        guard !sortedIndices.isEmpty else { return }
        let linesToCopy = sortedIndices.compactMap { idx -> String? in
            guard viewModel.logLines.indices.contains(idx) else { return nil }
            let line = viewModel.logLines[idx]
            return showTimestamp ? line : stripTimestamp(from: line)
        }
        let textToCopy = linesToCopy.joined(separator: "\n")
        #if !os(tvOS)
        UIPasteboard.general.string = textToCopy
        #endif
        withAnimation {
            showCopiedBanner = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation {
                showCopiedBanner = false
            }
        }
    }

    private static let timestampRegex = try? NSRegularExpression(
        pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\\.[0-9]{3} \\[[A-Z]\\]: ",
        options: []
    )

    private func stripTimestamp(from line: String) -> String {
        guard let regex = Self.timestampRegex else { return line }
        let range = NSRange(location: 0, length: line.utf16.count)
        if let match = regex.firstMatch(in: line, range: range) {
            let matchRange = Range(match.range, in: line)!
            return String(line[matchRange.upperBound...])
        }
        return line
    }
}

// Helper extension for safe array access
extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
