"""Test ordinary UI event wiring and the shipping icon request gate."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parents[2]
def read(path): return (root / path).read_text()
for path in ("AltStore/News/NewsViewController.swift", "AltStore/App IDs/AppIDsViewController.swift"):
    source = read(path)
    registrations = [line for line in source.splitlines() if "refreshControl.addTarget" in line]
    assert len(registrations) == 1 and "for: .valueChanged" in registrations[0]
screenshot = read("AltStore/App Detail/Screenshots/AppScreenshotCollectionViewCell.swift")
assert "let reloadImageView: UIButton" in screenshot
assert "reloadImageView.accessibilityLabel = NSLocalizedString(" in screenshot
assert "reloadImageView.addTarget(self" in screenshot and "reloadImageView.addGestureRecognizer" not in screenshot
assert "reloadImageView.heightAnchor.constraint(equalToConstant: 44)" in screenshot
assert "reloadImageView.widthAnchor.constraint(equalToConstant: 44)" in screenshot
icon = read("AltStore/Settings/AltAppIconsViewController.swift")
callback = icon.split("setAlternateIconName(iconName)", 1)[1]
assert "guard iconChangeGate.begin(" in icon
assert "self.iconChangeGate.finish()" in callback
assert "self.currentAlternateIconName = UIApplication.shared.alternateIconName" in callback
assert callback.index("self.currentAlternateIconName = UIApplication.shared.alternateIconName") < callback.index("if let error")
gate = icon[icon.index("struct AlternateIconChangeGate"):icon.index("// MARK: - End alternate icon change coordination")]
with tempfile.TemporaryDirectory() as d:
    src, exe = Path(d)/"main.swift", Path(d)/"verify"
    src.write_text(gate + """
var gate = AlternateIconChangeGate()
precondition(!gate.begin(current: nil, requested: nil))
precondition(gate.begin(current: nil, requested: "a"))
for _ in 0..<100 {
    precondition(!gate.begin(current: "a", requested: "b"))
    precondition(!gate.begin(current: "a", requested: nil))
}
gate.finish()
precondition(!gate.inFlight)
precondition(gate.begin(current: "a", requested: "b"))
gate.finish()
precondition(gate.begin(current: "b", requested: nil))
gate.finish()
precondition(!gate.begin(current: "b", requested: "b"))
print("PASS: alternate icon request gate rejects overlapping and duplicate selections, releases after completion.")
""")
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", str(src), "-o", str(exe)], check=True, timeout=60)
    subprocess.run([str(exe)], check=True, timeout=10)
print("PASS: static UIRefreshControl valueChanged registrations, accessible screenshot retry button, system icon reconciliation.")
