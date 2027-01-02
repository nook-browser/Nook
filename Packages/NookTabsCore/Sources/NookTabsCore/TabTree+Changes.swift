// Licensed under GPL-3.0. See LICENSE.
import Foundation

/// Every edit to the tree. Each method validates first and leaves the tree untouched when it
/// throws, and returns the `Change` that undoes it.
extension TabTree {
    // MARK: - Undo

    /// Restores the recorded values and returns the change that redoes this one.
    @discardableResult
    public mutating func apply(_ change: Change, tombstoneSyncedRemovals: Bool = false,
                               now: Date = Date()) -> Change {
        // Classify before applying any parent changes, including undo of a moved subtree.
        let localRemovals = tombstoneSyncedRemovals ? Set(change.items.compactMap { id, row in
            row == nil && item(id) != nil && scope(of: id) == .synced ? id : nil
        }) : []
        var redo = Change()
        for (id, value) in change.spaces {
            redo.spaces[id] = .some(spaces[id])
            spaces[id] = value
        }
        for (id, value) in change.items {
            redo.items[id] = .some(items[id])
            if localRemovals.contains(id), var item = items[id] {
                item.deletedAt = now
                item.modifiedAt = now
                items[id] = item
            } else {
                items[id] = value
            }
        }
        if tombstoneSyncedRemovals {
            // Resolve restored rows against the final ancestry, including restored folders.
            for (id, value) in change.items where value != nil && scope(of: id) == .synced {
                let replaced = redo.items[id] ?? nil
                items[id]?.modifiedAt = max(now, replaced?.modifiedAt ?? now)
            }
        }
        return redo
    }

    // MARK: - Items

    @discardableResult
    public mutating func createTab(id: UUID = UUID(), url: URL, title: String, in parent: Parent, after: UUID?, now: Date = Date()) throws -> Change {
        try validate(parent: parent, placing: nil, isFolder: false)
        var change = Change()
        let order = placeKey(in: parent, after: after, excluding: id, change: &change, now: now)
        record(&change, item: Item(id: id, parent: parent, order: order, kind: .tab(url: url, pageTitle: title), modifiedAt: now))
        return change
    }

    @discardableResult
    public mutating func createFolder(id: UUID = UUID(), title: String, in parent: Parent, after: UUID?, live: LiveSource? = nil, now: Date = Date()) throws -> Change {
        try validate(parent: parent, placing: nil, isFolder: true)
        var change = Change()
        let order = placeKey(in: parent, after: after, excluding: id, change: &change, now: now)
        record(&change, item: Item(id: id, parent: parent, order: order, kind: .folder, customTitle: title, modifiedAt: now, live: live))
        return change
    }

    /// Moves an item (and its subtree) under `parent`, directly after `after` (nil = first).
    ///
    /// `currentURL` is the page a tab currently shows. Moving a tab from the device scope into the
    /// synced scope makes it the home URL; moving out makes it the restore URL.
    @discardableResult
    public mutating func move(_ id: UUID, to parent: Parent, after: UUID?, currentURL: URL? = nil, now: Date = Date()) throws -> Change {
        guard var moving = item(id) else { throw TreeError.missingItem }
        // An orphan temporarily parked in Tabs may jump back to its original
        // section. Don't let an explicit drop inherit that temporary placement.
        if case .folder(let host) = parent, hasRepairPlacement(inAncestryOf: host) {
            throw TreeError.missingParent
        }
        // Trails live in the Tabs section only. Moving into pinned or favorites flattens every
        // trail in the moved subtree, parents first, so each child lands right after its parent.
        // A parent tab moved alone leaves its children in its place and validates as a plain tab;
        // nothing in pinned or favorites can sit inside its subtree, so no cycle check is lost.
        let trails = sectionOf(parent).map(Self.isSynced) == true
            ? subtree(of: id).filter { items[$0]?.isFolder == false && hasChildren($0) } : []
        try validate(parent: parent, placing: trails.first == id ? nil : id, isFolder: moving.isFolder)
        let before = scope(of: id)
        var change = Change()
        for trail in trails { promoteChildren(of: trail, change: &change, now: now) }
        moving.order = placeKey(in: parent, after: after, excluding: id, change: &change, now: now)
        moving.parent = parent
        moving.repairPlacement = nil
        moving.modifiedAt = now
        record(&change, item: moving)
        if let currentURL, case .tab(_, let title) = moving.kind, scope(of: id) != before {
            moving.kind = .tab(url: currentURL, pageTitle: title)
            record(&change, item: moving)
        }
        return change
    }

