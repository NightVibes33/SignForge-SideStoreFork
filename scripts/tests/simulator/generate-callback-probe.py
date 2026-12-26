#!/usr/bin/env python3
"""Extract just the real old/patched callbacks; the host is a minimal UIKit app."""
import pathlib, re, subprocess, sys
ROOT = pathlib.Path(__file__).resolve().parents[3]
old = "40108a15b2ce21b40fb4fedcd7b5d3c5ab06c5b8"
new = "a6f12ebeb7888cfa252de2286c2d1312b4cd81ed"
source = ["import UIKit\nimport Foundation"]
variants = []
for name in ("Featured", "Browse"):
    path = f"AltStore/Browse/{name}ViewController.swift"
    for revision, tag in ((old, "Old"), (new, "Fixed")):
        raw = subprocess.check_output(["git", "show", f"{revision}:{path}"], cwd=ROOT, text=True)
        match = re.search(r"    override func scrollViewDidScroll\(_ scrollView: UIScrollView\) \{\n.*?\n    \}", raw, re.S)
        assert match, path
        body = match.group()
        assert ("super.scrollViewDidScroll(scrollView)" in body) == (tag == "Old"), body
        cls = name + tag
        source.append(f"final class {cls}: UICollectionViewController {{\n    var count = 0\n    private func maybeLoadMore() {{ count += 1 }}\n{body}\n}}")
        variants.append(cls)

source.append(r"""
@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions opts: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let root = UIViewController()
        root.view.backgroundColor = .white
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        let variant = CommandLine.arguments.last ?? "none"
        DispatchQueue.main.async {
            NSLog("PROBE_BEGIN %@ superclassResponds=%@", variant,
                  UICollectionViewController.instancesRespond(to: #selector(UIScrollViewDelegate.scrollViewDidScroll(_:))) ? "yes" : "no")
            var count = 0
            switch variant {
            // DISPATCH
            default: fatalError("unknown fixture variant")
            }
            precondition(count == 1)
            NSLog("PROBE_DONE %@", variant)
        }
        return true
    }
}
""".replace("// DISPATCH", "\n".join(
    f'case "{cls}": let c = {cls}(collectionViewLayout: UICollectionViewFlowLayout()); c.scrollViewDidScroll(UIScrollView()); count = c.count'
    for cls in variants)))
pathlib.Path(sys.argv[1]).write_text("\n".join(source))
