#!/usr/bin/env python3
"""Exercise the shipping transfer/delegate/lease and completion closure (no device or account)."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[3]
OPS = ROOT / "SideStore/Core/Operations"
dl = (OPS / "StandaloneOperations/DownloadAppOperation.swift").read_text()
sourceFetch = (OPS / "StandaloneOperations/FetchSourceOperation.swift").read_text()
sourceTransfer = sourceFetch[sourceFetch.index("final class SourceFetchTransfer:"):]
runner = (OPS / "PipelineRunner.swift").read_text()
base = (OPS / "AsyncOperation.swift").read_text()
manager = (ROOT / "AltStore/Managing Apps/AppManager.swift").read_text()

def between(text, start, end):
    pos = text.index(start)
    return text[pos:text.index(end, pos)]

# Scaffolding represents only unavailable UIKit/ORM/app types, not the transfer logic.
preamble = r"""
import Foundation
import CoreFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
func debugLog(_ s: String) {}
final class Counter: @unchecked Sendable {
    let lock = NSLock(); private var stored = 0
    var value: Int { lock.withLock { stored } }
    func bump() { lock.withLock { stored += 1 } }
}
enum OperationError: Error { case unknownResult }
enum Other: Error { case failed }
final class Group {
    var error: Error?
    var completionHandler: (([String: Result<Int, Error>]) -> Void)?
}
func assign(_ group: Group, completionHandler: @escaping (Result<Int, Error>) -> Void) {
"""
closure = between(runner, "        group.completionHandler = {", '        debugLog("[AppManager] performSingleOperation started')
host = """
}
final class Host: @unchecked Sendable {
    let progress = Progress(totalUnitCount: 100)
    private let session = URLSession(configuration: .ephemeral)
    private let transfers = DownloadCancellationSlot()
    let lock = NSLock(); private var stopped = false
    var isCancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true }; transfers.cancel() }
    func setProgress(_ count: Int64) { progress.completedUnitCount = count }
