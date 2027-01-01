// Licensed under GPL-3.0. See LICENSE.
import Foundation

extension TabTree {
    public static let tombstoneLifetime: TimeInterval = 30 * 24 * 60 * 60

    /// Makes a loaded tree satisfy every rule without dropping live records.
    ///
    /// Tombstones older than `tombstoneLifetime` are purged. An item whose parent is gone, or that
    /// sits in a cycle, moves to the root of its original section when that still exists, else the
    /// first space's tabs section. Folders nested deeper than `maxFolderDepth` are lifted to the
    /// deepest allowed level, and a folder in favorites moves to its space's pinned section. A
    /// child of a tab that cannot hold it (a pinned tab, a favorite, or a folder child) is lifted.
    /// Returns true when anything changed.
    @discardableResult
    public mutating func repair(now: Date = Date(), ensureUserSpace: Bool = false) -> Bool {
        var changed = false

        let cutoff = now.addingTimeInterval(-Self.tombstoneLifetime)
        for (id, s) in Array(spaces) where (s.deletedAt ?? .distantFuture) < cutoff { spaces[id] = nil; changed = true }
        for (id, i) in Array(items) where (i.deletedAt ?? .distantFuture) < cutoff { items[id] = nil; changed = true }

        // Concurrent local last-space checks can both pass before deletions
        // converge. Create a fresh user space, never revive a deleted one.
        if ensureUserSpace && !orderedSpaces.contains(where: { !$0.isAgent }) {
            createSpace(name: "Personal", icon: "house", accentHex: "#7C7C7C", after: nil, now: now)
            changed = true
        }
        guard let firstSpace = orderedSpaces.first(where: { !$0.isAgent }) ?? orderedSpaces.first else { return changed }
        let fallback = Parent.tabs(spaceID: firstSpace.id)

        // Restore placements whose missing parent arrived in a later fetch, even
        // if the child itself wasn't fetched again. The marker survives relaunch.
        var restored = true
        while restored {
            restored = false
            for (id, item) in Array(items) where item.deletedAt == nil {
                guard let placement = item.repairPlacement,
                      let root = sectionOf(placement.parent)?.spaceID, space(root) != nil,
                      (try? validate(parent: placement.parent, placing: id, isFolder: item.isFolder)) != nil
                else { continue }
                if case .folder(let parentID) = placement.parent, hasRepairPlacement(inAncestryOf: parentID) { continue }
                items[id]?.parent = placement.parent
                items[id]?.order = placement.order
                items[id]?.repairPlacement = nil
                changed = true
                restored = true
            }
        }

        // Parents and cycles. Repeat until stable: lifting one item can expose a child's problem.
        var pass = true
        while pass {
            pass = false
            for (id, item) in Array(items) where item.deletedAt == nil {
                guard let target = repairedParent(for: id, fallback: fallback) else { continue }
                if target != item.parent {
                    let order = OrderKey.between(children(of: target).last?.order, nil) ?? item.order
                    if case .tabs = target, hasMissingParent(of: item) {
                        items[id]?.repairPlacement = item.repairPlacement ?? .init(parent: item.parent, order: item.order)
                    } else {
                        items[id]?.modifiedAt = now
                    }
                    items[id]?.parent = target
                    items[id]?.order = order
                    pass = true
                    changed = true
                }
            }
        }

        // Depth. Lift the item to the ancestor that keeps it within the limit.
        for (id, item) in Array(items) where item.deletedAt == nil {
            guard let chain = folderChain(of: id) else { continue }
            let allowed = Self.maxFolderDepth - (item.isFolder ? 1 : 0)
            if chain.folders.count > allowed {
                let newParent: Parent = allowed == 0 ? chain.section : .folder(itemID: chain.folders[chain.folders.count - allowed])
                let order = OrderKey.between(children(of: newParent).last?.order, nil) ?? item.order
                items[id]?.parent = newParent
                items[id]?.order = order
                items[id]?.modifiedAt = now
                changed = true
            }
        }
        return changed
    }

    public func hasRepairPlacement(inAncestryOf id: UUID) -> Bool {
        items[id]?.repairPlacement != nil || (folderChain(of: id)?.folders.contains {
            items[$0]?.repairPlacement != nil
        } ?? false)
    }

    private func hasMissingParent(of item: Item) -> Bool {
        switch item.parent {
        case .folder(let id):
            guard self.item(id) != nil, let chain = folderChain(of: item.id) else { return true }
            return chain.folders.contains { self.item($0) == nil } || chain.section.spaceID.flatMap(space) == nil
        case .favorites(let id), .pinned(let id), .tabs(let id):
            return space(id) == nil
        }
    }

    /// The parent an item should have, or nil when it has no live position at all.
    private func repairedParent(for id: UUID, fallback: Parent) -> Parent? {
        guard let item = items[id] else { return nil }
        switch item.parent {
        case .favorites(let spaceID):
            guard space(spaceID) != nil else { return fallback }
            // Favorites hold tabs only; a folder drops into the same space's pinned section.
            return item.isFolder ? .pinned(spaceID: spaceID) : item.parent
        case .pinned(let spaceID), .tabs(let spaceID):
            return space(spaceID) == nil ? fallback : item.parent
        case .folder(let folderID):
            guard let host = self.item(folderID) else {
                return lastKnownSection(of: id).flatMap { liveSection($0) } ?? fallback
            }
            if folderChain(of: id) == nil { return fallback }
            if host.isFolder || accepts(child: item.isFolder, under: folderID) { return item.parent }
            // A folder under a tab stays beside it; a child of a pinned tab or favorite goes to
            // the root of its space's Tabs section, since trails exist only there.
            if case .tabs = section(of: folderID) { return host.parent }
            return section(of: folderID)?.spaceID.flatMap { space($0) != nil ? Parent.tabs(spaceID: $0) : nil } ?? fallback
        }
    }

    /// Follows the chain through tombstoned records to the section it started in.
    private func lastKnownSection(of id: UUID) -> Parent? {
        var visited: Set<UUID> = [id]
        guard var parent = items[id]?.parent else { return nil }
        while case .folder(let folderID) = parent {
            guard visited.insert(folderID).inserted, let folder = items[folderID] else { return nil }
            parent = folder.parent
        }
        return parent
    }

    private func liveSection(_ section: Parent) -> Parent? {
        guard let spaceID = section.spaceID, space(spaceID) != nil else { return nil }
        return section
    }
}
