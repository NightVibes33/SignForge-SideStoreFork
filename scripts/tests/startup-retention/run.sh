#!/usr/bin/env bash
set -euo pipefail
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
db=AltStore/Core/Model/DatabaseManager/DatabaseManager.swift
launch=AltStore/LaunchViewController.swift
container=AltStore/Core/Model/DatabaseManager/PersistentContainer.swift
manager='AltStore/Managing Apps/AppManager.swift'
python3 - <<'PY'
from pathlib import Path
db=Path("AltStore/Core/Model/DatabaseManager/DatabaseManager.swift").read_text()
load=db.split("private func loadDatabaseStores() async throws", 1)[1].split("public func purgeLoggedErrors", 1)[0]
assert "LegacyDatabasePreparation.prepare" in load and load.index("LegacyDatabasePreparation.prepare") < load.index("persistentContainer.loadPersistentStores")
assert "performDatabaseMigrationIfNeeded" not in Path("AltStore/AppDelegate.swift").read_text()
launch=Path("AltStore/LaunchViewController.swift").read_text()
assert "maxRetries" not in launch and "guard launchAttempt.begin()" in launch
assert 'guard didFinishLaunching, !didTransitionToMain else { return }' in launch
manager=Path("AltStore/Managing Apps/AppManager.swift").read_text()
reconcile=manager.split("func reconcileInstalledApps()",1)[1].split("private func scheduleExpirationWarning",1)[0]
assert 'guard database.isStarted else' in reconcile
assert reconcile.index('try dbBackgroundContext.fetch') < reconcile.index('CacheAppOperation.pruneUnusedCaches')
assert 'InstalledApp.all(' not in reconcile
PY
{ printf 'import Foundation\nimport CoreData\n'; sed -n '/^\/\/ MARK: - Legacy database preflight$/,/^\/\/ MARK: - End legacy database preflight$/p' "$db"; } > "$d/Legacy.swift"
sed -n '/^\/\/ MARK: - Launch attempt state$/,/^\/\/ MARK: - End launch attempt state$/p' "$launch" > "$d/Attempt.swift"
{ printf 'import Foundation\n'; sed -n '/^final class DatabaseStartupGate:/,$p' "$container"; } > "$d/Gate.swift"
{ printf 'import CoreData\nfunc exerciseReconciliationRead(_ dbBackgroundContext: NSManagedObjectContext, onRows: ([InstalledApp]) throws -> Void) throws {\n'; grep -F 'let installedApps: [InstalledApp] = try dbBackgroundContext.fetch(InstalledApp.fetchRequest())' "$manager"; printf 'try onRows(installedApps)\n}\n'; } > "$d/Reconciliation.swift"
swiftc -swift-version 5 -parse-as-library "$d/Legacy.swift" "$d/Attempt.swift" "$d/Gate.swift" "$d/Reconciliation.swift" scripts/tests/startup-retention/StartupRegression.swift -o "$d/check"
"$d/check"
