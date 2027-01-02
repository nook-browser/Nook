// Licensed under GPL-3.0. See LICENSE.
import CloudKit
import Foundation
import NookTabsCore

/// The rows the server is known to hold, advanced only on acked saves and fetches.
/// Diffing the live tree against this is what drives every upload, so a crash
/// before an ack simply re-emits the same change on the next diff.
public struct SyncSnapshot: Codable, Equatable, Sendable {
    public var spaces: [UUID: SpaceRecord] = [:]
    public var items: [UUID: Item] = [:]
    /// Archived CKRecord system fields per record id, for conflict-free resaves.
    public var systemFields: [UUID: Data] = [:]
    /// Device records by device id, own included. Kept here because an
    /// incremental fetch never redelivers an unchanged record.
    public var devices: [UUID: DeviceTabsPayload] = [:]
    // Optional on disk for snapshots written before scope exits were journaled.
    var scopeExits: [UUID: Date]?
    /// Live rows handed to CloudKit that are not yet in the acknowledged snapshot.
    var submittedLiveItems: Set<UUID>?
    var legacyLiveSourceIDs: Set<UUID>?
    /// True when a valid snapshot (empty or not) was loaded. False when the file
    /// was missing, corrupt, or could not be decoded. This lets the engine
    /// distinguish a clean slate from a failed load when retained CKSyncEngine
    /// state exists. Not persisted — reset on every load. Excluded from equality
    /// so round-trip tests pass.
    public var snapshotLoaded = false

    public init() {}

    // MARK: - Codable (snapshotLoaded is runtime-only)

    private enum CodingKeys: String, CodingKey {
        case spaces, items, systemFields, devices, scopeExits, submittedLiveItems, legacyLiveSourceIDs
    }

    // MARK: - Equatable (snapshotLoad is runtime-only)

    public static func == (lhs: SyncSnapshot, rhs: SyncSnapshot) -> Bool {
        lhs.spaces == rhs.spaces &&
        lhs.items == rhs.items &&
        lhs.systemFields == rhs.systemFields &&
        lhs.devices == rhs.devices &&
        lhs.scopeExits == rhs.scopeExits &&
        lhs.submittedLiveItems == rhs.submittedLiveItems &&
        lhs.legacyLiveSourceIDs == rhs.legacyLiveSourceIDs
    }

    public func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// Missing or corrupt file loads empty with snapshotLoaded false so the
    /// engine can drop its old change token and fetch a fresh baseline.
    public static func load(from url: URL) -> SyncSnapshot {
        guard let data = try? Data(contentsOf: url),
              var snapshot = try? JSONDecoder().decode(SyncSnapshot.self, from: data)
        else { return SyncSnapshot() }
        snapshot.snapshotLoaded = true
        return snapshot
    }

    var recoveryBatch: RemoteBatch {
        .init(spaces: Array(spaces.values), items: items.values.filter { scopeExits?[$0.id] == nil }, deletions: [])
    }

    mutating func recordSubmittedSaves(_ pending: [CKSyncEngine.PendingRecordZoneChange], in tree: TabTree) -> Bool {
        var submitted = submittedLiveItems ?? []
        for change in pending {
            guard case .saveRecord(let recordID) = change, recordID.zoneID == RecordMapper.zoneID,
                  let id = UUID(uuidString: recordID.recordName), items[id]?.deletedAt != nil || items[id] == nil,
                  tree.item(id) != nil, tree.scope(of: id) == .synced else { continue }
            submitted.insert(id)
        }
        guard submitted != (submittedLiveItems ?? []) else { return false }
        submittedLiveItems = submitted
        return true
    }

    /// Keep a deliberate exit even when the regular tab is subsequently closed.
    mutating func recordScopeExits(in tree: TabTree, now: Date = Date()) -> Bool {
        var intents = scopeExits ?? [:]
        let candidates = Set(items.keys).union(submittedLiveItems ?? []).union(intents.keys)
        for id in candidates {
            guard tree.item(id) != nil, !tree.hasRepairPlacement(inAncestryOf: id) else { continue }
            switch tree.section(of: id) {
            case .tabs where isScopeExit(id, in: tree): intents[id] = intents[id] ?? now
            case .favorites, .pinned: intents[id] = nil
            default: break
            }
        }
        guard intents != (scopeExits ?? [:]) else { return false }
        scopeExits = intents
        return true
    }

