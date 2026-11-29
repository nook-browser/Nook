// Licensed under GPL-3.0. See LICENSE.
//
//  TabGroupMark.swift
//  Nook
//
//  An extension's tab group as the sidebar marks its tabs. Foundation only, so
//  `scripts/tests/TabGroupPaletteCheck.swift` can compile it with the rule that joins the marks' bars.
//

import Foundation

/// An extension's tab group as the sidebar marks its tabs: the group's title (may be empty), its color by name (one
/// of Chrome's, or one the app gives it), and `group`, the item of the group's head, which tells two groups with an
/// equal title and color apart.
public struct TabGroupMark: Equatable, Sendable {
    public let title: String
    public let color: String
    public let group: UUID?

    public init(title: String, color: String, group: UUID?) {
        self.title = title
        self.color = color
        self.group = group
    }
}
