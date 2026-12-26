"""Bounded artwork lookahead and task ownership from the shipping Browse source."""
from pathlib import Path
import subprocess, tempfile, os

root = Path(__file__).resolve().parents[1]
browse = (root / "AltStore/Browse/BrowseViewController.swift").read_text()
featured = (root / "AltStore/Browse/FeaturedViewController.swift").read_text()
card = (root / "AltStore/Components/AppCardCollectionViewCell.swift").read_text()
delegate = (root / "AltStore/AppDelegate.swift").read_text()

for controller in [browse, featured]:
    assert "super.scrollViewDidScroll" not in controller
    assert "maybeLoadMore()" in controller
    for action in ["activate", "deactivate", "clear", "update"]:
        assert f"BrowseArtworkWarmer.shared.{action}(" in controller
    assert "ImagePipeline.shared.cache[" in controller
    assert "priority: .high" in controller
assert "BrowseArtworkWarmer.shared.prioritizeVisible(imageURL)" in card
assert "incomingApps.prefix(12)" in browse and "incomingSources.prefix(4)" in browse
assert "await reader.perform {" in browse and "newBackgroundContext()" in browse
assert "try Task.checkCancellation()" in browse and "self.revision == token" in browse
assert "guard canWarm, resolver == nil" in browse
assert "path.status == .satisfied && !path.isExpensive && !path.isConstrained" in browse
assert "!path.usesInterfaceType(.cellular)" in browse
for flag in ["allowsCellularAccess", "allowsExpensiveNetworkAccess", "allowsConstrainedNetworkAccess"]:
    assert f"urlRequest.{flag} = false" in browse
assert "UIApplication.willResignActiveNotification" in browse
assert "pipeline.data(for: request)" in browse and "priority: .low" in browse
assert "ImageProcessors.Resize(size: CGSize(width: 250, height: 500))" in browse
assert "ImageProcessors.Resize(size: CGSize(width: 250, height: 500))" in card
assert 'DataCache(name: "io.sidestore.Nuke")' in delegate
assert "dataCache.sizeLimit = 512 * 1024 * 1024" in delegate

start = browse.index("enum ArtworkLookahead {")
end = browse.index("@MainActor\nfinal class BrowseArtworkWarmer", start)
production = browse[start:end]

fixture = r'''
import Foundation
// SHIPPING_IMPLEMENTATION
typealias Candidate = ArtworkWarmupCandidate
let urls = (0..<14_400).map { URL(string: "https://example.invalid/icon/\($0)")! }
let candidates = urls.map { Candidate(url: $0, destination: .memory) }
precondition(ArtworkLookahead.rows(count: 0, visible: [], forward: true).isEmpty)
precondition(ArtworkLookahead.rows(count: 5, visible: [], forward: true) == [0,1,2,3,4])
precondition(ArtworkLookahead.rows(count: 100, visible: [4,5,6], forward: true) == Array(7...16) + [3,2])
precondition(ArtworkLookahead.rows(count: 100, visible: [10,11], forward: false) == Array((0..<10).reversed()) + [12,13])
precondition(ArtworkLookahead.rows(count: 10, visible: [-1, 8,9, 10], forward: true) == [7,6])
precondition(ArtworkLookahead.rows(count: Int.max, visible: [Int.max-2, Int.max-1], forward: true) == [Int.max-3, Int.max-4])
var window = ArtworkWarmupWindow()
precondition(window.replace([candidates[0], .init(url: urls[0], destination: .disk)] + candidates).isEmpty)
precondition(window.desired.count == 24 && window.desired[0].destination == .memory)
let old1 = window.begin()!, old2 = window.begin()!
precondition(window.begin() == nil && old1.candidate.url != old2.candidate.url)
let retired = window.replace(Array(candidates[100..<130]))
precondition(Set(retired) == Set([old1.token,old2.token]))
precondition(window.begin() == nil, "Cancellation has not actually completed yet")
precondition(window.replace(Array(candidates[100..<130])).isEmpty, "Do not cancel an already retiring task twice")
precondition(window.finish(old1.token))
let new1 = window.begin()!
precondition(new1.candidate.url == urls[100])
precondition(!window.finish(old1.token), "Late old completion must not release a fresh slot")
precondition(window.begin() == nil)
precondition(window.finish(old2.token))
let new2 = window.begin()!
precondition(window.cancelVisible(new2.candidate.url) == [new2.token])
precondition(window.begin() == nil)
precondition(window.finish(new2.token))
let replacement = window.begin()!
precondition(replacement.candidate.url != new2.candidate.url)
precondition(window.finish(new1.token) && window.finish(replacement.token))
_ = window.replace([])
precondition(window.begin() == nil, "Offline or inactive window performs no work")
_ = window.replace([candidates[45]])
let failure = window.begin()!
_ = window.finish(failure.token)
precondition(window.begin() == nil, "A failed image cannot create an unbounded retry loop")
_ = window.replace([candidates[45]])
precondition(window.begin() == nil)
_ = window.replace([])
_ = window.replace([candidates[45]])
let retry = window.begin()!
_ = window.finish(retry.token)
precondition(window.begin() == nil, "Leaving/re-entering a window permits one retry")

var maxPending = 0, started = 0
for viewport in stride(from: 0, to: urls.count, by: 6) {
    let visible = Array(viewport..<min(viewport + 4, urls.count))
    let desired = ArtworkLookahead.rows(count: urls.count, visible: visible, forward: true)
    precondition(desired.count <= 12 && Set(desired).isDisjoint(with: Set(visible)))
    let next = desired.map { candidates[$0] }
    let cancelled = window.replace(next)
    for token in cancelled { precondition(window.finish(token)) }
    while let flight = window.begin() { started += 1; precondition(window.active[flight.token] == flight.candidate) }
    maxPending = max(maxPending, window.active.count)
    precondition(window.active.count <= 2 && window.desired.count <= 24)
    // Let exactly one transfer finish; repeated viewport updates and
    // cancellation exercise real production state, not a fake queue.
    if let token = window.active.keys.first { precondition(window.finish(token)) }
}
let abandoned = window.replace([])
for token in abandoned { precondition(window.finish(token)) }
precondition(window.active.isEmpty && window.begin() == nil)
print("PASS: 14,400 URLs / 2,400 viewport steps; peak \(maxPending) outstanding, \(started) starts; bounded lookahead, dedup, cancellation ownership, visible priority, failure retry and offline/restart.")
'''
with tempfile.TemporaryDirectory() as d:
    path = Path(d) / "main.swift"
    path.write_text(fixture.replace("// SHIPPING_IMPLEMENTATION", production))
    exe = Path(d) / "warmup"
    subprocess.run(["swiftc", "-swift-version", "5", str(path), "-o", str(exe)], check=True, timeout=90)
    subprocess.run([str(exe)], check=True, timeout=25)
