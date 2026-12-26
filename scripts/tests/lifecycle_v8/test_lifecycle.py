#!/usr/bin/env python3
"""Compile production lifecycle methods with UI/discovery doubles. No live LAN or device."""
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[3]
def read(rel):
    return (root / rel).read_text()
def span(text, start, end):
    pos = text.index(start)
    return text[pos:text.index(end, pos)]
manager = read("SideStore/Core/Bonjour/BonjourDiscoveryManager.swift")
view = read("SideStore/Views/Settings/Advanced/NetworkDiscovery/BonjourDiscoveryViewModel.swift")
apps = read("AltStore/My Apps/MyAppsViewController.swift")
epoch = span(manager, "struct DiscoveryEpoch", "final class BonjourDiscoveryManager:")
resolution = span(manager, "    private func beginResolution(", "    func stopAll()").replace("    private func ", "    func ")
refresh = span(apps, "    func refresh(_ installedApps: [InstalledApp], completionHandler:", "\n}\n\nprivate extension MyAppsViewController")

# Error title formatting uses utilities from the iOS target, unrelated to the handoff.
refresh = refresh.replace("error?.localizedFailure ?? ", "")

# Verify platform entry points call the exact methods exercised below.
entry = span(manager, "    func resolveService(_ service:", "    private func beginResolution(")
assert entry.count("run: run,") == 3 and "self.resolutionTimedOut(run: run)" in entry
assert "let run = beginResolution(for: service, clearExisting: clearExisting)" in entry
assert "path.localEndpoint" not in entry
assert "self.failedResolution(.connection," in entry
delegates = span(manager, "    func netServiceDidResolveAddress(", "    // Helpers")
assert delegates.count("sender === self.resolvingNetService") == 2
assert "run: run," in delegates and "self.failedResolution(.netService," in delegates
assert "UInt16(exactly: sender.port)" in delegates
for lane in ["domainRun", "typeRun", "instanceRun"]:
    assert f"let run = manager.{lane}.current" in view
    assert f"self.manager.{lane}.contains(run)" in view
    assert f"{lane}.stop()" in manager
assert "timeoutTask" not in manager and all(f"{t}?.cancel()" in manager for t in ["typeTimeout", "instanceTimeout", "resolutionTimeout"])
assert manager.count("guard self.typeRun.contains(run)") >= 2
assert "browser === self.domainBrowser" in manager and "browser === self.typeBrowser" in manager
assert "self.instanceRun.contains(run)" in manager and "self.typeRun.contains(run)" in manager
assert "refreshControl.addTarget(self, action: #selector(MyAppsViewController.checkForUpdates(_:)), for: .valueChanged)" in apps
assert "guard !self.isRefreshingAllApps else { return }" in span(apps, "@IBAction func refreshAllApps(", "self.isRefreshingAllApps = true")
assert "private var refreshGroup:" not in apps
print("PASS: production resolver, deadline, callback identity, refresh registration and pull gesture wiring", flush=True)

