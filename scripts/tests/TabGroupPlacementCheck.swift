// Licensed under GPL-3.0. See LICENSE.
// swiftc Nook/Managers/ExtensionManager/TabGroupPlacement.swift scripts/tests/TabGroupPlacementCheck.swift -o /tmp/tgpl && /tmp/tgpl

import Foundation

@main
struct TabGroupPlacementCheck {
    static func main() {
        let ids = (0..<6).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }
        let (a, b, c, d, e, f) = (ids[0], ids[1], ids[2], ids[3], ids[4], ids[5])
        func placed(_ heads: [UUID: UUID?], _ told: Set<UUID>) -> [[UUID]] {
            TabGroupPlacement.newlyPlaced(heads, after: told).map { [$0.item, $0.head] }
        }

        // The group's first tab is its own head and stays; the tabs that join go under it, in id order.
        precondition(placed([a: a, c: a, b: a], []) == [[b, a], [c, a]], "\(placed([a: a, c: a, b: a], []))")
        // A tab marked before moves no more, whatever its head now is; a new one still does.
        precondition(placed([a: a, b: a, c: a], [a, b]) == [[c, a]])
        precondition(placed([a: c, b: c, c: c], [a, b]).isEmpty, "the head changed: nothing joined")
        // No head Nook could tie to a tab: nothing to place under.
        precondition(placed([d: nil, e: d], []) == [[e, d]])
        precondition(placed([d: nil], []).isEmpty)
        // A tab that left its group and joins again is new again: each change is read against the one before it.
        var told = Set<UUID>()
        var steps: [[[UUID]]] = []
        for heads: [UUID: UUID?] in [[a: a, f: a], [a: a], [a: a, f: a]] {
            steps.append(placed(heads, told))
            told = Set(heads.keys)
        }
        precondition(steps == [[[f, a]], [], [[f, a]]], "\(steps)")
        precondition(placed([:], [a, b]).isEmpty)
        print("TabGroupPlacementCheck passed")
    }
}