    @discardableResult
    public mutating func rename(_ id: UUID, customTitle: String?, now: Date = Date()) throws -> Change {
        guard var target = item(id) else { throw TreeError.missingItem }
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        target.customTitle = (trimmed?.isEmpty ?? true) ? nil : trimmed
        guard target != items[id] else { return Change() }
        target.modifiedAt = now
        var change = Change()
        record(&change, item: target)
        return change
    }

    @discardableResult
    public mutating func setURL(_ id: UUID, _ url: URL, now: Date = Date()) throws -> Change {
        guard var target = item(id) else { throw TreeError.missingItem }
        guard case .tab(let old, let title) = target.kind else { throw TreeError.notATab }
        guard old != url else { return Change() }
        target.kind = .tab(url: url, pageTitle: title)
        target.modifiedAt = now
        var change = Change()
        record(&change, item: target)
        return change
    }

    @discardableResult
    public mutating func setPageTitle(_ id: UUID, _ title: String, now: Date = Date()) throws -> Change {
        guard var target = item(id) else { throw TreeError.missingItem }
        guard case .tab(let url, let old) = target.kind else { throw TreeError.notATab }
        guard old != title else { return Change() }
        target.kind = .tab(url: url, pageTitle: title)
        target.modifiedAt = now
        var change = Change()
        record(&change, item: target)
        return change
    }

    /// Removes an item and its subtree. Synced items become tombstones so a future sync can send
    /// the delete; device items are removed. Returns the undo change and the closed records.
    /// `promotingChildren` closes a parent tab alone: its children first move up into its place.
    public mutating func close(_ id: UUID, promotingChildren: Bool = false, now: Date = Date()) throws -> (change: Change, closed: ClosedEntry) {
        guard let target = item(id), let section = section(of: id) else { throw TreeError.missingItem }
        var change = Change()
        if promotingChildren, !target.isFolder { promoteChildren(of: id, change: &change, now: now) }
        let ids = subtree(of: id)
        let closedItems = ids.compactMap { items[$0] }
        for itemID in ids { remove(&change, itemID: itemID, now: now) }
        return (change, ClosedEntry(items: closedItems, section: section, closedAt: now))
    }

    /// Puts closed records back with their original ids. The root returns to its original parent
    /// when that still accepts it, else the root of its original section, else `fallback`.
    public mutating func reopen(_ entry: ClosedEntry, fallback: Parent, now: Date = Date()) throws -> Change {
        guard let root = entry.items.first else { throw TreeError.missingItem }
        let height = Self.height(of: root.id, in: entry.items)
        let candidates: [Parent] = [root.parent, entry.section, fallback]
        guard let parent = candidates.first(where: { canPlace(entryRoot: root, entryItems: entry.items, height: height, under: $0) }) else {
            throw TreeError.missingParent
        }
        var change = Change()
        for var restored in entry.items {
            if restored.id == root.id {
                restored.parent = parent
                if parent != root.parent || children(of: parent).contains(where: { $0.order == restored.order }) {
                    restored.order = placeKey(in: parent, after: children(of: parent).last?.id, excluding: root.id, change: &change, now: now)
                }
            }
            restored.deletedAt = nil
            restored.modifiedAt = now
            record(&change, item: restored)
        }
        return change
    }