fixtures = r'''
import Foundation
struct FakeInterface {
    enum Kind { case loopback, wifi }
    let type: Kind
}
struct DiscoveredService {
    let name: String
    let type: String
    let domain: String
    let interfaces: [FakeInterface] = []
}
struct ResolvedServiceInfo {
    let name: String; let type: String; let domain: String
    let hostname: String; let port: UInt16
    let addresses: [String]; let txtRecords: [(key: String, value: String)]
}
extension String { var strippingInterfaceScope: String { self } }
final class Transport {
    var pathUpdateHandler: (() -> Void)?
    var stateUpdateHandler: (() -> Void)?
    var delegate: AnyObject?
    func cancel() {}
    func stop() {}
}
final class Discovery {
    var resolutionRun = DiscoveryEpoch()
    var resolutionFailures = Set<ResolutionSource>()
    enum ResolutionSource: Hashable { case connection, netService }
    var resolutionTimeout: Task<Void, Never>?
    var activeConnection: Transport?
    var resolvingNetService: Transport?
    var currentResolvingService: DiscoveredService?
    var resolvedService: ResolvedServiceInfo?
    var isResolving = false
    var resolveError: String?
    static func resolveHostToIPs(_ host: String) -> [String] { [] }
    static func localInterfaceAddresses(matchingInterfaces interfaces: [FakeInterface]) -> [String] { [] }
'''
app_fixtures = r'''
final class InstalledApp {}
final class DatabaseManager {
    let persistentContainer = Container()
    final class Container { func newBackgroundContext() -> Int { 0 } }
    static let shared = DatabaseManager()
}
final class RefreshGroup {
    init(dbContext: Int) {}
    var completionHandler: (([String: Result<InstalledApp, Error>]) -> Void)?
}
final class ToastView {
    init(error: Error) {}
    init(text: String, detailText: String?, opensLog: Bool) {}
    var preferredDuration = 0.0
    func show(in controller: Controller) {}
}
final class AppManager {
    static let shared = AppManager()
    var onStart: ((RefreshGroup) -> Void)?
    func refresh(_ apps: [InstalledApp], presentingViewController: Controller, group: RefreshGroup) -> RefreshGroup {
        onStart?(group)
        return group
    }
}
final class Controller {
    var isRefreshingAllApps = false
    func reconfigureVisibleCells() {}
'''
checks = r'''
@main struct Checks {
    @MainActor static func wait(_ until: () -> Bool) async {
        for _ in 0..<1000 {
            if until() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        preconditionFailure("timed out waiting for expected completion")
    }
    @MainActor static func main() async {
        let d = Discovery()
        let a = DiscoveredService(name: "fixture", type: "_example._tcp", domain: "unit.invalid")
        let b = DiscoveredService(name: "fixture", type: "_other._tcp", domain: "unit.invalid")
        let first = d.beginResolution(for: a, clearExisting: true)
        d.finishResolution(run: first, service: a, hostname: "old", port: 51, addresses: ["192.0.2.1"], txtRecords: [])
        await wait { d.resolvedService?.port == 51 }
        precondition(!d.isResolving)
        let second = d.beginResolution(for: a, clearExisting: false)
        precondition(d.resolvedService?.port == 51 && d.isResolving)
        d.failedResolution(.connection, message: "one", run: second)
        d.failedResolution(.connection, message: "duplicate", run: second)
        d.resolutionTimedOut(run: first)
        precondition(d.isResolving && d.resolveError == nil)
        d.finishResolution(run: second, service: a, hostname: "new", port: 52, addresses: ["192.0.2.2"], txtRecords: [])
        await wait { d.resolvedService?.port == 52 }
        precondition(!d.isResolving)
        print("PASS: refreshing a cached service publishes its new data; one failed resolver does not cancel the other")

        let third = d.beginResolution(for: a, clearExisting: false)
        d.finishResolution(run: third, service: a, hostname: "late", port: 53, addresses: [], txtRecords: [])
        let fourth = d.beginResolution(for: b, clearExisting: false)
        precondition(d.resolvedService == nil)
        d.failedResolution(.connection, message: "old", run: third)
        d.resolutionTimedOut(run: third)
        d.finishResolution(run: fourth, service: b, hostname: "current", port: 54, addresses: [], txtRecords: [])
        await wait { !d.isResolving }
        precondition(d.resolvedService?.port == 54 && d.resolveError == nil)
        let fifth = d.beginResolution(for: b, clearExisting: false)
        d.failedResolution(.netService, message: "first", run: fifth)
        d.failedResolution(.connection, message: "both failed", run: fifth)
        precondition(d.resolveError == "both failed" && !d.isResolving && d.resolvedService == nil)
        let sixth = d.beginResolution(for: b, clearExisting: false)
        d.resolutionTimedOut(run: sixth)
        precondition(!d.isResolving && d.resolveError?.contains("timed out") == true)
        print("PASS: queued stale DNS, failure and deadline callbacks cannot replace the new selection; both-failed and timeout terminate")

        var scans = DiscoveryEpoch()
        let old = scans.begin()
        let new = scans.begin()
        if scans.contains(old) { scans.stop() }
        precondition(scans.contains(new))
        scans.stop()
        precondition(!scans.contains(new) && scans.current == nil)
        print("PASS: old scan stop cannot tear down replacement scan")

        let ui = Controller()
        var completed: [Int] = []
        AppManager.shared.onStart = { group in
            precondition(group.completionHandler != nil)
            group.completionHandler?(["already-busy": .failure(CancellationError())])
        }
        ui.refresh([InstalledApp()]) { results in
            MainActor.preconditionIsolated()
            precondition(results.count == 1)
            completed.append(0)
        }
        await wait { completed == [0] }
        ui.isRefreshingAllApps = true
        var groups: [RefreshGroup] = []
        AppManager.shared.onStart = { groups.append($0) }
        ui.refresh([InstalledApp()]) { _ in completed.append(1) }
        ui.refresh([InstalledApp()]) { _ in completed.append(2) }
        precondition(groups.count == 2 && groups[0] !== groups[1])
        groups[1].completionHandler?([:])
        groups[0].completionHandler?([:])
        await wait { completed == [0, 2, 1] }
        print("PASS: immediate reservation refusal delivers on main; overlapping refreshes keep their own completions")
    }
}
'''
with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    source = folder / "Audit.swift"
    binary = folder / "test"
    source.write_text("\n".join(["import Foundation", epoch, fixtures, resolution, "}", app_fixtures, refresh, "}", checks]))
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", str(source), "-o", str(binary)], check=True, timeout=120)
    subprocess.run([str(binary)], check=True, timeout=15)
