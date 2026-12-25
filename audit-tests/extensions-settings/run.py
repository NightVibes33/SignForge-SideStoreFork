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

        try await RefreshIntentExecution.start { finish in
            finish(.success(())); finish(.failure(Sample.worker)); throw Sample.setup
        }
        let startGate = Gate()
        let waiting = Task {
            try await RefreshIntentExecution.start { _ in Task { await startGate.release() } }
        }
        await startGate.wait()
        waiting.cancel()
        do { try await waiting.value; fatalError("waiting request wasn't cancelled") } catch is CancellationError {}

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

        let pendingRefresh = Gate()
        try await expect(.foreground) {
            try await RefreshIntentExecution.run(refresh: {
                try await RefreshIntentExecution.start { _ in Task { await pendingRefresh.release() } }
            }, waitForDeadline: { await pendingRefresh.wait() }, continueInForeground: { throw Sample.foreground })
        }

        func legacyHandle(_ handler: IntentHandler, _ intent: RefreshAllIntent) async -> RefreshAllIntentResponse {
            await withCheckedContinuation { cont in handler.handle(intent: intent) { cont.resume(returning: $0) } }
        }
        func legacyConfirm(_ handler: IntentHandler, _ intent: RefreshAllIntent) async -> RefreshAllIntentResponse {
            await withCheckedContinuation { cont in handler.confirm(intent: intent) { cont.resume(returning: $0) } }
        }
        // Readiness is not the execution phase. Cancelling after confirm must not
        // start the database or a refresh; also check the method wiring below.
        let confirmsBefore = AppManager.shared.callCount
        let confirmOnly = await legacyConfirm(IntentHandler(), RefreshAllIntent())
        precondition(confirmOnly.code == .ready && AppManager.shared.callCount == confirmsBefore)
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
            let before = AppManager.shared.callCount
            async let first = legacyHandle(handler, id)
            async let second = legacyHandle(handler, id)
            let both = await (first, second)
            precondition(both.0.code == .inProgress && both.1.code == .inProgress)
            precondition(AppManager.shared.callCount == before + 1)
            precondition(AppManager.shared.lastOperation?.presentsFinishedNotification == true)
        }

        let epoch = Date(timeIntervalSince1970: 86400 * 100)
        func day(_ offset: Int) -> Date { epoch.addingTimeInterval(Double(offset) * 86400) }
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        func relevance(_ offset: Int, _ refresh: Int = 0, _ expiry: Int = 2, _ last: Int = 4) -> Float {
            WidgetRelevancePolicy.score(on: day(offset), firstRefresh: day(refresh), firstExpiry: day(expiry), lastExpiry: day(last), calendar: utc)
        }
        precondition(relevance(0) > 0 && relevance(0) < relevance(1))
        precondition(relevance(2) == 1 && relevance(3) == 1 && relevance(5) == 0)
        precondition(relevance(0, 3, 2).isFinite && relevance(0, 3, 2) == 0)
        precondition(relevance(-2) == 0)

        // Simulate concurrent running-app callbacks and a shortcut handoff.
        let state = BackgroundRefreshState()
        state.presentsFinishedNotification = false
        DispatchQueue.concurrentPerform(iterations: 250) { index in
            state.recordRunning("bundle.\(index)")
            if index == 1 { state.presentsFinishedNotification = true }
            _ = state.runningApplications.count
        }
        precondition(state.runningApplications.count == 250 && state.presentsFinishedNotification)
        state.recordRunning("bundle.1")
        precondition(state.runningApplications.count == 250)

        let name = String(formatted: "%@ / %@", comment: "regression", "One", "Two")
        precondition(name == "One / Two")
        let reordered = String(formatted: "%2$@ then %1$@", comment: "regression", "A", "B")
        precondition(reordered == "B then A")
        let item = WidgetAppItem(name: "One", bundleIdentifier: "sample.one", expirationDate: Date(timeIntervalSince1970: 800000), refreshedDate: Date(timeIntervalSince1970: 100000), tintColorHex: nil)
        var changed = item
        changed.expirationDate.addTimeInterval(86400)
        precondition(changed != item)
        let order = WidgetPublicationOrder()
        let earlier = order.issue(), newer = order.issue(), newest = order.issue()
        var commits: [UInt64] = []
        order.commit(newest) { false } // No publication, do not poison previously fetched data.
        order.commit(newer) { commits.append(newer); return true }
        order.commit(earlier) { fatalError("stale publisher overwrote newer data") }
        order.commit(newer) { fatalError("duplicate publication") }
        order.commit(newest) { commits.append(newest); return true }
        precondition(commits == [newer, newest])
        let snapshot = WidgetDataSnapshot(activeApps: [item], allApps: [item])
        precondition((try! JSONDecoder().decode(WidgetDataSnapshot.self, from: JSONEncoder().encode(snapshot))).activeApps == [item])
        let manager = WidgetDataManager.shared
        let picture = UIImage(bytes: Data([1,2,3]))
        precondition(manager.readSnapshot() == nil)
        precondition(manager.publishWidgetData(activeItems: [item], allItems: [item], icons: [item.bundleIdentifier: picture]))
        precondition(manager.readSnapshot()?.activeApps == [item] && WidgetCenter.shared.reloads == 1)
        precondition(manager.loadCachedIcon(for: item.bundleIdentifier)?.pngData() == picture.pngData())
        precondition(manager.publishWidgetData(activeItems: [], allItems: []))
        precondition(manager.loadCachedIcon(for: item.bundleIdentifier) == nil)
        let json = FileManager.default.documentsDirectory.appendingPathComponent("widget_data.json")
        try Data("broken".utf8).write(to: json)
        precondition(manager.readSnapshot() == nil)
        try FileManager.default.removeItem(at: json)
        try FileManager.default.createDirectory(at: json, withIntermediateDirectories: false)
        let before = WidgetCenter.shared.reloads
        precondition(!manager.publishWidgetData(activeItems: [], allItems: []))
        precondition(WidgetCenter.shared.reloads == before)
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
timeline = src('AltWidget/Providers/AppsTimelineProvider.swift')
swift += '\n' + timeline[timeline.index('enum WidgetRelevancePolicy {'):]
swift += '\n' + models + '\n' + logs
swift += r'''
extension Bundle { var altstoreAppGroup: String? { nil } }
final class WidgetCenter {
    static let shared = WidgetCenter()
    var reloads = 0
    func reloadAllTimelines() { reloads += 1 }
}
public final class UIImage {
    private var data: Data
    init(bytes: Data) { data = bytes }
    init?(contentsOfFile: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: contentsOfFile)) else { return nil }
        self.data = data
    }
    func resizing(toFill: CGSize) -> UIImage? { self }
    func pngData() -> Data? { data }
}
'''
swift += '\n' + manager.replace('import UIKit', '').replace('import WidgetKit', '')
swift += '\n' + strings[strings.index('public extension String {'):strings.index('public func systemLocalizedString')]