    /// Puts archived records back with their original ids, the root first in `spaceID`'s tabs section.
    public mutating func restore(_ records: [Item], toTopOf spaceID: UUID, now: Date = Date()) throws -> Change {
        guard let root = records.first else { throw TreeError.missingItem }
        let parent = Parent.tabs(spaceID: spaceID)
        try validate(parent: parent, placing: nil, isFolder: root.isFolder)
        var change = Change()
        for var restored in records {
            if restored.id == root.id {
                restored.parent = parent
                restored.repairPlacement = nil
                restored.order = placeKey(in: parent, after: nil, excluding: root.id, change: &change, now: now)
            }
            restored.deletedAt = nil
            restored.modifiedAt = now
            record(&change, item: restored)
        }
        return change
    }

    // MARK: - Spaces

    @discardableResult
    public mutating func createSpace(id: UUID = UUID(), name: String, icon: String, accentHex: String, after: UUID?, dataStoreID: UUID? = nil, profileName: String? = nil, now: Date = Date()) -> Change {
        var change = Change()
        let siblings = orderedSpaces
        let after = placement(after, among: siblings, isAgent: SpaceRecord.isAgentIcon(icon))
        let order = key(after: after, among: siblings) ?? renumberSpaces(siblings, insertingAfter: after, change: &change, now: now)
        record(&change, space: SpaceRecord(id: id, name: name, icon: icon, accentHex: accentHex, order: order, modifiedAt: now, dataStoreID: dataStoreID, profileName: profileName))
        return change
    }

    @discardableResult
    public mutating func updateSpace(_ id: UUID, name: String? = nil, icon: String? = nil, accentHex: String? = nil, now: Date = Date()) throws -> Change {
        guard var target = space(id) else { throw TreeError.missingSpace }
        if let name { target.name = name }
        if let icon { target.icon = icon }
        if let accentHex {
            target.accentHex = accentHex
            // An accent picked elsewhere (Settings > Spaces) moves the theme's color with it.
            if target.theme != nil, target.accentHex != spaces[id]?.accentHex {
                target.theme?.points = SpaceTheme(accentHex: accentHex).points
            }
        }
        guard target != spaces[id] else { return Change() }
        target.modifiedAt = now
        var change = Change()
        record(&change, space: target)
        return change
    }

    /// Sets a space's theme and the accent derived from it, so dots and folder icons follow.
    @discardableResult
    public mutating func setTheme(_ id: UUID, theme: SpaceTheme, now: Date = Date()) throws -> Change {
        guard var target = space(id) else { throw TreeError.missingSpace }
        target.theme = theme
        target.accentHex = SpaceTheme.accentColor(theme.points[0]).hex
        guard target != spaces[id] else { return Change() }
        target.modifiedAt = now
        var change = Change()
        record(&change, space: target)
        return change
    }

    /// Reorders a space, placing it directly after `after` (nil = first).
    @discardableResult
    public mutating func moveSpace(_ id: UUID, after: UUID?, now: Date = Date()) throws -> Change {
        guard var target = space(id) else { throw TreeError.missingSpace }
        var change = Change()
        let siblings = orderedSpaces.filter { $0.id != id }
        let after = placement(after, among: siblings, isAgent: target.isAgent)
        target.order = key(after: after, among: siblings) ?? renumberSpaces(siblings, insertingAfter: after, change: &change, now: now)
        target.modifiedAt = now
        record(&change, space: target)
        return change
    }

    /// Deletes a space and closes everything in it as one closed entry per section root.
    public mutating func deleteSpace(_ id: UUID, now: Date = Date()) throws -> (change: Change, closed: [ClosedEntry]) {
        guard var target = space(id) else { throw TreeError.missingSpace }
        // The Agent space borrows another space's logins, so it is never the last one left.
        guard orderedSpaces.contains(where: { $0.id != id && !$0.isAgent }) else { throw TreeError.lastSpace }
        var change = Change()
        var closed: [ClosedEntry] = []
        for section in [Parent.favorites(spaceID: id), .pinned(spaceID: id), .tabs(spaceID: id)] {
            for root in children(of: section) {
                let result = try close(root.id, now: now)
                change.merge(result.change)
                closed.append(result.closed)
            }
        }
        target.deletedAt = now
        target.modifiedAt = now
        record(&change, space: target)
        return (change, closed)
    }

