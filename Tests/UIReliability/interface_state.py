"""Exercise shipping Console read/search model with ordinary temporary files."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[2]
log = (root / "SideStore/Views/Settings/TechyThings/ErrorLog/ConsoleLogView.swift").read_text()
my = (root / "AltStore/My Apps/MyAppsViewController.swift").read_text()
update = my.split("@IBAction func updateApp(",1)[1].split("@IBAction func sideloadApp",1)[0]
callback = update.split("AppManager.shared.update(installedApp",1)[1]
assert "reloadItems" not in callback and "indexPath" not in callback
assert "where cell.bundleIdentifier == selectedID" in callback
assert "cellForItem(at: indexPath) is NoUpdatesCollectionViewCell" in my
assert "[weak self] _ in self?.updatesDataSource.itemCount" in my
assert "cellConfigurationHandler = { (cell, installedApp, indexPath)" not in my
assert "guard token == readGate.generation, let result = result" in log
assert "while readGate.readAgain(token)" in log and "@StateObject private var viewModel" in log
model = log[log.index("enum LogSource:"):log.index("public struct ConsoleLogView: View")]
code = """
import Foundation
import Darwin
import Combine
enum WidgetLogManager { static let widgetLogURL: URL? = nil }
func debugLog(_ value: String) {}
""" + model + """
extension ConsoleLogViewModel {
    func stopWatcherForTest() { cancelFileWatchers() }
    func pollForTest() async { await reloadLogData(isInitial: false) }
}
@main struct Runner {
    @MainActor static func main() async throws {
        var gate = ConsoleReadGate()
        let stale = gate.begin()!
        for _ in 0..<100 { precondition(gate.begin() == nil) }
        precondition(gate.readAgain(stale))
        precondition(!gate.readAgain(stale))
        let prior = gate.begin()!
        gate.reset()
        let fresh = gate.begin()!
        precondition(prior != fresh && !gate.readAgain(prior))
        precondition(gate.begin() == nil)
        precondition(gate.readAgain(fresh) && !gate.readAgain(fresh))
        let range = ConsoleByteWindow.range(size: UInt64.max, offset: 1, initial: false, limit: 100)
        precondition(range.start == UInt64.max - 100 && range.truncated && range.reset)
        let shrink = ConsoleByteWindow.range(size: 50, offset: 100, initial: false, limit: 100)
        precondition(shrink.start == 0 && shrink.reset && !shrink.truncated)
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let a = folder.appendingPathComponent("console.log"), b = folder.appendingPathComponent("import.log")
        try Data("old source\\n".utf8).write(to: a)
        try Data("first\\nsecond match\\n".utf8).write(to: b)
        let model = ConsoleLogViewModel(logURL: a)
        model.stopWatcherForTest()
        model.setSource(.imported(url: b)); model.stopWatcherForTest()
        for _ in 0..<100 where model.logLines.count != 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(model.logLines == ["first","second match"])
        model.searchTerm = "match"
        precondition(model.searchResults == [1])
        let handle = try FileHandle(forWritingTo: b)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("third MATCH\\n".utf8))
        try handle.close()
        await model.pollForTest()
        precondition(model.logLines == ["first","second match","third MATCH"] && model.searchResults == [1,2])
        model.nextSearchResult()
        precondition(model.currentSearchIndex == 1)
        model.searchTerm = "second"
        precondition(model.currentSearchIndex == 0 && model.searchResults == [1])
        try Data("nil\\n".utf8).write(to: b)
        await model.pollForTest()
        precondition(model.logLines == ["nil"] && model.searchResults.isEmpty)
        await model.pollForTest()
        precondition(model.logLines == ["nil"])
        model.setSource(.console); model.stopWatcherForTest()
        for _ in 0..<100 where model.logLines != ["old source"] { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(model.searchTerm.isEmpty && model.searchResults.isEmpty && model.logLines == ["old source"])
        print("PASS: coalesced duplicate reads, stale-generation invalidation, bounded growing file, search across append/truncate and source replacement")

        // Start with an unterminated line and split a scalar between write notifications.
        func append(_ data: Data, to path: URL) throws {
            let handle = try FileHandle(forWritingTo: path)
            defer { try? handle.close() }
            _ = try handle.seekToEnd()
            try handle.write(contentsOf: data)
        }
        try Data("part".utf8).write(to: a)
        await model.pollForTest()
        precondition(model.logLines == ["part"])
        model.searchTerm = "partial"
        let scalar = Array("😀".utf8)
        try append(Data("ial ".utf8) + Data(scalar.prefix(2)), to: a)
        await model.pollForTest()
        precondition(model.logLines.count == 1 && model.searchResults == [0])
        try append(Data(scalar.suffix(2)) + Data([13]), to: a)
        await model.pollForTest()
        precondition(model.logLines == ["partial 😀"] && model.searchResults == [0])
        try append(Data([10]) + Data("more".utf8) + Data([0xE2,0x80]), to: a)
        await model.pollForTest()
        try append(Data([0xA8]) + Data("last".utf8), to: a)
        await model.pollForTest()
        precondition(model.logLines == ["partial 😀", "more", "last"])
        // In-place rewrite larger than the previous offset, with the same inode.
        let rewrite = try FileHandle(forWritingTo: a)
        let before = ConsoleFileIdentity(rewrite.fileDescriptor)
        try rewrite.truncate(atOffset: 0)
        try rewrite.seek(toOffset: 0)
        let replacement = String(repeating: "new ", count: 100)
        try rewrite.write(contentsOf: Data(replacement.utf8))
        precondition(ConsoleFileIdentity(rewrite.fileDescriptor) == before)
        try rewrite.close()
        await model.pollForTest()
        precondition(model.logLines == [replacement] && model.searchResults.isEmpty)
        print("PASS: split scalars and CRLF/Unicode newlines, partial row/search update, in-place rewrite")

        // Exercise actual vnode/directory notifications; do not manually poll.
        let watched = folder.appendingPathComponent("live.log")
        try Data("initial".utf8).write(to: watched)
        let live = ConsoleLogViewModel(logURL: watched)
        @MainActor func waitFor(_ expected: [String]) async throws {
            for _ in 0..<300 {
                if live.logLines == expected { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            fatalError("watcher did not publish expected source")
        }
        try await waitFor(["initial"])
        try Data("atomic replacement longer than original".utf8).write(to: watched, options: .atomic)
        try await waitFor(["atomic replacement longer than original"])
        let moved = folder.appendingPathComponent("moved.log")
        try FileManager.default.moveItem(at: watched, to: moved)
        try await Task.sleep(nanoseconds: 100_000_000)
        try Data("recreated".utf8).write(to: watched)
        try await waitFor(["recreated"])
        try append(Data(" and appended".utf8), to: watched)
        try await waitFor(["recreated and appended"])
        live.stopWatcherForTest()
        print("PASS: actual atomic file replacement, rename/recreate, and reattached watcher")
    }
}
"""
with tempfile.TemporaryDirectory() as d:
    source = Path(d) / "ConsoleState.swift"
    exe = Path(d) / "verify"
    source.write_text(code)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", str(source), "-o", str(exe)], check=True, timeout=90)
    subprocess.run([str(exe), d], check=True, timeout=25)
