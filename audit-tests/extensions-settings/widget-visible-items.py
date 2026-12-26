"""Exercise shipping widget selection, pagination and countdown math using an instrumented icon loader."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
def src(path): return (root / path).read_text()
provider = src('AltWidget/Providers/AppsTimelineProvider.swift')
active = src('AltWidget/Providers/ActiveAppsTimelineProvider.swift')
countdown = src('AltWidget/Components/Countdown.swift')
widget = src('AltWidget/Widgets/ActiveAppsWidget.swift')
# The historical first kind must remain registered across bundle evaluations.
assert 'private let widgetKind = "ActiveApps - 1"' in widget and 'Self.id' not in widget
assert 'WidgetCountdownPolicy.fraction(' in countdown
assert provider.count('self.fetchApps(for: selection, in: context)') == 2
assert active.count('for: .active, in: widgetData') == 2
assert 'fetchActiveAppBundleIDs' not in (provider + active)
assert 'WidgetTimelineClock.entryDates(expirations: snapshots.map(' in provider
assert 'let policy: TimelineReloadPolicy = entries.count > 1 ? .atEnd : .after(' in provider
assert 'entry.date >= app.expirationDate' in widget
assert 'date >= app.expirationDate' in src('AltWidget/Widgets/AppDetailWidget.swift')
assert 'self.date >= expirationDate' in src('AltWidget/Widgets/LockScreenWidget.swift')
assert src('AltWidget/Widgets/LockScreenWidget.swift').count('AppsTimelineProvider(defaultToStore: true)') == 2
assert provider.count('for: self.selection(for: intent), in: intent') == 2

swift = src('SideStore/Widget/WidgetData/WidgetModels.swift') + '\n'
swift += src('AltWidget/Manager/PageInfoManager.swift') + '\n'
swift += countdown[countdown.index('enum WidgetCountdownPolicy {'):] + '\n'
swift += provider[provider.index('enum WidgetAppSelection {'):] + '\n'
swift += r'''
enum Bundle { enum Info { static let storeAppBundleIdentifier = "store" } }
final class WidgetDataManager {
    static let shared = WidgetDataManager()
    var state = WidgetDataSnapshot()
    var reads = 0
    func fetchSnapshot() -> WidgetDataSnapshot { reads += 1; return state }
}
struct AppSnapshot {
    static var iconOpens = [String]()
    let id: String
    init(item: WidgetAppItem) { id = item.bundleIdentifier; Self.iconOpens.append(id) }
}
enum ActiveAppsWidget { enum Constants { static let MAX_ROWS_PER_PAGE: UInt = 3 } }
enum WidgetUpdateIntent { static let COMMON_WIDGET_ID = 1 }
func debugLog(_ text: String) {}
class AppsTimelineProviderBase<T> {
'''
swift += provider[provider.index('    func visibleItems('):provider.index('\n}\n\nextension AppsTimelineProviderBase')]
swift += '\n' + provider[provider.index('    private func fetchApps('):provider.index('    func makeEntries(')].replace('private func fetchApps', 'func fetchApps') + '\n}\n'
swift += active[active.index('protocol WidgetInfo'):active.index('/// TimelineProvider for')]
swift += r'''
@main struct WidgetDriver {
    static func main() {
        let manager = WidgetDataManager.shared
        let items = (0..<1500).map { i in
            WidgetAppItem(name: "Same", bundleIdentifier: String(format: "app.%04d", i),
                          expirationDate: Date(), refreshedDate: Date(), tintColorHex: nil)
        }
        manager.state = WidgetDataSnapshot(activeApps: Array(items.reversed()), allApps: items)
        struct TestTag: WidgetInfo { let ID: Int? }
        typealias Provider = ActiveAppsTimelineProvider<TestTag>
        let list = Provider(widgetKind: "ActiveApps - 1")
        let context = Provider.WidgetData(ID: 11)
        func read(_ selection: WidgetAppSelection) -> [String] {
            let before = manager.reads
            AppSnapshot.iconOpens = []
            let ids = list.fetchApps(for: selection, in: context).map(\.id)
            precondition(manager.reads == before + 1)
            precondition(AppSnapshot.iconOpens == ids)
            return ids
        }
        precondition(read(.active) == Array(items[0..<3]).map(\.bundleIdentifier))
        PageInfoManager.shared.navigate(kind: "ActiveApps - 1", id: 11, forward: true)
        precondition(read(.active) == Array(items[3..<6]).map(\.bundleIdentifier))
        manager.state = WidgetDataSnapshot(activeApps: [items[3]], allApps: items)
        precondition(read(.active) == [items[3].bundleIdentifier])
        precondition(read(.selected(nil)) == [items[3].bundleIdentifier])
        precondition(read(.selected(items[4].bundleIdentifier)) == [items[4].bundleIdentifier])
        precondition(read(.selected("removed")).isEmpty)
        var storeApp = items[0]; storeApp.bundleIdentifier = "store"
        manager.state = WidgetDataSnapshot(activeApps: [items[3], storeApp], allApps: items + [storeApp])
        precondition(read(.selected(nil)) == [items[3].bundleIdentifier])
        precondition(read(.hostUnlessSelected(nil)) == ["store"])
        precondition(read(.hostUnlessSelected(items[4].bundleIdentifier)) == [items[4].bundleIdentifier])
        precondition(read(.hostUnlessSelected("removed")).isEmpty)
        manager.state = WidgetDataSnapshot(activeApps: [items[3]], allApps: items)
        precondition(read(.hostUnlessSelected(nil)).isEmpty)
        manager.state = WidgetDataSnapshot(activeApps: [], allApps: [storeApp])
        precondition(read(.active) == ["store"] && read(.selected(nil)) == ["store"] && read(.hostUnlessSelected(nil)) == ["store"])
        manager.state = WidgetDataSnapshot()
        precondition(read(.active).isEmpty)
        for (remaining,total,expected) in [(0,0,0.0),(3,0,0.0),(2,-1,0.0),(-1,7,0.0),(35,7,1.0),(3,6,0.5)] {
            precondition(WidgetCountdownPolicy.fraction(remaining: remaining, total: total) == expected)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Chicago")!
        func dt(_ d: Int, _ h: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 3, day: d, hour: h))!
        }
        // DST starts March 8. Midnight March 9 is 23 real hours after midnight March 8.
        let now = dt(7, 10), midday = dt(7, 12), midnight = dt(8, 0), final = dt(9, 15)
        precondition(WidgetTimelineClock.entryDates(expirations: [], now: now, calendar: cal) == [now])
        precondition(WidgetTimelineClock.entryDates(expirations: [dt(7, 8), now], now: now, calendar: cal) == [now])
        precondition(WidgetTimelineClock.entryDates(expirations: [midday], now: now, calendar: cal) == [now, midday])
        let actual = WidgetTimelineClock.entryDates(expirations: [dt(6, 23), midday, midday, midnight, final], now: now, calendar: cal)
        precondition(actual == [now, midday, midnight, dt(9, 0), final])
        precondition(dt(9, 0).timeIntervalSince(midnight) == 23 * 3600)
        let week = WidgetTimelineClock.entryDates(expirations: [dt(29, 12)], now: now, calendar: cal)
        precondition(week.count == 8 && week.first == now && week.last == dt(14, 0))
        print("PASS: exact expiry, midnight deduplication, DST, seven-day cap, terminal timelines")
        print("PASS: one snapshot per request, only visible icons opened, page clamp, selections, finite countdown")
    }
}
'''
with tempfile.TemporaryDirectory() as d:
    main, exe = Path(d)/'WidgetDriver.swift', Path(d)/'regression'
    main.write_text(swift)
    subprocess.run(['swiftc','-parse-as-library',str(main),'-o',str(exe)],check=True,timeout=90)
    subprocess.run([str(exe)],check=True,timeout=30)
    for path in ('AltWidget/Components/Countdown.swift','AltWidget/Widgets/ActiveAppsWidget.swift',
                 'AltWidget/Providers/ActiveAppsTimelineProvider.swift','AltWidget/Providers/AppsTimelineProvider.swift',
                 'AltWidget/Widgets/AppDetailWidget.swift','AltWidget/Widgets/LockScreenWidget.swift'):
        subprocess.run(['swiftc','-frontend','-parse',str(root/path)],check=True,timeout=20)
