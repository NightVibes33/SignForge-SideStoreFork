#!/usr/bin/env python3
"""Test real Swift helper bodies, plus structural checks of their production call sites."""
import argparse
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[3]
S = 'SideStore/Core/Operations/StandaloneOperations/'
P = 'SideStore/Core/Operations/PipelineOperations/'
def read(path):
    return (ROOT / path).read_text()
def enum(path, name):
    source = read(path)
    return source[source.index('enum ' + name + ' {'):].strip()
def declaration(path, kind, name):
    source = read(path)
    return source[source.index(kind + ' ' + name + ' {'):].strip()

def require(condition, message):
    if not condition:
        raise AssertionError(message)
    print('PASS', message, flush=True)

def wiring():
    d = read(S + 'DownloadAppOperation.swift')
    require('try self.verify(latestSupportedVersion)' in d and 'self.download(latestSupportedVersion)' in d and 'guard let sourceURL = app.url' in d and 'self.sourceURL' not in d, 'fallback selects and verifies the URL of the version actually requested')
    require('self.context.releaseTrack = track' in d[d.index('private func download(@Managed'):d.index('func downloadIPA')], 'release track follows the version being fetched')
    require('try SideStoreHTTPStatus.validate(response)' in d[d.index('private func download(_ dependency:'):d.index('struct AltStorePlist')] and 'try SideStoreHTTPStatus.validate(response)' in d[d.index('didFinishDownloadingTo'):], 'archive and dependencies check HTTP result before accepting bytes')
    for f in ['FetchSourceOperation.swift','UpdateKnownSourcesOperation.swift']:
        require('try SideStoreHTTPStatus.validate(response)' in read(S + f), f + ' validates HTTP before persistence')
    a=read('AltStore/AppDelegate.swift')
    bg=a[a.index('    func performBackgroundFetch(backgroundFetchCompletionHandler:'):a.index('private extension AppDelegate',a.index('    func performBackgroundFetch(backgroundFetchCompletionHandler:'))]
    require(bg.count('UserDefaults.standard.isBackgroundRefreshEnabled') == 1 and 'if !shouldRefreshApps' in bg and 'guard shouldRefreshApps else' in bg and 'refreshAppsCompletionHandler(.failure(error))' in bg and '_ = try?' not in bg, 'preference changes and synchronous startup errors cannot lose the background-task completion')
    c=read(S+'ClearAppCacheOperation.swift')
    require('try context.fetch(InstalledApp.fetchRequest())' in c and '$0.resignedBundleIdentifier' in c and 'BackupDirectoryPolicy.isOrphan' in c, 'cache cleanup data source retains both IDs and stops when the database read fails')
    z=read('SideStore/Core/Storage/CacheManager.swift')
    require('newBackgroundContext()' in z and '$0.resignedBundleIdentifier' in z and 'BackupDirectoryPolicy.isOrphan' in z, 'reported cache size uses the same backup retention identity')
    require('url.absoluteString' not in read('SideStore/DeepLinks/URLHandler.swift') and 'tokenParts' not in a and 'download started: ' not in d, 'router, push registration and download-start diagnostics omit raw tokens and URLs')
    legacy=read('AltStore/Core/Model/StoreApp.swift')
    require('container.decode(Int64.self, forKey: .size)' in legacy and 'container.decode(Int32.self, forKey: .size)' not in legacy, 'legacy fallback decoder does not truncate package size at 2 GiB')
    fetch=read(S+'FetchSourceOperation.swift')
    require('let dates = SideStoreSourceDates()' in fetch and 'dates.parse(text)' in fetch, 'feed and news source dates use the fractional/time-zone aware parser')
    r=read(P+'RefreshAppOperation.swift')
    batch=read(S+'InjectBatchProfilesOperation.swift')
    require('RefreshDates(profiles: profiles, targetID: self.context.targetBundleIdentifier' in r and 'dates.apply(to: installedApp)' in r and 'profiles.values.first!' not in r and 'batch.dates.apply(to: installedApp)' in batch, 'both refresh routes update the correct parent and extension expiry metadata')
    require('try await BatchRefreshCleanup.run {' in batch and '} restore: {' in batch and 'turnOnDataIfNeeded()' in batch, 'batch failure and cancellation share the same awaited cellular-restoration boundary')
    mgr=read('AltStore/Managing Apps/AppManager.swift')
    update=mgr[mgr.index('    func updateAllSources('):mgr.index('    func install(',mgr.index('    func updateAllSources('))]
    require('try context.save()' not in update and 'completion(output)' in update and 'case .failure(let failure)' in update and 'try managedObjectContext.fetch(Source.fetchRequest())' in mgr, 'aggregate refresh forwards mixed/database failure and does not resave completed transactions')
    require(a.index('let previous = try? self.notificationBaseline') < a.index('self.refreshCatalog(previous: previous') and 'previous?.hasNewVersion' in a and 'previous?.isNewNews' in a, 'new-item detection snapshots before fetching and compares after the source transaction')
    source_import=read('SideStore/DeepLinks/FileImportHandler.swift')
    require('directoryPrefix + UUID().uuidString' in source_import and
            'IPAImportStaging.isStagedDirectory($0)' in c and
            'TemporaryCachePolicy.clearableItems' in z and
            'guard !AppManager.shared.isActivelyManagingAnyApp' in c,
            'pending IPA staging is excluded from cache deletion and accounting, and active app operations stop temp cleanup')
    delete=read(P+'RemoveBackupDataOperation.swift')
    require(c.count('try await self.coordinator.coordinateDeleting(intent, queue: self.coordinatorQueue) { url in') == 2 and
            'try await self.coordinator.coordinateDeleting(intent, queue: self.coordinatorQueue) { url in' in delete and
            'try accessor(request.intent.url)' in c.split('self.coordinate(with: [intent], queue: queue) { error in', 1)[1],
            'cache and backup mutation run in the file-coordinator accessor itself')
    pipeline=read('SideStore/Core/Operations/PipelineRunner.swift')
    ordinary=pipeline.split('func performOperation(for',1)[1].split('private func publishCommittedOperation',1)[0]
    publication=pipeline.split('private func publishCommittedOperation',1)[1].split('private func recordFailure',1)[0]
    queued=pipeline.split('let pending = group.sharedContext.pendingProfiles',1)[1].split('func performOperation(for',1)[0]
    require('try await PipelineCommitBoundary.persistThenPublish' in ordinary and
            'try dbContext.save()' in ordinary and 'group.set(.success' not in ordinary and
            'await self.publishCommittedOperation' in ordinary,
            'ordinary app success is published only beyond a completed database save')
    require('group.sharedContext.pendingProfiles[operationID] != nil' in ordinary and
            'completionState.record(bundleID)' in queued and 'completionState.contains(bundleID)' in queued and
            'recordFailure(error, operation: operation, group: group)' in queued and
            'try Task.checkCancellation()' in batch and
            batch.index('try dbContext.save()') < batch.index('self.onAppCompleted?'),
            'queued app success requires its own batch acknowledgement after committed dates, and missing acknowledgements fail')
    require('newBackgroundContext()' in publication and 'PipelineCommitBoundary.bestEffort' in publication and
            'self.logger.log' in publication,
            'post-commit widget snapshot uses saved state and expiration warning failures are diagnostic only')
    n=read(S+'ScheduleExpirationWarningNotificationOperation.swift')
    require('withIdentifiers: allIdentifiers' not in n and 'if let firstSchedulingError { throw firstSchedulingError }' in n and 'guard let db = installedApp.managedObjectContext' in n, 'reminder scheduler does not clear every future alert before replacement, or swallow scheduling failure')
    require('try ExportedIPACopy.publish(' in read(P+'ExportResignedIpaOperation.swift') and 'try CompletedBackup.publish(' in read('SideBackup/BackupEngine.swift'), 'staged publication is wired into exports and backups')