"""
check = between(dl, "    private func checkDownloadCancellation()", "    init(app:")
methods = between(dl, "    func downloadFile(from", "    private func downloadDependencies(")
methods = methods.replace("private func downloadDependencyFile(", "func downloadDependencyFile(")
lease = between(runner,"final class PipelineBackgroundLease","// MARK: - End pipeline completion boundary")
delegate = dl[dl.index("private final class DownloadProgressDelegate"):]
reserve = between(manager, "    func reserveProgress(for operation:", "    func getMappedError(")
registry = """
enum AppOperation {
    case install, update, reinstall, refresh, activate, deactivate, deleteApp, backup, restore, resign, removeApp, removeDeactivatedApp
}
final class Registry: @unchecked Sendable {
    private let progressLock = NSLock()
    private var installationProgress: [String:Progress] = [:]
    private var refreshProgress: [String:Progress] = [:]
""" + reserve + "}"


checks = r"""
@main struct Tests {
    static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(string: args[1])!, signals = URL(fileURLWithPath: args[2])
        func url(_ key: String) -> URL { root.appendingPathComponent(key) }
        func wait(_ key: String) async throws {
            for _ in 0..<400 {
                if FileManager.default.fileExists(atPath: signals.appendingPathComponent(key).path) { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            fatalError("server did not see \(key)")
        }

        let lease = PipelineBackgroundLease<Int>(); precondition(lease.register(37) == nil)
        let wins = Counter()
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            if let id = lease.takeForEnding() { precondition(id == 37); wins.bump() }
        }
        precondition(wins.value == 1)
        let early = PipelineBackgroundLease<Int>(); precondition(early.takeForEnding() == nil)
        precondition(early.register(51) == 51 && early.takeForEnding() == nil)
        print("PASS expiration before/after registration and 64 competing endings release one lease")

        var group: Group? = Group(); weak var probe = group
        let success = Counter(), missing = Counter()
        assign(group!) { result in
            switch result {
            case .success(9): success.bump()
            case .failure(let err) where err is Other: missing.bump()
            default: fatalError("unexpected completion result")
            }
        }
        group?.completionHandler?(["app": .success(9)])
        group?.error = Other.failed; group?.completionHandler?([:])
        group = nil
        precondition(probe == nil && success.value == 1 && missing.value == 1)
        print("PASS the exact production completion releases its group and delivers result/error")

        let registry = Registry(), claims = Counter()
        DispatchQueue.concurrentPerform(iterations: 96) { i in
            let op: AppOperation = i.isMultiple(of: 2) ? .update : .refresh
            if registry.reserveProgress(for: op, bundleID: "shared") != nil { claims.bump() }
        }
        precondition(claims.value == 1)
        let owner = registry.reserveProgress(for: .backup, bundleID: "another")!
        owner.cancel()
        precondition(registry.reserveProgress(for: .install, bundleID: "another") == nil)
        registry.releaseProgress(owner, forBundleID: "another")
        let newer = registry.reserveProgress(for: .install, bundleID: "another")!
        registry.releaseProgress(owner, forBundleID: "another")
        precondition(registry.reserveProgress(for: .refresh, bundleID: "another") == nil)
        registry.releaseProgress(newer, forBundleID: "another")
        precondition(registry.reserveProgress(for: .refresh, bundleID: "another") != nil)
        print("PASS 96 concurrent cross-category claims, independent IDs, cancelled predecessor and stale cleanup")

        let slot = DownloadCancellationSlot(), old = UUID(), next = UUID()
        let cancels = Counter()
        precondition(slot.install(old, cancel: { fatalError("old slot cancelled") }))
        slot.clear(old)
        precondition(slot.install(next, cancel: { cancels.bump(); slot.clear(next) }))
        slot.clear(old)
        DispatchQueue.concurrentPerform(iterations: 64) { _ in slot.cancel() }
        precondition(cancels.value == 1 && !slot.install(UUID(), cancel: {}))
        let pre = DownloadCancellationSlot(); pre.cancel()
        precondition(!pre.install(UUID(), cancel: {}))
        print("PASS cancellation latch, stale token, concurrent calls and callback reentrancy")

        let host = Host()
        let file = try await host.downloadFile(from: url("good"))
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try Data(contentsOf: file)
        precondition(bytes == Data("fixture".utf8) && host.progress.completedUnitCount == 75)
        do { _ = try await host.downloadFile(from: url("not-found")); fatalError("accepted 404") }
        catch let error as NSError { precondition(error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError) }

        let stopped = Host(); stopped.cancel()
        do { _ = try await stopped.downloadFile(from: url("should-not-run")); fatalError("pre-cancel started") }
        catch is CancellationError {}
        precondition(!FileManager.default.fileExists(atPath: signals.appendingPathComponent("should-not-run").path))

        let slow = Host()
        let a = Task { try await slow.downloadFile(from: url("slow-primary")) }
        try await wait("slow-primary"); a.cancel()
        do { _ = try await a.value; fatalError("task cancellation ignored") } catch is CancellationError {}
        let slow2 = Host()
        let b = Task { try await slow2.downloadDependencyFile(from: url("slow-dependency")) }
        try await wait("slow-dependency"); slow2.cancel()
        do { _ = try await b.value; fatalError("operation cancellation ignored") } catch is CancellationError {}
        print("PASS real loopback URLSession requests: 200/404, pre-start cancel, in-flight primary and dependency cancellation")
        let net = URLSession(configuration: .ephemeral)
        defer { net.invalidateAndCancel() }
        let feed = SourceFetchTransfer()
        let (bytes2, res2) = try await feed.data(for: URLRequest(url:url("good")), using:net)
        precondition(bytes2 == Data("fixture".utf8) && (res2 as? HTTPURLResponse)?.statusCode == 200)
        let never = SourceFetchTransfer()
        never.cancel()
        do { _ = try await never.data(for: URLRequest(url:url("pre-source")),using:net); fatalError("pre-cancel ignored") }
        catch is CancellationError {}
        precondition(!FileManager.default.fileExists(atPath: signals.appendingPathComponent("pre-source").path))
        for cancelTask in [true,false] {
            let ft = SourceFetchTransfer(), key = cancelTask ? "slow-source-task" : "slow-source-operation"
            let f = Task { try await ft.data(for: URLRequest(url:url(key)),using:net) }
            try await wait(key)
            let start = ProcessInfo.processInfo.systemUptime
            if cancelTask { f.cancel() } else { ft.cancel() }
            do { _ = try await f.value; fatalError("canceled source succeeded") } catch is CancellationError {}
            precondition(ProcessInfo.processInfo.systemUptime-start < 8, "did not interrupt active transport")
        }
        print("PASS real source HTTP, cancel before registration, active parent task cancel and explicit operation cancel")

    }
}
"""

assert "var isCancelled: Bool { lock.withLock { cancelled } }" in base
assert "lock.withLock { cancelled = true }" in base
assert "super.cancel()\n        self.transfers.cancel()" in dl
assert "try await downloadDependencyFile(from: dependency.downloadURL)" in dl
assert 'try await executeFetch(parentProgress: parentProgress)' in sourceFetch
assert 'self.transfer.cancel()' in between(sourceFetch, '    override func cancel()', '    override func execute(')
assert 'try await self.transfer.data(for: request, using: session)' in sourceFetch
assert 'try self.transfer.checkCancellation()\n            try childContext.save()' in sourceFetch
assert runner.count("backgroundLease.takeForEnding()") == 2
perform = between(runner, "    func perform(_ operations:", "    func performOperation(for")
assert perform.index("progress.reserveProgress(") < perform.index("await MainActor.run")
assert perform.index("releaseReservations()\n        await MainActor.run") < perform.index("group.completionHandler?")
assert "progress.set(nil," not in runner and "self.progress.set(progress" not in runner
assert "self.refreshProgress[bundleID] = nil" not in between(manager, "    func refreshProgress(for", "    func isActivelyManagingApp")

with tempfile.TemporaryDirectory() as temp:
    folder = Path(temp)
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            key = self.path.lstrip("/")
            if key not in {"good", "not-found", "should-not-run", "slow-primary", "slow-dependency", "pre-source", "slow-source-task", "slow-source-operation"}:
                self.send_error(400); return
            body = b"fixture"
            self.send_response(404 if key == "not-found" else 200)
            self.send_header("Content-Length", str(65536 if key.startswith("slow") else len(body)))
            self.end_headers()
            self.wfile.write(body)
            self.wfile.flush()
            (folder / key).touch()
            if key.startswith("slow"):
                threading.Event().wait(15)
        def log_message(self, *_): pass
    source = folder / "T.swift"
    source.write_text("\n".join([preamble, closure, host, check, methods, "}", lease, delegate, registry, sourceTransfer, checks]))
    binary = folder / "run"
    subprocess.run(["swiftc", "-parse-as-library", str(source), "-o", str(binary)], check=True, timeout=120)
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run([str(binary), f"http://127.0.0.1:{server.server_port}/", temp],
                           check=True, timeout=45)
        finally:
            server.shutdown()
