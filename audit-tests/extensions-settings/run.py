"""Build small regression drivers from production source without requiring an Apple account."""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
def src(path):
    return (ROOT / path).read_text()

p = 'AltStore/Intents/App Intents/RefreshAllAppsIntent.swift'
intent = src(p)
models = src('SideStore/Widget/WidgetData/WidgetModels.swift')
logs = src('SideStore/Widget/WidgetData/WidgetLogManager.swift')
strings = src('AltStore/Extensions/String+Localization.swift')
manager = src('SideStore/Widget/WidgetData/WidgetDataManager.swift')
publisher = src('AltStore/Core/Model/WidgetDataManager+CoreData.swift')
prefs = src('AltStore/Core/Extensions/UserDefaults+AltStore.swift')
widget_intent = src('AltStore/Intents/App Intents/RefreshAllAppsWidgetIntent.swift')

swift = r'''
import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

extension FileManager {
    var documentsDirectory: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["FIXTURE_DIR"]!) }
    var altstoreSharedDirectory: URL? { documentsDirectory }
}

actor Gate {
    private var open = false
    private var waiter: CheckedContinuation<Void,Never>?
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() { open = true; waiter?.resume(); waiter = nil }
}

enum Sample: Error { case setup, worker, foreground }
func expect(_ error: Sample, _ work: () async throws -> Void) async throws {
    do { try await work(); fatalError("expected \(error)") }
    catch let result as Sample { precondition(error == result) }
}

@main struct Driver {
    static func main() async throws {
        try await expect(.setup) { try await RefreshIntentExecution.start { _ in throw Sample.setup } }
        try await expect(.worker) { try await RefreshIntentExecution.start { $0(.failure(Sample.worker)) } }
        try await RefreshIntentExecution.start { $0(.success(())) }

        let longDeadline: @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds: 10_000_000_000) }
        try await RefreshIntentExecution.run(refresh: {}, waitForDeadline: longDeadline,
            continueInForeground: { fatalError("fast refresh should not request foreground") })
        try await expect(.worker) {
            try await RefreshIntentExecution.run(refresh: { throw Sample.worker }, waitForDeadline: longDeadline,
                continueInForeground: { fatalError("failed refresh should not request foreground") })
        }
        let late = Gate()
        try await expect(.worker) {
            try await RefreshIntentExecution.run(refresh: { await late.wait(); throw Sample.worker },
                waitForDeadline: {}, continueInForeground: { await late.release() })
        }
        let ok = Gate()
        try await RefreshIntentExecution.run(refresh: { await ok.wait() }, waitForDeadline: {},
            continueInForeground: { await ok.release() })
        try await expect(.foreground) {
            try await RefreshIntentExecution.run(refresh: longDeadline, waitForDeadline: {},
                continueInForeground: { throw Sample.foreground })
        }

        func legacyHandle(_ handler: IntentHandler, _ intent: RefreshAllIntent) async -> RefreshAllIntentResponse {
            await withCheckedContinuation { cont in handler.handle(intent: intent) { cont.resume(returning: $0) } }
        }
        func legacyConfirm(_ handler: IntentHandler, _ intent: RefreshAllIntent) async -> RefreshAllIntentResponse {
            await withCheckedContinuation { cont in handler.confirm(intent: intent) { cont.resume(returning: $0) } }
        }
        AppManager.shared.mode = .failAtSetup
        do {
            let handler = IntentHandler(), id = RefreshAllIntent()
            let ready = await legacyConfirm(handler, id)
            let failed = await legacyHandle(handler, id)
            precondition(ready.code == .ready && failed.code == .failure)
        }
        AppManager.shared.mode = .success
        do {
            let handler = IntentHandler(), id = RefreshAllIntent()
            let succeeded = await legacyHandle(handler, id)
            precondition(succeeded.code == .success)
        }
        AppManager.shared.mode = .delayedFailure
        do {
            let handler = IntentHandler(), id = RefreshAllIntent()
            let pending = await legacyHandle(handler, id)
            precondition(pending.code == .inProgress)
            precondition(AppManager.shared.lastOperation?.presentsFinishedNotification == true)
        }

        let name = String(formatted: "%@ / %@", comment: "regression", "One", "Two")
        precondition(name == "One / Two")
        let reordered = String(formatted: "%2$@ then %1$@", comment: "regression", "A", "B")
        precondition(reordered == "B then A")
        let item = WidgetAppItem(name: "One", bundleIdentifier: "sample.one", expirationDate: Date(timeIntervalSince1970: 800000), refreshedDate: Date(timeIntervalSince1970: 100000), tintColorHex: nil)
        var changed = item
        changed.expirationDate.addTimeInterval(86400)
        precondition(changed != item)
        let snapshot = WidgetDataSnapshot(activeApps: [item], allApps: [item])
        precondition((try! JSONDecoder().decode(WidgetDataSnapshot.self, from: JSONEncoder().encode(snapshot))).activeApps == [item])
        let log = WidgetLogManager.widgetLogURL!
        do { try Data().write(to: log); let empty = try WidgetLogManager.rotateLog(); precondition(empty == nil) }
        let big = Data(repeating: 0x61, count: 200_001)
        try big.write(to: log)
        guard let first = try WidgetLogManager.rotateLog() else { fatalError("expected log") }
        let small = Data("second".utf8)
        try small.write(to: log)
        guard let second = try WidgetLogManager.rotateLog() else { fatalError("expected log") }
        let a = try Data(contentsOf: first), b = try Data(contentsOf: second)
        precondition(first != second && a == big && b == small)
        print("PASS: setup/callback errors; early, late and refused foreground refresh; two formats; snapshot equality/codec; archive rotation")
    }
}
'''
swift += '\n' + intent[intent.index('enum RefreshIntentExecution {'):]
swift += '\n' + models + '\n' + logs
swift += '\n' + strings[strings.index('public extension String {'):strings.index('public func systemLocalizedString')]