    private func isScopeExit(_ id: UUID, in tree: TabTree) -> Bool {
        guard case .tabs = tree.section(of: id) else { return false }
        return !tree.hasRepairPlacement(inAncestryOf: id) &&
            (submittedLiveItems?.contains(id) == true || (items[id]?.deletedAt == nil && syncedSection(of: id) != nil))
    }

    func scopeExitTombstone(_ id: UUID, in tree: TabTree, now: Date) -> Item? {
        guard var row = items[id], row.deletedAt == nil else { return nil }
        if tree.items[id] != nil {
            guard case .tabs = tree.section(of: id), !tree.hasRepairPlacement(inAncestryOf: id),
                  scopeExits?[id] != nil || isScopeExit(id, in: tree) else { return nil }
        } else if scopeExits?[id] == nil { return nil }
        let stamp = max(scopeExits?[id] ?? now, row.modifiedAt)
        row.deletedAt = stamp
        row.modifiedAt = stamp
        return row
    }

    /// The favorites or pinned section a row sits under by the server's own
    /// rows, or nil when its folder chain leaves the snapshot. A row whose chain
    /// never resolved was never fully placed on this Mac, so its landing in the
    /// tabs section is the loader's orphan repair and not a move by the user.
    func syncedSection(of id: UUID) -> Parent? {
        var visited: Set<UUID> = [id]
        guard var parent = items[id]?.parent else { return nil }
        while case .folder(let folderID) = parent {
            guard visited.insert(folderID).inserted, let folder = items[folderID] else { return nil }
            parent = folder.parent
        }
        switch parent {
        case .favorites(let spaceID), .pinned(let spaceID):
            // Only treat the section as resolved when the root space exists in the
            // snapshot. An unresolved chain never proves a user scope exit.
            if spaces[spaceID] != nil { return parent }
            return nil
        case .tabs, .folder: return nil
        }
    }
}

public enum SyncDiff {
    public struct Changes: Equatable, Sendable {
        public var upsertSpaces: [SpaceRecord] = []
        public var upsertItems: [Item] = []
        public var deleteIDs: [UUID] = []

        public init() {}

        public var isEmpty: Bool { upsertSpaces.isEmpty && upsertItems.isEmpty && deleteIDs.isEmpty }
    }

    public static func changes(tree: TabTree, snapshot: SyncSnapshot, now: Date = Date()) -> Changes {
        var out = Changes()

        for space in tree.spaces.values where snapshot.spaces[space.id] != space {
            out.upsertSpaces.append(space)
        }
        // The local store can lag the snapshot after a crash or backup restore.
        // Missing rows are never delete intent. Local deletions produce dated
        // tombstones; only an expired server tombstone can be hard-deleted.
        let purgeBefore = now.addingTimeInterval(-TabTree.tombstoneLifetime)
        for (id, row) in snapshot.spaces where tree.spaces[id] == nil {
            if let deletedAt = row.deletedAt, deletedAt < purgeBefore { out.deleteIDs.append(id) }
        }

        // Items the diff considers part of the synced scope right now. An
        // unresolvable section (mid-fetch orphan) counts as synced but uploads
        // nothing until repair settles it.
        var held = Set<UUID>()
        for item in tree.items.values {
            switch tree.section(of: item.id) {
            case .favorites, .pinned:
                held.insert(item.id)
                if snapshot.items[item.id] != item || snapshot.legacyLiveSourceIDs?.contains(item.id) == true {
                    out.upsertItems.append(item)
                }
            case nil:
                held.insert(item.id)
            case .tabs, .folder:
                break
            }
        }

        for (id, row) in snapshot.items where !held.contains(id) {
            if let tombstone = snapshot.scopeExitTombstone(id, in: tree, now: now) {
                out.upsertItems.append(tombstone)
            } else if tree.items[id] == nil, let deletedAt = row.deletedAt, deletedAt < purgeBefore {
                out.deleteIDs.append(id)
            }
        }
        return out
    }
}
