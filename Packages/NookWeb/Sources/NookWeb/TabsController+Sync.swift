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
        let previous = tree
        applyTreeChange(SyncMerge.change(from: previous, to: target), tombstoneSyncedRemovals: false) { [self] removed in
            reconcileSyncWindows(previous: previous, removed: removed)
        }
    }

    private func reconcileSyncWindows(previous: TabTree, removed: Set<UUID>) {
        func dataStore(in tree: TabTree, for itemID: UUID) -> UUID? {
            tree.spaceID(of: itemID).flatMap { tree.dataStoreID(for: $0) }
        }
        // The new tree is installed. Discard old profile views and interaction state
        // before any selection can activate a fallback or refresh a window.
        var reload: [PageSession] = []
        for page in sessions where !page.isPrivate {
            let id = page.itemID
            guard dataStore(in: previous, for: id) != dataStore(in: tree, for: id) else { continue }
            if page.webView != nil {
                page.unload()
                reload.append(page)
            }
            page.savedHistory = nil
        }
        for window in regularWindows {
            func belongs(_ id: UUID, to space: UUID) -> Bool {
                tree.item(id) != nil && tree.spaceID(of: id) == space
            }
            for (space, item) in window.selectedItemBySpace where space != window.spaceID && !belongs(item, to: space) {
                window.selectedItemBySpace[space] = nil
            }
            guard let spaceID = window.spaceID, tree.space(spaceID) != nil else {
                window.split = nil
                if let space = window.spaceID { window.selectedItemBySpace[space] = nil }
                if let fallback = tree.orderedSpaces.first(where: { !$0.isAgent }) {
                    setSpace(fallback.id, in: window)
                }
                moveSelectionOff(removed, in: [window])
                continue
            }
            if previous.dataStoreID(for: spaceID) != tree.dataStoreID(for: spaceID) {
                sessionDelegate?.windowSpaceChanged(window)
            }
            if let split = window.split,
               !belongs(split.leftItemID, to: spaceID) || !belongs(split.rightItemID, to: spaceID) {
                window.split = nil
            }
            var invalid = removed
            if let selected = window.selectedItemID, !belongs(selected, to: spaceID) {
                invalid.insert(selected)
            }
            moveSelectionOff(invalid, in: [window])
            mirror(window)
        }
        for page in reload where page.profile != nil && isVisibleInAnyWindow(page.itemID) {
            page.loadWebViewIfNeeded()
        }
    }

    public func syncDisabledRemotely() {
        settings.syncEnabled = false
    }
}
