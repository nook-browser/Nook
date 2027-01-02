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

    @Test func unchangedDevicePresenceIsRateLimited() {
        let engine = makeEngine()
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(engine.shouldPublishDevice([], now: now))
        engine.lastPublishedTabs = []
        engine.lastDevicePublishDate = now
        #expect(!engine.shouldPublishDevice([], now: now.addingTimeInterval(30)))
        #expect(engine.shouldPublishDevice([], now: now.addingTimeInterval(86_400)))
        let tab = DeviceTabsPayload.Tab(url: URL(string: "https://example.com")!, title: "New", spaceID: UUID())
        #expect(engine.shouldPublishDevice([tab], now: now.addingTimeInterval(30)))
    }

    @Test func acknowledgedDevicePayloadSupersedesEarlierQueuedTabs() {
        let engine = makeEngine()
        let now = Date(timeIntervalSince1970: 1_000)
        let a = DeviceTabsPayload.Tab(url: URL(string: "https://a.example")!, title: "A", spaceID: UUID())
        let b = DeviceTabsPayload.Tab(url: URL(string: "https://b.example")!, title: "B", spaceID: a.spaceID)
        engine.lastPublishedTabs = [a]
        engine.lastDevicePublishDate = now
        let upload = DeviceTabsPayload(deviceID: engine.deviceID, name: "Test Mac", lastSeen: now, tabs: [b])
        engine.acknowledgeDeviceRecord(DeviceTabs.record(for: upload, base: nil))
        #expect(engine.lastPublishedTabs == [b])
        #expect(engine.shouldPublishDevice([a], now: now))
        #expect(!engine.shouldPublishDevice([b], now: now))
    }

    @Test func quotaFailureWinsOverAnySuccessInTheSameSend() {
        let engine = makeEngine()
        engine.status = .quotaExceeded
        engine.sendHadQuotaFailure = true
        engine.sendSavedRecord = true
        engine.completeSendCycle()
        #expect(engine.status == .quotaExceeded)
        engine.sendHadQuotaFailure = false
        engine.sendSavedRecord = false
        engine.completeSendCycle()
        #expect(engine.status == .quotaExceeded)
        engine.sendSavedRecord = true
        engine.completeSendCycle()
        #expect(engine.status == .synced)
    }

    @Test func failedDeletionLeavesStateAndAllowsRetry() async throws {
        let engine = makeEngine()
        let space = retainedSpace()
        engine.snapshot.spaces[space.id] = space
        await #expect(throws: CKError.self) {
            try await engine.deleteCloudData { throw CKError(.networkUnavailable) }
        }
        #expect(!engine.deletingCloudData)
        #expect(engine.snapshot.spaces[space.id] == space)
        try await engine.deleteCloudData {
            #expect(engine.deletingCloudData)
            throw CKError(.zoneNotFound)
        }
        #expect(!engine.deletingCloudData)
        #expect(engine.snapshot.spaces.isEmpty)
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
