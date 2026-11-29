// Licensed under GPL-3.0. See LICENSE.
// swiftc Packages/NookWeb/Sources/NookWeb/TabGroupMark.swift Nook/Components/Sidebar/SpaceSection/TabGroupPalette.swift \
//        scripts/tests/TabGroupPaletteCheck.swift -o /tmp/tgp && /tmp/tgp

import Foundation

@main
struct TabGroupPaletteCheck {
    static func main() {
        let names = ["grey", "blue", "red", "yellow", "green", "pink", "purple", "cyan", "orange"]
        let light = names.map { TabGroupPalette.hex($0, dark: false) }
        let dark = names.map { TabGroupPalette.hex($0, dark: true) }
        // Every one of Chrome's nine colors is its own, in each appearance, and differs between them.
        precondition(Set(light).count == names.count, "light colors collide: \(light)")
        precondition(Set(dark).count == names.count, "dark colors collide: \(dark)")
        for (name, (l, d)) in zip(names, zip(light, dark)) {
            precondition(l != d, "\(name) has one value for both appearances")
            precondition(l.count == 7 && l.hasPrefix("#") && d.count == 7 && d.hasPrefix("#"), "\(name): \(l) \(d)")
        }
        precondition(TabGroupPalette.hex("orange", dark: false) == "#FA903E")
        precondition(TabGroupPalette.hex("orange", dark: true) == "#FCAD70")
        // Claude's own orange, one value for both appearances, for the groups the app tints so.
        precondition(TabGroupPalette.hex("claude", dark: false) == "#D97757")
        precondition(TabGroupPalette.hex("claude", dark: true) == "#D97757")
        // A name Chrome does not have draws as grey.
        for unknown in ["", "magenta", "Orange", "grey "] {
            precondition(TabGroupPalette.hex(unknown, dark: false) == TabGroupPalette.hex("grey", dark: false), unknown)
            precondition(TabGroupPalette.hex(unknown, dark: true) == TabGroupPalette.hex("grey", dark: true), unknown)
        }
        // A run of neighbouring rows with an equal mark draws one bar; a row without a mark, or another group, ends it.
        let rows: [String?] = ["claude", "claude", "claude", "mcp", nil, "mcp", "mcp"]
        let joins = rows.indices.map { TabGroupRun.joins(rows, at: $0) }
        precondition(joins.map(\.above) == [false, true, true, false, false, false, true], "above: \(joins.map(\.above))")
        precondition(joins.map(\.below) == [true, true, false, false, false, true, false], "below: \(joins.map(\.below))")
        precondition(TabGroupRun.joins(["claude"], at: 0) == (false, false), "a lone row")
        precondition(TabGroupRun.joins([String?.none, nil], at: 0) == (false, false), "rows without a mark never join")
        // Two groups with an equal title and color are told apart by their head: neighbouring rows of two never join.
        let one = UUID(), two = UUID()
        let untitled = { (group: UUID) in TabGroupMark(title: "", color: "claude", group: group) }
        precondition(TabGroupRun.joins([untitled(one), untitled(two)], at: 0) == (false, false), "two groups joined")
        precondition(TabGroupRun.joins([untitled(one), untitled(one)], at: 0) == (false, true), "one group split")
        print("TabGroupPaletteCheck passed")
    }
}