MOCKS = """
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Only framework boundary doubles: never touch actual Bonjour, UIKit or network permissions.
final class ALTProvisioningProfile {
    let creationDate: Date
    let expirationDate: Date
    init(_ epoch: Double) {
        creationDate = Date(timeIntervalSince1970: epoch)
        expirationDate = Date(timeIntervalSince1970: epoch + 70)
    }
}
final class AuditExtension {
    let bundleIdentifier: String
    var refreshedDate = Date.distantPast, expirationDate = Date.distantPast
    init(_ id: String) { bundleIdentifier = id }
}
final class InstalledApp {
    var refreshedDate = Date.distantPast, expirationDate = Date.distantPast
    let appExtensions: [AuditExtension]
    init(_ extensions: [AuditExtension]) { appExtensions = extensions }
}
protocol AuditServiceDelegate: AnyObject {}
final class AuditService: NSObject, @unchecked Sendable {
    nonisolated(unsafe) static var publications: [AuditService] = []
    weak var delegate: AuditServiceDelegate?
    init(domain: String, type: String, name: String, port: Int) {}
    func publish() { Self.publications.append(self) }
    var stopCount = 0
    func stop() { stopCount += 1 }
}
@MainActor enum AuditApplication {
    enum State { case active }
    static let shared = State.active
}
extension AuditApplication.State { var applicationState: Self { self } }
"""
CHECKS = """
@main struct Checks {
    @MainActor static func waitFor(_ predicate: () -> Bool) async {
        for _ in 0..<10000 {
            if predicate() { return }
            await Task.yield()
        }
        fatalError("Probe failed to reach expected state")
    }

    @MainActor static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = URL(string:"https://example.invalid/file")!
        for status in [200,201,206,299,300,304,401,403,404,410,429,500,503] {
            let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:nil)!
            var accepted = true
            do { try SideStoreHTTPStatus.validate(response) } catch { accepted = false }
            precondition(accepted == (200..<300).contains(status))
        }
        try SideStoreHTTPStatus.validate(URLResponse(url:dir,mimeType:nil,expectedContentLength:0,textEncodingName:nil))
        print("PASS HTTP acceptance for success, redirect, authentication, missing, throttled, server and non-HTTP responses")
        let src = dir.appendingPathComponent("input"), dst = dir.appendingPathComponent("output")
        try Data([1,2]).write(to:src)
        try ExportedIPACopy.publish(from:src,to:dst)
        try Data([3]).write(to:src)
        try ExportedIPACopy.publish(from:src,to:dst)
        let actual = try Data(contentsOf:dst)
        precondition(actual == Data([3]))
        do { try ExportedIPACopy.publish(from:dir.appendingPathComponent("not-present"),to:dst); fatalError("accepted absent source") } catch {}
        let old = try Data(contentsOf:dst)
        precondition(old == actual)
        let children = try fm.contentsOfDirectory(atPath:dir.path)
        precondition(!children.contains(where:{$0.hasPrefix(".export-")}))
        print("PASS export first publish, replacement, failed copy preserves old bytes, temporary staging cleanup")
        let installed: Set<String> = ["original.id","resigned.id"]
        precondition(!BackupDirectoryPolicy.isOrphan("original.id",installed:installed))
        precondition(!BackupDirectoryPolicy.isOrphan("resigned.id",installed:installed))
        precondition(!BackupDirectoryPolicy.isOrphan("Temp",installed:[]))
        precondition(BackupDirectoryPolicy.isOrphan("removed.id",installed:installed))
        let from=dir.appendingPathComponent("staged"),to=dir.appendingPathComponent("backup")
        for byte:UInt8 in [1,2] {
            try fm.createDirectory(at:from,withIntermediateDirectories:true)
            try Data([byte]).write(to:from.appendingPathComponent("payload"))
            try CompletedBackup.publish(staged:from,destination:to)
            let result = try Data(contentsOf:to.appendingPathComponent("payload"))
            precondition(result == Data([byte]))
        }
        print("PASS backup first publication, subsequent replacement and cache retention")
        let inboxDir = dir.appendingPathComponent("inbox")
        try fm.createDirectory(at:inboxDir,withIntermediateDirectories:false)
        let queued = try IPAImportStaging.copy(src, into:inboxDir)
        let disposable = inboxDir.appendingPathComponent("disposable")
        try Data([7]).write(to:disposable)
        let hidden = inboxDir.appendingPathComponent(".hidden")
        try Data([8]).write(to:hidden)
        let reclaimable = try TemporaryCachePolicy.clearableItems(in:inboxDir)
        precondition(reclaimable.map(\\.lastPathComponent) == ["disposable"])
        for item in reclaimable { try fm.removeItem(at:item) }
        let survived = try Data(contentsOf:queued)
        precondition(survived == Data([3]) && fm.fileExists(atPath:hidden.path))
        print("PASS actual import staging survives simulated cache sweep; ordinary disposable bytes are removed")
        #if canImport(Darwin)
        let deletion = inboxDir.appendingPathComponent("coordinated-delete")
        try Data([9]).write(to:deletion)
        let queue = OperationQueue()
        let coordinator = NSFileCoordinator()
        let intent = NSFileAccessIntent.writingIntent(with:deletion,options:[.forDeleting])
        try await coordinator.coordinateDeleting(intent,queue:queue) { url in
            try FileManager.default.removeItem(at:url)
        }
        precondition(!fm.fileExists(atPath:deletion.path))
        try Data([10]).write(to:deletion)
        enum TestCoordinationError: Error { case failed }
        let failing = NSFileAccessIntent.writingIntent(with:deletion,options:[.forDeleting])
        do {
            try await coordinator.coordinateDeleting(failing,queue:queue) { _ in throw TestCoordinationError.failed }
            fatalError("coordinator swallowed accessor error")
        } catch TestCoordinationError.failed {}
        precondition(fm.fileExists(atPath:deletion.path))
        print("PASS real macOS file coordinator accessor deletes only disposable fixture and propagates mutation errors")
        #endif
        let dates = SideStoreSourceDates()
        let fixed=dates.parse("2023-01-01T00:00:00Z")!
        precondition(dates.parse("2023-01-01") == fixed)
        precondition(dates.parse("2023-01-01T02:00:00+02:00") == fixed)
        let fractions=dates.parse("2023-01-01T00:00:00.125Z")!
        precondition(abs(fractions.timeIntervalSince(fixed) - 0.125) < 0.001)
        precondition(dates.parse("not a date") == nil)
        print("PASS source timestamp preserves UTC offsets and fractional seconds, legacy dates and invalid text")
        let main=ALTProvisioningProfile(10), extensionProfile=ALTProvisioningProfile(20)
        let profiles=["custom.app.widget":extensionProfile,"custom.app":main]
        let snap=RefreshDates(profiles:profiles,targetID:"custom.app",originalID:"original.app")!
        precondition(RefreshDates(profiles:[:],targetID:"missing",originalID:"app") == nil)
        let ext=AuditExtension("original.app.widget"), absent=AuditExtension("unrelated.app")
        let app=InstalledApp([ext,absent])
        snap.apply(to:app)
        precondition(app.expirationDate==main.expirationDate && app.refreshedDate==main.creationDate)
        precondition(ext.expirationDate==extensionProfile.expirationDate && absent.expirationDate == .distantPast)
        print("PASS main versus extension expiry metadata for custom IDs and missing main record (model doubles)")
        enum Expected: Error { case failed }
        var sequence:[String]=[]
        await BatchRefreshCleanup.run { sequence.append("work") } restore: { sequence.append("restore") }
        do {
            try await BatchRefreshCleanup.run { sequence.append("fail"); throw Expected.failed } restore: { sequence.append("restore") }
            fatalError("lost batch failure")
        } catch Expected.failed {}
        do {
            try await BatchRefreshCleanup.run { throw CancellationError() } restore: { sequence.append("cancel-restore") }
            fatalError("lost batch cancellation")
        } catch is CancellationError {}
        precondition(sequence == ["work","restore","fail","restore","cancel-restore"])
        print("PASS cellular restoration is awaited once on success, error, and cancellation")
        var baseline=BackgroundCatalogBaseline()
        baseline.versions["app"] = .init(version:"1.0",build:"511")
        baseline.versions["old"] = .init(version:"1.0",build:nil)
        baseline.news.insert(.init(source:"first",id:"item"))
        precondition(!baseline.hasNewVersion(app:"app",version:"1.0",build:"511"))
        precondition(baseline.hasNewVersion(app:"app",version:"1.0",build:"512"))
        precondition(!baseline.hasNewVersion(app:"old",version:"1.0",build:nil))
        precondition(baseline.hasNewVersion(app:"fresh",version:"1.0",build:nil))
        precondition(!baseline.isNewNews(source:"first",id:"item") && baseline.isNewNews(source:"second",id:"item"))
        print("PASS previously known build, build-only update, absent build, new app and per-source news IDs")
        var commitEvents:[String]=[]
        do {
            try await PipelineCommitBoundary.persistThenPublish {
                commitEvents.append("save-failure")
                throw Expected.failed
            } publish: {
                commitEvents.append("unexpected-success")
            }
            fatalError("save failure was swallowed")
        } catch Expected.failed {}
        await PipelineCommitBoundary.persistThenPublish {
            commitEvents.append("save-success")
        } publish: {
            commitEvents.append("publish-success")
        }
        await PipelineCommitBoundary.bestEffort {
            throw Expected.failed
        } report: { _ in
            commitEvents.append("warning-error")
        }
        precondition(commitEvents == ["save-failure","save-success","publish-success","warning-error"])
        let batchAck=PipelineBatchCompletions()
        precondition(!batchAck.contains("first"))
        batchAck.record("first")
        batchAck.record("first")
        precondition(batchAck.contains("first") && !batchAck.contains("later-failed"))
        print("PASS failed local write cannot publish success; warning failure does not undo commit; batch acknowledgements distinguish completed items")
        let probe = LocalNetworkPermissionChecker.shared
        let first=Task { await probe.checkPermission() }
        await waitFor { probe.auditWaiters == 1 }
        let second=Task { await probe.checkPermission() }
        await waitFor { probe.auditWaiters == 2 }
        precondition(AuditService.publications.count == 1)
        let previous=AuditService.publications[0]
        probe.netServiceDidPublish(previous)
        let one=await first.value, two=await second.value
        precondition(one && two)
        let third=Task { await probe.checkPermission() }
        await waitFor { AuditService.publications.count == 2 }
        probe.netServiceDidPublish(previous)
        for _ in 0..<100 { await Task.yield() }
        precondition(probe.auditWaiters == 1)
        probe.netService(AuditService.publications[1],didNotPublish:[:])
        let three=await third.value
        precondition(!three && probe.auditWaiters == 0)
        print("PASS overlapping permission callers, later permission denial and stale callback isolation (framework doubles)")
        // Ensure the first cancel does not close the OS probe for another consumer.
        let keep = Task { await probe.checkPermission() }
        let drop = Task { await probe.checkPermission() }
        await waitFor { probe.auditWaiters == 2 }
        let shared = AuditService.publications.last!
        drop.cancel()
        await waitFor { probe.auditWaiters == 1 }
        let dropped = await drop.value
        precondition(!dropped && shared.stopCount == 0)
        probe.netServiceDidPublish(shared)
        let kept = await keep.value
        precondition(kept && shared.stopCount == 1)
        let last = Task { await probe.checkPermission() }
        await waitFor { probe.auditWaiters == 1 }
        let cancelledService = AuditService.publications.last!
        last.cancel()
        await waitFor { probe.auditWaiters == 0 }
        let lastValue = await last.value
        precondition(!lastValue && cancelledService.stopCount == 1)
        let fresh = Task { await probe.checkPermission() }
        await waitFor { probe.auditWaiters == 1 }
        let newest = AuditService.publications.last!
        precondition(newest !== cancelledService)
        probe.netServiceDidPublish(cancelledService)
        probe.netService(newest, didNotPublish:[:])
        let freshValue = await fresh.value
        precondition(!freshValue && newest.stopCount == 1)
        let before = AuditService.publications.count
        let early = Task { @MainActor in await probe.checkPermission() }
        early.cancel() // main actor held until the first await below
        let earlyValue = await early.value
        precondition(!earlyValue && AuditService.publications.count == before)
        print("PASS canceled coalesced waiter, last waiter teardown, abandoned callback and pre-canceled permission check")

    }
}
"""

