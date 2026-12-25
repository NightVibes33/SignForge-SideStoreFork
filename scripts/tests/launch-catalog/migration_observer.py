#!/usr/bin/env python3
"""Exercise production registration in-process using a private CF local notification."""
import pathlib, subprocess, sys, tempfile
root = pathlib.Path(__file__).resolve().parents[3]
db = (root/"AltStore/Core/Model/DatabaseManager/DatabaseManager.swift").read_text()
prop = db.split("    private static let migrationObserverToken: NSObject = {", 1)[1].split("\n    }()", 1)[0]
init = db.split("    private init()", 1)[1].split("\n    }",1)[0]
assert init.count("_ = Self.migrationObserverToken") == 1 and "CFNotificationCenterAddObserver" not in init
assert db.count("CFNotificationCenterAddObserver(") == 1
program = '''
import Foundation
import CoreFoundation
extension CFNotificationName {
    fileprivate static let willMigrateDatabase = CFNotificationName("test.sidestore.local-migration-observer" as CFString)
}
private var deliveries = 0
private let ReceivedWillMigrateDatabaseNotification: CFNotificationCallback = { _, _, _, _, _ in deliveries += 1 }
final class Fixture {
    // Shadow only the source of the center: use Core Foundation's real registration
    // and post APIs, but do not send system-wide notifications or terminate anything.
    private static func CFNotificationCenterGetDarwinNotifyCenter() -> CFNotificationCenter { CFNotificationCenterGetLocalCenter() }
    private static let migrationObserverToken: NSObject = {''' + prop + '''
    }()
    init() { _ = Self.migrationObserverToken }
}
let instances = (0..<200).map { _ in Fixture() }
CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(), .willMigrateDatabase, nil, nil, true)
precondition(deliveries == 1)
print("PASS: one migration callback across 200 manager lifetimes on a real local CF center")
'''
with tempfile.TemporaryDirectory() as d:
    p = pathlib.Path(d)
    (p/"main.swift").write_text(program)
    subprocess.run(["swiftc","-swift-version","5",str(p/"main.swift"),"-o",str(p/"probe")],check=True,timeout=90)
    subprocess.run([str(p/"probe")],check=True,timeout=15)