    // MARK: - Validation

    /// Throws when `parent` cannot hold the item. `placing` is the id being moved (nil for new).
    func validate(parent: Parent, placing id: UUID?, isFolder: Bool) throws {
        switch parent {
        case .favorites(let spaceID):
            guard space(spaceID) != nil else { throw TreeError.missingSpace }
            if isFolder { throw TreeError.folderInFavorites }
        case .pinned(let spaceID), .tabs(let spaceID):
            guard space(spaceID) != nil else { throw TreeError.missingSpace }
        case .folder(let folderID):
            guard let host = item(folderID) else { throw TreeError.missingParent }
            guard let chain = folderChain(of: folderID) else { throw TreeError.cycle }
            if let id, id == folderID || chain.folders.contains(id) { throw TreeError.cycle }
            if host.isFolder {
                if case .favorites = chain.section { throw TreeError.folderInFavorites }
            } else {
                // A trail: a tab in the Tabs section holding tabs.
                guard case .tabs = chain.section else { throw TreeError.childOutsideTabs }
                if isFolder { throw TreeError.folderInTab }
            }
            // The new position sits inside the folder plus its ancestors.
            let depth = chain.folders.count + 1
            let height = id.map { folderHeight(of: $0) } ?? (isFolder ? 1 : 0)
            // Folder levels on the deepest path: ancestors, the new parent, and the moved subtree.
            if depth + height > Self.maxFolderDepth { throw TreeError.tooDeep }
        }
    }

    // MARK: - Helpers

    private mutating func record(_ change: inout Change, item: Item) {
        if change.items[item.id] == nil { change.items[item.id] = .some(items[item.id]) }
        items[item.id] = item
    }

    mutating func record(_ change: inout Change, space: SpaceRecord) {
        if change.spaces[space.id] == nil { change.spaces[space.id] = .some(spaces[space.id]) }
        spaces[space.id] = space
    }

    private mutating func remove(_ change: inout Change, itemID: UUID, now: Date) {
        guard var target = items[itemID] else { return }
        if change.items[itemID] == nil { change.items[itemID] = .some(target) }
        if scope(of: itemID) == .synced {
            target.deletedAt = now
            target.modifiedAt = now
            items[itemID] = target
        } else {
            items[itemID] = nil
        }
    }

    /// Moves a tab's children up into its place, right after it, in their order.
    private mutating func promoteChildren(of id: UUID, change: inout Change, now: Date) {
        guard let host = items[id] else { return }
        var after = id
        for child in children(of: .folder(itemID: id)) {
            var moved = child
            moved.order = placeKey(in: host.parent, after: after, excluding: child.id, change: &change, now: now)
            moved.parent = host.parent
            moved.modifiedAt = now
            record(&change, item: moved)
            after = child.id
        }
    }

    /// The section a parent value belongs to.
    func sectionOf(_ parent: Parent) -> Parent? {
        if case .folder(let id) = parent { return section(of: id) }
        return parent
    }

    static func isSynced(_ section: Parent) -> Bool {
        switch section {
        case .favorites, .pinned: return true
        case .tabs, .folder: return false
        }
    }

    /// A key for a new position after `after` among `parent`'s children. Renumbers the siblings
    /// (recorded in `change`) when no key fits between the neighbors.
    private mutating func placeKey(in parent: Parent, after: UUID?, excluding id: UUID, change: inout Change, now: Date) -> OrderKey {
        let siblings = children(of: parent).filter { $0.id != id }
        let index = after.flatMap { a in siblings.firstIndex(where: { $0.id == a }) }.map { $0 + 1 } ?? 0
        let lower = index > 0 ? siblings[index - 1].order : nil
        let upper = index < siblings.count ? siblings[index].order : nil
        if let key = OrderKey.between(lower, upper) { return key }
        let keys = OrderKey.sequence(count: siblings.count + 1)
        var k = 0
        for (i, sibling) in siblings.enumerated() {
            if i == index { k += 1 }
            var renumbered = sibling
            renumbered.order = keys[k]
            renumbered.modifiedAt = now
            record(&change, item: renumbered)
            k += 1
        }
        return keys[index]
    }