def swift_tests():
    probe=read('SideStore/Core/Bonjour/LocalNetworkPermissionChecker.swift')
    probe=probe.replace('@preconcurrency import UIKit','').replace('NetServiceDelegate','AuditServiceDelegate').replace('NetService','AuditService').replace('UIApplication','AuditApplication')
    # Expose only waiter count for deterministic scheduling. All logic is the shipping implementation.
    probe=probe.replace('    private var timer:', '    var auditWaiters: Int { waiters.count }\n    private var timer:')
    def region(path,start,end):
        source=read(path)
        return source[source.index(start):source.index(end,source.index(start))]
    import_stage=region('SideStore/DeepLinks/FileImportHandler.swift','enum IPAImportStaging','/// Owned URLs')
    temp_policy=region(S+'ClearAppCacheOperation.swift','enum TemporaryCachePolicy','// MARK: - End temporary cleanup policy')
    coord='#if canImport(Darwin)\n'+region(S+'ClearAppCacheOperation.swift','extension NSFileCoordinator {','// MARK: - End coordinated file mutation')+'\n#endif'
    pipeline_helpers=region('SideStore/Core/Operations/PipelineRunner.swift','enum PipelineCommitBoundary','// MARK: - End pipeline completion boundary')
    inputs=[MOCKS,pipeline_helpers,import_stage,temp_policy,coord,enum(S+'DownloadAppOperation.swift','SideStoreHTTPStatus'),enum(S+'ClearAppCacheOperation.swift','BackupDirectoryPolicy'),enum(P+'ExportResignedIpaOperation.swift','ExportedIPACopy'),enum('SideBackup/BackupEngine.swift','CompletedBackup'),declaration(S+'FetchSourceOperation.swift','struct','SideStoreSourceDates'),declaration(P+'RefreshAppOperation.swift','struct','RefreshDates: Sendable'),enum(S+'InjectBatchProfilesOperation.swift','BatchRefreshCleanup'),declaration('AltStore/AppDelegate.swift','struct','BackgroundCatalogBaseline: Sendable'),probe,CHECKS]
    with tempfile.TemporaryDirectory() as temp:
        src=pathlib.Path(temp)/'Audit.swift'; binary=pathlib.Path(temp)/'audit'
        src.write_text('\n'.join(inputs))
        subprocess.run(['swiftc','-parse-as-library',str(src),'-o',str(binary)],check=True,timeout=180)
        subprocess.run([str(binary)],check=True,timeout=120)
if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--wiring-only',action='store_true')
    args=p.parse_args()
    wiring()
    if not args.wiring_only:
        swift_tests()
        subprocess.run(['python3', str(pathlib.Path(__file__).with_name('test_transfer_lifecycle.py'))], check=True, timeout=180)