# These are narrow source-wiring guards; they do not substitute for exercising WidgetKit/Core Data on a device.
assert 'RefreshIntentExecution.start { finish in' in intent and 'RefreshIntentExecution.run(' in intent
assert 'try? AppManager.shared.backgroundRefresh' not in intent
assert '_ = try await self.intent.perform()' in widget_intent and 'catch' not in widget_intent
assert 'do {' in publisher and 'try? context.fetch' not in publisher and 'metadataMatches && icons.isEmpty' in publisher
assert 'guard writeSnapshot(snapshot) else { return }' in manager
legacy = src('AltStore/Intents/Legacy/IntentHandler.swift')
assert 'try? AppManager.shared.backgroundRefresh' not in legacy and 'isMinimuxerReady()' not in legacy
assert 'response.code != .ready' not in legacy and 'code: .inProgress' in legacy and 'context.perform' in legacy
hooks = prefs[prefs.index('func logSettingChange'):]; assert hooks.count('logSettingChange(key)') == 4
assert 'loggableSettingNames.contains(key)' in hooks and 'formatValueForLog' not in prefs and 'dictionaryRepresentation()' not in prefs

swift += r'''
final class RefreshAllIntent: NSObject {}
enum ResponseCode { case ready, inProgress, success, failure }
final class RefreshAllIntentResponse {
    let code: ResponseCode
    init(code: ResponseCode, userActivity: Any?) { self.code = code }
    static func failure(localizedDescription: String) -> RefreshAllIntentResponse { Self(code: .failure, userActivity: nil) }
}
protocol RefreshAllIntentHandling {}
final class FakeContext { func perform<T>(_ body: () -> T) async -> T { body() } }
final class FakeContainer { func newBackgroundContext() -> FakeContext { FakeContext() } }
final class DatabaseManager {
    static let shared = DatabaseManager()
    let persistentContainer = FakeContainer()
    func start() async throws {}
}
final class InstalledApp { static func fetchAppsForRefreshingAll(in context: FakeContext) -> [InstalledApp] { [] } }
final class BackgroundRefreshAppsOperation { var presentsFinishedNotification = false }
enum OperationError: Error { case noInstalledApps }
final class AppManager {
    enum Mode { case failAtSetup, success, delayedFailure }
    static let shared = AppManager()
    var mode: Mode = .success
    var lastOperation: BackgroundRefreshAppsOperation?
    func backgroundRefresh(_ apps: [InstalledApp], presentsNotifications: Bool, completionHandler: @escaping (Result<[String: Result<InstalledApp,Error>],Error>) -> Void) throws -> BackgroundRefreshAppsOperation {
        let op = BackgroundRefreshAppsOperation(); op.presentsFinishedNotification = presentsNotifications
        lastOperation = op
        switch mode {
        case .failAtSetup: throw Sample.setup
        case .success: completionHandler(.success([:]))
        case .delayedFailure: DispatchQueue.global().asyncAfter(deadline: .now()+8) { completionHandler(.failure(Sample.worker)) }
        }
        return op
    }
}
'''
swift += '\n' + legacy.replace('@preconcurrency import UIKit', '')
with tempfile.TemporaryDirectory() as root:
    folder = Path(root)
    input_file, exe = folder/'Regression.swift', folder/'regression'
    input_file.write_text(swift)
    subprocess.run(['swiftc', '-parse-as-library', str(input_file), '-o', str(exe)], check=True)
    subprocess.run([str(exe)], env=dict(os.environ, FIXTURE_DIR=root), check=True, timeout=20)
    for path in [
        p, 'AltStore/Intents/App Intents/RefreshAllAppsWidgetIntent.swift', 'AltStore/Intents/Legacy/IntentHandler.swift',
        'AltStore/Core/Extensions/UserDefaults+AltStore.swift', 'AltStore/Core/Model/WidgetDataManager+CoreData.swift',
        'SideStore/Core/tvOS/SideStoreTopShelfProvider.swift', 'SideStore/Widget/WidgetData/WidgetDataManager.swift'
    ]:
        subprocess.run(['swiftc', '-frontend', '-parse', str(ROOT/path)], check=True)
print("PASS: production wiring guards and Swift syntax parse")
