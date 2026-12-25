// Appended to an unmodified production TreeMap.swift in a disposable test file.
// Same-file access is only for checking private invariants after public API calls.
extension TreeMap {
    func checkRepresentation() {
        precondition(root == nil || (root?.parent == nil && root?.color == .black))
        var seen = Set<ObjectIdentifier>()
        func check(_ node: Node?, _ parent: Node?, _ lower: Key?, _ upper: Key?) -> Int {
            guard let node else { return 1 }
            precondition(seen.insert(ObjectIdentifier(node)).inserted && node.parent === parent)
            if let lower { precondition(lower < node.key) }
            if let upper { precondition(node.key < upper) }
            if node.color == .red { precondition(node.left?.color != .red && node.right?.color != .red) }
            let l = check(node.left, node, lower, node.key)
            let r = check(node.right, node, node.key, upper)
            precondition(l == r, "Unequal black height after public mutation")
            return l + (node.color == .black ? 1 : 0)
        }
        _ = check(root, nil, nil, nil)
        precondition(seen.count == count)
    }
}

if CommandLine.arguments.dropFirst().first == "root-delete" {
    // Black successor with no right child, detached from below the old root.
    let tree = TreeMap<Int, Int>()
    for i in 1...6 { tree[i] = i }
    precondition(tree.remove(key: 2) == 2)
    precondition(tree.keys == [1, 3, 4, 5, 6])
    tree.checkRepresentation()
    print("PASS: bounded two-child root deletion")
} else {
    // Deterministic insert/update/remove workloads; compare to an independent
    // Dictionary after every change, including removes of absent keys.
    for seed in UInt64(0)..<12 {
        var state = seed
        func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 32
        }
        let tree = TreeMap<Int, Int>()
        var expected = [Int: Int]()
        for i in 0..<1200 {
            let key = Int(next() % 79)
            if next() % 2 == 0 {
                precondition(tree.insert(key: key, value: i) == expected.updateValue(i, forKey: key))
            } else {
                precondition(tree.remove(key: key) == expected.removeValue(forKey: key))
            }
            tree.checkRepresentation()
            let keys = expected.keys.sorted()
            precondition(tree.keys == keys && tree.values == keys.map { expected[$0]! })
        }
        for key in expected.keys.sorted() { _ = tree.remove(key: key); tree.checkRepresentation() }
        precondition(tree.isEmpty)
    }
    print("PASS: 14,400 deterministic differential mutations and final drains")
}
