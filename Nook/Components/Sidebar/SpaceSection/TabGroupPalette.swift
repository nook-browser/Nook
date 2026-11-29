// Licensed under GPL-3.0. See LICENSE.
//
//  TabGroupPalette.swift
//  Nook
//
//  How an extension's tab group mark is drawn in the sidebar: its colors, and which rows' bars join. Foundation
//  only, so `scripts/tests/TabGroupPaletteCheck.swift` can compile and check it.
//

import Foundation

enum TabGroupPalette {
    /// Chrome's tab group colors by the name `tabGroups.Color` gives them: the Google palette shades Chrome draws a
    /// group in, for light and for dark appearance. Also `claude`, Claude's own orange in both: the app tints the Claude
    /// extension's groups with it, and an extension that sets that name as a group's color gets this orange too.
    /// ponytail: taken from Chromium's group color mixer as it was before the 2023 refresh; compare with today's
    /// Chrome if a color reads wrong.
    private static let colors: [String: (light: String, dark: String)] = [
        "grey": grey,
        "blue": ("#1A73E8", "#8AB4F8"),
        "red": ("#D93025", "#F28B82"),
        "yellow": ("#F9AB00", "#FDD663"),
        "green": ("#188038", "#81C995"),
        "pink": ("#B80672", "#FF8BCB"),
        "purple": ("#A142F4", "#C58AF9"),
        "cyan": ("#007B83", "#78D9EC"),
        "orange": ("#FA903E", "#FCAD70"),
        "claude": ("#D97757", "#D97757"),
    ]

    private static let grey = (light: "#5F6368", dark: "#DADCE0")

    /// The `#RRGGBB` of a group color for one appearance; a name not listed is grey.
    static func hex(_ name: String, dark: Bool) -> String {
        let pair = colors[name] ?? grey
        return dark ? pair.dark : pair.light
    }
}

enum TabGroupRun {
    /// Whether the bar of row `index` joins the bars of the rows above and below it: a run of neighbouring rows with
    /// an equal mark draws one bar, and a row with no mark or another group's ends it. A mark that carries its group
    /// keeps two groups with an equal title and color apart.
    static func joins<Mark: Equatable>(_ marks: [Mark?], at index: Int) -> (above: Bool, below: Bool) {
        guard let mark = marks[index] else { return (false, false) }
        return (index > 0 && marks[index - 1] == mark, index + 1 < marks.count && marks[index + 1] == mark)
    }
}
