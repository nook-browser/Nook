// Licensed under GPL-3.0. See LICENSE.
////
//  TabsController+Sync.swift
//  Nook
//
//  Applies remote sync batches through the same apply(_:) path the tab
//  organizer uses, so selection moves, session teardown, compositor refresh
//  and saving all behave exactly as they do for any other tree change.
//

import Foundation
import NookSync
import NookTabsCore

extension TabsController: CloudSyncEngineDelegate {
    public var syncCurrentTree: TabTree { tree }

    public func syncApplyRemote(_ batch: RemoteBatch) {
        let (merged, changed) = SyncMerge.merge(batch, into: tree)
        guard changed else { return }
        applySyncTree(merged)
    }

    public func syncFetchDidComplete() {
        var repaired = tree
        guard repaired.repair(ensureUserSpace: true) else { return }
        applySyncTree(repaired)
    }

    private func applySyncTree(_ target: TabTree) {
        func dataStore(in tree: TabTree, for itemID: UUID) -> UUID? {
            tree.spaceID(of: itemID).flatMap { tree.dataStoreID(for: $0) }
        }
        // Compare effective store IDs before swapping trees, including descendants
        // whose own row was unchanged when their folder crossed spaces.
        let affected = sessions.map(\.itemID).filter { id in
            target.item(id) != nil && dataStore(in: tree, for: id) != dataStore(in: target, for: id)
        }
        let previous = tree
        applyTreeChange(SyncMerge.change(from: previous, to: target), tombstoneSyncedRemovals: false)
        for window in regularWindows {
            guard let spaceID = window.spaceID, tree.space(spaceID) != nil else {
                if let fallback = tree.orderedSpaces.first(where: { !$0.isAgent }) {
                    setSpace(fallback.id, in: window)
                }
                continue
            }
            for (space, item) in window.selectedItemBySpace where space != spaceID && tree.spaceID(of: item) != space {
                window.selectedItemBySpace[space] = nil
            }
            if let split = window.split,
               tree.spaceID(of: split.leftItemID) != spaceID || tree.spaceID(of: split.rightItemID) != spaceID {
                window.split = nil
            }
            if let selected = window.selectedItemID, tree.spaceID(of: selected) != spaceID {
                moveSelectionOff([selected], in: [window])
            }
            if previous.dataStoreID(for: spaceID) != tree.dataStoreID(for: spaceID) {
                sessionDelegate?.windowSpaceChanged(window)
            }
            mirror(window)
            window.refreshCompositor()
        }
        unloadPagesOnWrongDataStore(affected)
        save()
    }

    public func syncDisabledRemotely() {
        settings.syncEnabled = false
    }
}