    /// Where a space goes: the Agent space after every other, any other space ahead of it.
    private func placement(_ after: UUID?, among siblings: [SpaceRecord], isAgent: Bool) -> UUID? {
        if isAgent { return siblings.last?.id }
        guard let after, space(after)?.isAgent == true else { return after }
        return siblings.last { !$0.isAgent }?.id
    }

    private func key(after: UUID?, among siblings: [SpaceRecord]) -> OrderKey? {
        let index = after.flatMap { a in siblings.firstIndex(where: { $0.id == a }) }.map { $0 + 1 } ?? 0
        let lower = index > 0 ? siblings[index - 1].order : nil
        let upper = index < siblings.count ? siblings[index].order : nil
        return OrderKey.between(lower, upper)
    }

    private mutating func renumberSpaces(_ siblings: [SpaceRecord], insertingAfter after: UUID?, change: inout Change, now: Date) -> OrderKey {
        let index = after.flatMap { a in siblings.firstIndex(where: { $0.id == a }) }.map { $0 + 1 } ?? 0
        let keys = OrderKey.sequence(count: siblings.count + 1)
        var k = 0
        for (i, sibling) in siblings.enumerated() {
            if i == index { k += 1 }
            var renumbered = sibling
            renumbered.order = keys[k]
            renumbered.modifiedAt = now
            record(&change, space: renumbered)
            k += 1
        }
        return keys[index]
    }

    private func canPlace(entryRoot root: Item, entryItems: [Item], height: Int, under parent: Parent) -> Bool {
        switch parent {
        case .favorites(let s): return !root.isFolder && space(s) != nil
        case .pinned(let s), .tabs(let s): return space(s) != nil
        case .folder(let f):
            guard accepts(child: root.isFolder, under: f), let chain = folderChain(of: f) else { return false }
            // A closed trail never goes back into pinned (its folder may have moved there).
            let holdsTrail = entryItems.contains { record in !record.isFolder && entryItems.contains { $0.parent == .folder(itemID: record.id) } }
            if holdsTrail, Self.isSynced(chain.section) { return false }
            return chain.folders.count + 1 + height <= Self.maxFolderDepth
        }
    }

    static func height(of rootID: UUID, in records: [Item]) -> Int {
        let folders = Set(records.filter(\.isFolder).map(\.id))
        return nestingHeight(of: rootID, isFolder: { folders.contains($0) }, children: Dictionary(grouping: records, by: \.parent))
    }
}

/// A closed subtree, root first, with the values it had when closed.
public struct ClosedEntry: Codable, Hashable, Sendable {
    public var items: [Item]
    /// The section the root was in when closed.
    public var section: Parent
    public var closedAt: Date
    /// Set when only the page of a pinned tab or favorite closed and the item stayed. Reopening
    /// brings that page back; `items` holds the record in case the item is deleted later.
    public var endedPage: OpenPage?
    /// Items that were guarded (`DeviceState.guarded`) when closed; reopening or restoring marks them again.
    /// Optional because files written before guarded tabs have no such key.
    public var guarded: Set<UUID>?

    public init(items: [Item], section: Parent, closedAt: Date, endedPage: OpenPage? = nil) {
        self.items = items
        self.section = section
        self.closedAt = closedAt
        self.endedPage = endedPage
    }

    /// Keeps the marks in `marks` that belong to this entry's items. Read them before the close,
    /// which prunes them from `DeviceState`.
    public mutating func carry(_ marks: Set<UUID>) {
        let own = marks.intersection(items.map(\.id))
        guarded = own.isEmpty ? nil : own
    }
}
