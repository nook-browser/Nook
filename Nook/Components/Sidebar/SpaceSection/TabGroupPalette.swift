// Licensed under GPL-3.0. See LICENSE.
//
//  TabGroupPalette.swift
//  Nook
//
//  The colors an extension's tab group mark takes in the sidebar. Foundation only, so
//  `scripts/tests/TabGroupPaletteCheck.swift` can compile and check it.
//

import Foundation

enum TabGroupPalette {
    /// Chrome's tab group colors by the name `tabGroups.Color` gives them: the Google palette shades Chrome draws a
    /// group in, for light and for dark appearance.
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
    ]

    private static let grey = (light: "#5F6368", dark: "#DADCE0")

    /// The `#RRGGBB` of a group color for one appearance; a name Chrome does not have is grey.
    static func hex(_ name: String, dark: Bool) -> String {
        let pair = colors[name] ?? grey
        return dark ? pair.dark : pair.light
    }
}
