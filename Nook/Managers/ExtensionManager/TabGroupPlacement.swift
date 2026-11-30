// Licensed under GPL-3.0. See LICENSE.
//
//  TabGroupPlacement.swift
//  Nook
//
//  Which tabs an extension just put in a tab group move under the group's first tab. Foundation only, so
//  `scripts/tests/TabGroupPlacementCheck.swift` can compile and check it.
//

import Foundation

enum TabGroupPlacement {
    /// The tabs of `heads` (a tab to its group's head, the earliest-joined member Nook tied to a tab) that `told`, the
    /// tabs marked before, does not hold, each with a head that is another tab: a tab moves once, when it joins, and a
    /// change of its group's title, color or head moves nothing. In id order, so the same marks place the same way.
    static func newlyPlaced(_ heads: [UUID: UUID?], after told: Set<UUID>) -> [(item: UUID, head: UUID)] {
        heads.compactMap { item, head -> (item: UUID, head: UUID)? in
            guard !told.contains(item), let head, head != item else { return nil }
            return (item, head)
        }
        .sorted { $0.item.uuidString < $1.item.uuidString }
    }
}
