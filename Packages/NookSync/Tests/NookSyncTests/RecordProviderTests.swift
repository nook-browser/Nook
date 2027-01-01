// Licensed under GPL-3.0. See LICENSE.
import CloudKit
import Foundation
import Testing
import NookTabsCore
@testable import NookSync

struct RecordProviderTests {
    let spaceID = UUID()
    let deviceID = UUID()
    let t0 = Date(timeIntervalSince1970: 1_000)
    let now = Date(timeIntervalSince1970: 5_000)

    var space: SpaceRecord {
        SpaceRecord(id: spaceID, name: "Personal", icon: "house", accentHex: "#7C7C7C",
                    order: OrderKey("V"), modifiedAt: t0)
    }

    func provided(_ name: String, tree: TabTree, snapshot: SyncSnapshot = SyncSnapshot()) -> CKRecord? {
        SyncRecordProvider.record(recordName: name, tree: tree, snapshot: snapshot,
                                  deviceID: deviceID, deviceName: "Studio", now: now)
    }

    @Test func spaceInTreeProvidesSpaceRecord() {
        let tree = TabTree(spaces: [space])
        let record = provided(spaceID.uuidString, tree: tree)
        #expect(record?.recordType == SyncRecordType.space)
        #expect(record.flatMap(RecordMapper.space(from:)) == space)
    }

    @Test func pinnedItemProvidesItemRecord() {
        let item = Item(parent: .pinned(spaceID: spaceID), order: OrderKey("V"),
                        kind: .tab(url: URL(string: "https://example.com")!, pageTitle: "T"),
                        modifiedAt: t0)
        let tree = TabTree(spaces: [space], items: [item])
        let record = provided(item.id.uuidString, tree: tree)
        #expect(record.flatMap(RecordMapper.item(from:)) == item)
    }

    @Test func scopeExitedItemProvidesTombstoneFromSnapshot() {
        let id = UUID()
        let pinned = Item(id: id, parent: .pinned(spaceID: spaceID), order: OrderKey("V"),
                          kind: .tab(url: URL(string: "https://example.com")!, pageTitle: "T"),
                          modifiedAt: t0)
        let moved = Item(id: id, parent: .tabs(spaceID: spaceID), order: OrderKey("V"),
                         kind: .tab(url: URL(string: "https://example.com")!, pageTitle: "T"),
                         modifiedAt: t0)
        var snap = SyncSnapshot()
        snap.items[id] = pinned
        snap.spaces[spaceID] = space
        let tree = TabTree(spaces: [space], items: [moved])
        let record = provided(id.uuidString, tree: tree, snapshot: snap)
        let back = record.flatMap(RecordMapper.item(from:))
        #expect(back?.deletedAt == now)
        #expect(back?.modifiedAt == now)
    }

    @Test func pendingSaveDoesNotTurnMissingRowsIntoTombstones() {
        let item = Item(parent: .pinned(spaceID: spaceID), order: OrderKey("V"), kind: .folder)
        var snapshot = SyncSnapshot()
        snapshot.spaces[spaceID] = space
        snapshot.items[item.id] = item
        #expect(provided(spaceID.uuidString, tree: TabTree(), snapshot: snapshot) == nil)
        #expect(provided(item.id.uuidString, tree: TabTree(), snapshot: snapshot) == nil)
    }

    @Test func unpinThenCloseRetainsTombstoneAcrossSnapshotReload() throws {
        let pinned = Item(parent: .pinned(spaceID: spaceID), order: OrderKey("V"),
                          kind: .tab(url: URL(string: "https://example.com")!, pageTitle: "T"), modifiedAt: t0)
        var tree = TabTree(spaces: [space], items: [pinned])
        var snapshot = SyncSnapshot()
        snapshot.spaces[spaceID] = space
        snapshot.items[pinned.id] = pinned
        try tree.move(pinned.id, to: .tabs(spaceID: spaceID), after: nil, now: now)
        let journaled = snapshot.recordScopeExits(in: tree, now: now)
        #expect(journaled)
        _ = try tree.close(pinned.id, now: now)
        #expect(tree.items[pinned.id] == nil)
        snapshot = try JSONDecoder().decode(SyncSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(snapshot.recoveryBatch.items.isEmpty)
        #expect(SyncDiff.changes(tree: tree, snapshot: snapshot, now: now).upsertItems.map(\.id) == [pinned.id])
        let record = try #require(provided(pinned.id.uuidString, tree: tree, snapshot: snapshot))
        #expect(RecordMapper.item(from: record)?.deletedAt == now)
        var batch = RemoteBatch(spaces: [], items: [], deletions: [])
        #expect(snapshot.absorb(record, into: &batch))
        #expect(snapshot.scopeExits?[pinned.id] == nil)
        #expect(SyncDiff.changes(tree: tree, snapshot: snapshot, now: now).isEmpty)
    }

    @Test func unknownIDProvidesNothing() {
        let tree = TabTree(spaces: [space])
        #expect(provided(UUID().uuidString, tree: tree) == nil)
        #expect(provided("garbage", tree: tree) == nil)
    }

    @Test func ownDeviceNameProvidesDeviceRecord() {
        let tab = Item(parent: .tabs(spaceID: spaceID), order: OrderKey("V"),
                       kind: .tab(url: URL(string: "https://a.example")!, pageTitle: "A"),
                       modifiedAt: t0)
        let tree = TabTree(spaces: [space], items: [tab])
        let record = provided(DeviceTabs.recordName(for: deviceID), tree: tree)
        #expect(record?.recordType == SyncRecordType.device)
        let payload = record.flatMap(DeviceTabs.payload(from:))
        #expect(payload?.deviceID == deviceID)
        #expect(payload?.tabs.map(\.title) == ["A"])
    }

    @Test func baseComesFromArchivedSystemFields() {
        let tree = TabTree(spaces: [space])
        let original = RecordMapper.record(for: space, base: nil)
        var snap = SyncSnapshot()
        snap.systemFields[spaceID] = SyncRecordProvider.systemFields(of: original)
        let record = provided(spaceID.uuidString, tree: tree, snapshot: snap)
        #expect(record?.recordID == original.recordID)
        #expect(record.flatMap(RecordMapper.space(from:)) == space)
    }
}
