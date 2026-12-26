"""Run the shipping bounded preview pipeline against controlled Combine producers."""
import pathlib
import subprocess
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
source = (root / "AltStore/Sources/AddSourceViewController.swift").read_text()
batch = source[source.index("private struct SourceCommitState {"):source.index("// Result order follows the recommended URL list")].strip()
assert "return SourcePreviewBatch.ordered(sourceURLs)" in source
assert source.count("field.text ?? \"\"") == 1
assert source.count("#selector(self.sourceAddressChanged(_:))") == 2
assert "UITextField.textDidChangeNotification" not in source
assert ".map { [weak self] results -> [Source] in" in source
assert "configuration.footerMode = (self.viewModel.isLoadingPreview || error != nil)" in source
assert source.count("self.currentPreviewFailure()") == 2
assert source.count("commitState.recordFailure()") == 2 and "if self.commitState.mayDismiss {" in source
assert source.index("guard commitState.begin()") < source.index("for result in self.viewModel.sourcePreviewResults")
fixture = r'''
import Combine
import Foundation
// SHIPPING_IMPLEMENTATION

private var state = SourceCommitState()
precondition(state.begin() && !state.begin()); state.recordFailure()
precondition(!state.mayDismiss); state.end()
precondition(state.begin() && state.mayDismiss); state.end()
precondition(!state.mayDismiss)
enum Failed: Error { case feed }
let urls = (0..<120).map { URL(string: "https://example.invalid/\($0)")! }
let mixed: [(sourceURL: URL, result: Result<Int, Error>)] = [(urls[0], .failure(Failed.feed)), (urls[1], .success(1))]
precondition(SourcePreviewBatch.firstFailure(mixed, current: Set(urls)) != nil)
precondition(SourcePreviewBatch.firstFailure(Array(mixed.reversed()), current: Set(urls)) != nil)
precondition(SourcePreviewBatch.firstFailure(mixed, current: [urls[1]]) == nil)

var active: [Int: PassthroughSubject<Int, Never>] = [:], starts: [Int] = []
var highWater = 0, results: [[Int]] = []
func make(_ n: Int) -> AnyPublisher<Int, Never> {
    precondition(active[n] == nil)
    let subject = PassthroughSubject<Int, Never>()
    starts.append(n); active[n] = subject
    highWater = max(highWater, active.count)
    return subject.handleEvents(receiveCancel: { active[n] = nil }).eraseToAnyPublisher()
}
let ids = Array(0..<120)
let job = SourcePreviewBatch.ordered(ids, make: make).sink { results.append($0) }
precondition(starts == [0,1,2,3])
// Finish newest first so network completion order differs from display order.
while let id = active.keys.max(), let subject = active.removeValue(forKey: id) {
    subject.send(id); subject.send(completion: .finished)
}
precondition(starts == ids && highWater == 4 && results == [ids])
withExtendedLifetime(job) {}
starts.removeAll()
let cancelled = SourcePreviewBatch.ordered(ids, make: make).sink { _ in preconditionFailure("Cancelled batch emitted") }
precondition(active.count == 4)
cancelled.cancel()
precondition(starts.count == 4 && active.isEmpty)
var empty: [[Int]] = []
let noURLs = SourcePreviewBatch.ordered([], make: make).sink { empty.append($0) }
precondition(empty == [[]]); withExtendedLifetime(noURLs) {}
print("PASS: 120 ordered previews, peak four live requests, cancel drops remaining 116, empty and mixed-error states.")
'''
with tempfile.TemporaryDirectory() as d:
    path = pathlib.Path(d) / "main.swift"
    path.write_text(fixture.replace("// SHIPPING_IMPLEMENTATION", batch))
    exe = pathlib.Path(d) / "test"
    subprocess.run(["swiftc", "-swift-version", "5", str(path), "-o", str(exe)], check=True, timeout=90)
    subprocess.run([str(exe)], check=True, timeout=20)