# These are narrow source-wiring guards; they do not substitute for exercising WidgetKit/Core Data on a device.
assert 'RefreshIntentExecution.start { finish in' in intent and 'RefreshIntentExecution.run(' in intent
assert 'try? AppManager.shared.backgroundRefresh' not in intent
assert '_ = try await self.intent.perform()' in widget_intent and 'catch' not in widget_intent
assert 'do {' in publisher and 'try? context.fetch' not in publisher and 'metadataMatches && icons.isEmpty' in publisher
assert 'guard writeSnapshot(snapshot) else { return false }' in manager
legacy = src('AltStore/Intents/Legacy/IntentHandler.swift')
assert 'try? AppManager.shared.backgroundRefresh' not in legacy and 'isMinimuxerReady()' not in legacy
confirm = legacy.split('func confirm(', 1)[1].split('func handle(', 1)[0]
assert 'session(for:' not in confirm and 'AppManager' not in confirm and 'DatabaseManager' not in confirm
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
final class InstalledApp { let objectID = UUID(); static func fetchAppsForRefreshingAll(in context: FakeContext) -> [InstalledApp] { [] } }
final class BackgroundRefreshAppsOperation { var presentsFinishedNotification = false }
enum OperationError: Error { case noInstalledApps }
final class AppManager {
    enum Mode { case failAtSetup, success, delayedFailure }
    static let shared = AppManager()
    var mode: Mode = .success
    var lastOperation: BackgroundRefreshAppsOperation?
    private let countLock = NSLock()
    private var calls = 0
    var callCount: Int { countLock.withLock { calls } }
    func backgroundRefresh(_ apps: [UUID], presentsNotifications: Bool, completionHandler: @escaping (Result<[String: Result<InstalledApp,Error>],Error>) -> Void) throws -> BackgroundRefreshAppsOperation {
        countLock.withLock { calls += 1 }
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
background = src('SideStore/Core/Operations/StandaloneOperations/BackgroundRefreshAppsOperation.swift')
app_manager = src('AltStore/Managing Apps/AppManager.swift')
group = src('SideStore/Core/Operations/RefreshGroup.swift')
delegate = src('AltStore/AppDelegate.swift')
swift += '\n' + background[background.index('final class BackgroundRefreshState:'):]
for caller in (intent, legacy, delegate):
    assert '.map(\\.objectID)' in caller
    assert 'try AppManager.shared.backgroundRefresh(' in caller
assert 'dbBackgroundContext.existingObject(with: objectID)' in app_manager
assert app_manager.index('backgroundRefreshAppsOperation.presentsFinishedNotification = presentsNotifications') < app_manager.index('Task.detached {', app_manager.index('func backgroundRefresh('))
assert background.index('group.completionHandler =') < background.index('_ = AppManager.shared.refresh(apps')
assert 'lock.withLock { resultStorage }' in group
assert 'historyContext.performAndWait' in background and 'context.fetch(request).first' in background
# Compile AppManager.backgroundRefresh against a real in-memory Core Data store, but
# stub out the device operation. This exercises its queue/object-ID boundary without
# contacting a service or installing anything.
manager_begin = app_manager.index('    @discardableResult\n    func backgroundRefresh(')
manager_end = app_manager.index('\n}\n\nenum PackageType', manager_begin)
object_id_test = r'''
import Foundation
import CoreData

@objc(AuditInstalledApp)
final class InstalledApp: NSManagedObject {
    @NSManaged var marker: String
}

enum OperationError: Error {
    case invalidParameters(String)
    case unexpectedContext
    case unexpectedNotification
}

enum Steps { case backgroundRefreshApps }
struct StandaloneOperationContext {
    let steps: Steps
    let dbBackgroundContext: NSManagedObjectContext
}
final class DatabaseManager {
    static let shared = DatabaseManager()
    let persistentContainer: NSPersistentContainer
    private init() {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "InstalledApp"
        entity.managedObjectClassName = NSStringFromClass(InstalledApp.self)
        let attr = NSAttributeDescription()
        attr.name = "marker"
        attr.attributeType = .stringAttributeType
        attr.isOptional = false
        entity.properties = [attr]
        model.entities = [entity]
        persistentContainer = NSPersistentContainer(name: "Audit", managedObjectModel: model)
        _ = try! persistentContainer.persistentStoreCoordinator.addPersistentStore(
            ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
    }
}
final class BackgroundRefreshAppsOperation {
    let installedApps: [InstalledApp]
    let context: StandaloneOperationContext
    var presentsFinishedNotification = true
    init(installedApps: [InstalledApp], context: StandaloneOperationContext) throws {
        self.installedApps = installedApps
        self.context = context
    }
    func execute() async throws -> [String: Result<InstalledApp, Error>] {
        // The detached worker must see the caller's preference already configured.
        guard !presentsFinishedNotification else { throw OperationError.unexpectedNotification }
        return try await context.dbBackgroundContext.perform {
            var result: [String: Result<InstalledApp, Error>] = [:]
            for app in self.installedApps {
                guard app.managedObjectContext === self.context.dbBackgroundContext else {
                    throw OperationError.unexpectedContext
                }
                result[app.marker] = .success(app)
            }
            return result
        }
    }
}
final class AppManager {
''' + app_manager[manager_begin:manager_end] + r'''
}
@main struct ObjectIDDriver {
    static func main() async throws {
        let container = DatabaseManager.shared.persistentContainer
        let caller = container.newBackgroundContext()
        let id = try await caller.perform {
            let app = InstalledApp(context: caller)
            app.marker = "saved"
            try caller.save()
            return app.objectID
        }
        let manager = AppManager()
        let keys = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String], Error>) in
            do {
                let operation = try manager.backgroundRefresh([id], presentsNotifications: false) { result in
                    continuation.resume(with: result.map { Array($0.keys) })
                }
                precondition(operation.context.dbBackgroundContext !== caller)
            } catch {
                continuation.resume(throwing: error)
            }
        }
        precondition(keys == ["saved"])

        let temporaryID = await caller.perform {
            let app = InstalledApp(context: caller)
            app.marker = "temporary"
            return app.objectID
        }
        precondition(temporaryID.isTemporaryID)
        do {
            _ = try manager.backgroundRefresh([temporaryID]) { _ in fatalError("unexpected callback") }
            fatalError("temporary ID must not be sent to a new context")
        } catch OperationError.invalidParameters { }
        try await caller.perform {
            let object = try caller.existingObject(with: id)
            caller.delete(object)
            try caller.save()
        }
        do {
            _ = try manager.backgroundRefresh([id]) { _ in fatalError("unexpected callback") }
            fatalError("deleted row must be a startup failure")
        } catch { }
        print("PASS: real Core Data cross-context selection; stale/temporary IDs; worker preference ordering")
    }
}
'''

with tempfile.TemporaryDirectory() as root:
    folder = Path(root)
    input_file, exe = folder/'Regression.swift', folder/'regression'
    input_file.write_text(swift)
    subprocess.run(['swiftc', '-parse-as-library', str(input_file), '-o', str(exe)], check=True, timeout=180)
    subprocess.run([str(exe)], env=dict(os.environ, FIXTURE_DIR=root), check=True, timeout=120)
    coredata_file, coredata_exe = folder/'ObjectIDDriver.swift', folder/'object-id-regression'
    coredata_file.write_text(object_id_test)
    subprocess.run(['swiftc', '-parse-as-library', str(coredata_file), '-o', str(coredata_exe)], check=True, timeout=180)
    subprocess.run([str(coredata_exe)], check=True, timeout=90)
    for path in [
        p, 'AltStore/Intents/App Intents/RefreshAllAppsWidgetIntent.swift', 'AltStore/Intents/Legacy/IntentHandler.swift',
        'AltStore/Core/Extensions/UserDefaults+AltStore.swift', 'AltStore/Core/Model/WidgetDataManager+CoreData.swift',
        'SideStore/Core/tvOS/SideStoreTopShelfProvider.swift', 'SideStore/Widget/WidgetData/WidgetDataManager.swift',
        'AltWidget/Providers/AppsTimelineProvider.swift', 'AltStore/AppDelegate.swift', 'AltStore/Managing Apps/AppManager.swift',
        'SideStore/Core/Operations/StandaloneOperations/BackgroundRefreshAppsOperation.swift', 'SideStore/Core/Operations/RefreshGroup.swift'
    ]:
        subprocess.run(['swiftc', '-frontend', '-parse', str(ROOT/path)], check=True)
subprocess.run([os.sys.executable, str(ROOT/'audit-tests/extensions-settings/widget-visible-items.py')], check=True, timeout=180)
print("PASS: production wiring guards and Swift syntax parse")
