// Licensed under GPL-3.0. See LICENSE.
//
// Regression tests for the review findings on engine lifecycle and quit
// persistence: M4 (a start whose account check is in flight must not
// configure the engine after a stop) and M10 (a session that never synced
// must not clobber the retained snapshot at quit).
import CloudKit
import Foundation
import Testing
import NookTabsCore
@testable import NookSync

@MainActor
struct LifecycleTests {
    func makeEngine() -> CloudSyncEngine {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nook-lifecycle-\(UUID().uuidString)", isDirectory: true)
        return CloudSyncEngine(directory: dir, containerID: "iCloud.com.gstudios.nook.tests",
                               deviceID: UUID(), deviceName: "Test Mac")
    }

    func retainedSpace() -> SpaceRecord {
        SpaceRecord(id: UUID(), name: "Retained", icon: "house", accentHex: "#111111",
                    order: OrderKey("H"), modifiedAt: Date(timeIntervalSince1970: 1_000))
    }

    // M4: turning sync off while the account check is in flight must leave the
    // engine unconfigured when the check finally resolves.
    @Test func delayedStartCompletionAfterStopIsIgnored() {
        let engine = makeEngine()
        engine.starting = true
        let generation = engine.lifecycleGeneration
        engine.stop(discardState: false)
        #expect(engine.starting == false)
        engine.completeStart(generation: generation, account: CKAccountStatus.available)
        #expect(engine.engine == nil)
        #expect(engine.status == .off)
        #expect(engine.starting == false)
    }

    // M4: a stale completion must not disturb a newer start in flight.
    @Test func staleCompletionDoesNotDisturbANewerStart() {
        let engine = makeEngine()
        engine.starting = true
        let staleGeneration = engine.lifecycleGeneration
        engine.stop(discardState: false)
        engine.starting = true // a newer start() is in flight
        engine.completeStart(generation: staleGeneration, account: CKAccountStatus.available)
        #expect(engine.engine == nil)
        #expect(engine.starting == true)
    }

    // M4: the same race during cloud-data deletion — start() must be ignored
    // while the zone deletion is in flight.
    @Test func startIsIgnoredWhileCloudDataIsDeleted() {
        let engine = makeEngine()
        engine.deletingCloudData = true
        engine.start()
        #expect(engine.starting == false)
        #expect(engine.engine == nil)
        #expect(engine.status == .off)
    }

    // M10: a session that never configured the engine holds an empty in-memory
    // snapshot; its quit flush must keep the retained file intact.
    @Test func quitFlushKeepsRetainedSnapshotWhenSyncNeverRan() throws {
        let engine = makeEngine()
        try FileManager.default.createDirectory(at: engine.directory, withIntermediateDirectories: true)
        var retained = SyncSnapshot()
        retained.spaces[UUID()] = retainedSpace()
        try retained.save(to: engine.snapshotURL)

        engine.flushForTermination()

        #expect(SyncSnapshot.load(from: engine.snapshotURL) == retained)
    }

    // M10 positive control: once the engine has loaded the snapshot in this
    // session, the quit flush does persist changes.
    @Test func quitFlushSavesASnapshotLoadedThisSession() throws {
        let engine = makeEngine()
        try FileManager.default.createDirectory(at: engine.directory, withIntermediateDirectories: true)
        engine.snapshotLoaded = true
        engine.snapshot.spaces[UUID()] = retainedSpace()

        engine.flushForTermination()

        #expect(SyncSnapshot.load(from: engine.snapshotURL) == engine.snapshot)
    }
}
