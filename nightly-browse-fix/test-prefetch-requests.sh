#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# Compile the shipping request implementation, not a second copy of its logic.
{ echo 'import Foundation'; sed -n '/^final class CellPrefetchRequests/,$p' "$here/../AltStore/Core/DataSources/CellContentPrefetchingDataSource.swift"; } > "$tmp/Requests.swift"
cat > "$tmp/Regression.swift" <<'SWIFT'
import Foundation

@MainActor final class Signal {
    var fired = false
    var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if fired { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func fire() {
        fired = true
        waiter?.resume()
        waiter = nil
    }
}

@main struct PrefetchRegression {
    @MainActor static func main() async {
        let visible = CellPrefetchRequests<Int>()
        let speculative = CellPrefetchRequests<Int>()
        let started = Signal(), allowOld = Signal(), oldDone = Signal()
        let replaced = Signal(), allowNew = Signal(), newDone = Signal()
        var newID: UUID?
        let oldTask = visible.start(1) { id in
            started.fire()
            await allowOld.wait() // intentionally ignores cancellation
            precondition(Task.isCancelled && !visible.owns(id, for: 1))
            oldDone.fire()
        }
        await started.wait()
        let newTask = visible.start(1) { id in
            newID = id
            replaced.fire()
            await allowNew.wait()
            precondition(!Task.isCancelled && visible.owns(id, for: 1))
            newDone.fire()
        }
        await replaced.wait()
        let cancelledWarmup = speculative.start(1) { _ in fatalError("cancelled warmup should not start") }
        speculative.cancel(1)
        await cancelledWarmup.value
        precondition(!speculative.contains(1))
        allowOld.fire()
        await oldDone.wait()
        await oldTask.value
        precondition(visible.owns(newID!, for: 1))
        allowNew.fire()
        await newDone.wait()
        await newTask.value
        precondition(!visible.contains(1))
        let original = NSObject(), replacement = NSObject()
        precondition(cellPrefetchItemsMatch(original, original))
        precondition(!cellPrefetchItemsMatch(original, replacement))
        precondition(cellPrefetchItemsMatch("value-123", "value-123"))
        precondition(!cellPrefetchItemsMatch("value-123", "value-124"))
        print("PASS: superseded tasks, separate warmup cancellation, final cleanup, object/value identity")
    }
}
SWIFT
python3 - "$tmp/Requests.swift" "$tmp/Regression.swift" "$tmp/regression" <<'PY'
import subprocess, sys
sources = sys.argv[1:3]
executable = sys.argv[3]
subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *sources, "-o", executable],
               check=True, timeout=180)
subprocess.run([executable], check=True, timeout=90)
PY
