// Licensed under GPL-3.0. See LICENSE.
import CloudKit
import Foundation
import OSLog
import NookTabsCore

@MainActor
public protocol CloudSyncEngineDelegate: AnyObject {
    var syncCurrentTree: TabTree { get }
    func syncApplyRemote(_ batch: RemoteBatch)
    /// End of a fetch cycle. The delegate runs `repair` here, never per batch,
    /// so a child whose folder arrives in a later batch is not ejected.
    func syncFetchDidComplete()
    /// The user deleted Nook's iCloud data from elsewhere, or the iCloud account
    /// changed (sign-out or switch accounts). The engine has stopped; the delegate
    /// turns the setting off so a relaunch does not upload everything again.
    /// If resuming after sign-out is supported, only restart when the stored
    /// account identity matches.
    func syncDisabledRemotely()
}

/// Thin owner of one CKSyncEngine over the private database's NookSync zone.
/// All logic that can be pure lives in SyncDiff / SyncMerge / SyncRecordProvider;
/// this class schedules, persists and translates events.
@MainActor
@Observable
public final class CloudSyncEngine: CKSyncEngineDelegate {
    public enum Status: Equatable, Sendable {
        case off
        case noAccount
        case syncing
        case synced
        case quotaExceeded
        case error(String)
    }

    public internal(set) var status: Status = .off
    /// Other devices' published tabs, newest lastSeen first, nothing older than 14 days.
    public internal(set) var otherDevices: [DeviceTabsPayload] = []

    @ObservationIgnored public weak var delegate: CloudSyncEngineDelegate?

    @ObservationIgnored let directory: URL
    @ObservationIgnored let containerID: String
    @ObservationIgnored let deviceID: UUID
    @ObservationIgnored let deviceName: String
    @ObservationIgnored var snapshot = SyncSnapshot()
    @ObservationIgnored var engine: CKSyncEngine?
    @ObservationIgnored var starting = false
    /// Bumped by every stop(). A start() whose account check is in flight holds
    /// the generation from before the stop, so its late completion is ignored
    /// instead of configuring the engine after the user turned sync off.
    @ObservationIgnored var lifecycleGeneration = 0
    /// True once configureEngine() has loaded the retained snapshot. A session
    /// that never synced holds an empty in-memory snapshot; flushing that at
    /// quit would clobber the retained file from an earlier enabled session.
    @ObservationIgnored var snapshotLoaded = false
    public internal(set) var deletingCloudData = false
    @ObservationIgnored var needsServerBaseline = false
    @ObservationIgnored var sendHadQuotaFailure = false
    @ObservationIgnored var sendSavedRecord = false
    @ObservationIgnored var presenceTask: Task<Void, Never>?
    @ObservationIgnored var lastDevicePublishDate: Date?
    @ObservationIgnored var diffScheduled = false
    @ObservationIgnored var devicePublishScheduled = false
    @ObservationIgnored var lastPublishedTabs: [DeviceTabsPayload.Tab]?
    @ObservationIgnored let log = Logger(subsystem: "com.gstudios.nook", category: "Sync")

    static let diffCoalesce: Duration = .seconds(2)
    static let devicePublishInterval: Duration = .seconds(30)

    var snapshotURL: URL { directory.appendingPathComponent("snapshot.json") }
    var stateURL: URL { directory.appendingPathComponent("state.data") }
    var deviceRecordID: CKRecord.ID {
        CKRecord.ID(recordName: DeviceTabs.recordName(for: deviceID), zoneID: RecordMapper.zoneID)
    }

    public init(directory: URL, containerID: String, deviceID: UUID, deviceName: String) {
        self.directory = directory
        self.containerID = containerID
        self.deviceID = deviceID
        self.deviceName = deviceName
    }

    // MARK: - Lifecycle

    /// True when the user is signed into iCloud. Callers gate the one-time
    /// offer on this; `start()` checks it again itself.
    public static func accountAvailable(containerID: String) async -> Bool {
        (try? await CKContainer(identifier: containerID).accountStatus()) == .available
    }

    public func start() {
        guard engine == nil, !starting, !deletingCloudData else { return }
        starting = true
        status = .syncing
        let generation = lifecycleGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let account = try await CKContainer(identifier: self.containerID).accountStatus()
                self.completeStart(generation: generation, account: account)
            } catch {
                self.completeStart(generation: generation, error: error)
            }
        }
    }

    /// Applies an account check's result unless the lifecycle moved on while it
    /// was in flight: stop() (or a newer start()) invalidates the generation, so
    /// turning sync off right after on cannot configure the engine afterwards.
    func completeStart(generation: Int, account: CKAccountStatus? = nil, error: Error? = nil) {
        guard lifecycleGeneration == generation else { return }
        starting = false
        if let error {
            status = .error(error.localizedDescription)
            log.error("Account status failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard let account, account == .available else {
            status = .noAccount
            return
        }
        configureEngine()
    }

    private func configureEngine() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        snapshot = SyncSnapshot.load(from: snapshotURL)
        if snapshot.legacyLiveSourceIDs == nil {
            snapshot.legacyLiveSourceIDs = Set(snapshot.items.values.filter { $0.live != nil }.map(\.id))
        }
        // A retained change token is only meaningful with its matching server rows.
        let state = snapshot.snapshotLoaded ? loadStateSerialization() : nil
        needsServerBaseline = state == nil
        snapshotLoaded = true
        if needsServerBaseline { try? FileManager.default.removeItem(at: stateURL) }
        if snapshot.snapshotLoaded {
            // Reapply known rows before diffing. The previous fetch may have
            // saved the snapshot just before a crash or local backup restore.
            let retained = snapshot.recoveryBatch
            if !retained.isEmpty { delegate?.syncApplyRemote(retained) }
            delegate?.syncFetchDidComplete()
        }
        refreshOtherDevices()
        let database = CKContainer(identifier: containerID).privateCloudDatabase
        let configuration = CKSyncEngine.Configuration(database: database, stateSerialization: state, delegate: self)
        let engine = CKSyncEngine(configuration)
        self.engine = engine
        if needsServerBaseline {
            // Saving an existing zone is harmless. Wait for a successful fetch
            // of that zone before scheduling any record changes.
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: RecordMapper.zoneID))])
            fetchServerBaseline()
        } else {
            noteLocalChange()
        }
        presenceTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(Self.presenceRefreshInterval)) }
                catch { return }
                self?.publishDeviceRecordIfChanged()
            }
        }
        log.info("Sync engine started")
    }

    func fetchServerBaseline() {
        guard needsServerBaseline, let engine else { return }
        Task { [weak self] in
            do {
                try await engine.fetchChanges(.init(scope: .zoneIDs([RecordMapper.zoneID])))
            } catch {
                guard let self, self.engine === engine, self.needsServerBaseline else { return }
                self.log.error("Initial iCloud fetch failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func stop(discardState: Bool) {
        lifecycleGeneration += 1
        starting = false
        engine = nil
        status = .off
        otherDevices = []
        lastPublishedTabs = nil
        lastDevicePublishDate = nil
        presenceTask?.cancel()
        presenceTask = nil
        diffScheduled = false
        devicePublishScheduled = false
        if discardState {
            snapshot = SyncSnapshot()
            snapshotLoaded = false
            try? FileManager.default.removeItem(at: snapshotURL)
            try? FileManager.default.removeItem(at: stateURL)
        }
        log.info("Sync engine stopped (discardState: \(discardState))")
    }

    // MARK: - Local changes

    /// Called after every TabsController save. Cheap; real work is coalesced.
    public func noteLocalChange() {
        guard engine != nil, let tree = delegate?.syncCurrentTree else { return }
        if snapshot.recordScopeExits(in: tree) { saveSnapshot() }
        guard !needsServerBaseline else { return }
        scheduleDiff()
        scheduleDevicePublish()
    }

    private func scheduleDiff() {
        guard !diffScheduled else { return }
        diffScheduled = true
        let generation = lifecycleGeneration
        Task { [weak self] in
            try? await Task.sleep(for: Self.diffCoalesce)
            guard let self, self.lifecycleGeneration == generation else { return }
            self.diffScheduled = false
            self.runDiff()
        }
    }

    func runDiff() {
        guard let engine, !needsServerBaseline, let tree = delegate?.syncCurrentTree else { return }
        let changes = SyncDiff.changes(tree: tree, snapshot: snapshot)
        guard !changes.isEmpty else { return }
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        for space in changes.upsertSpaces { pending.append(.saveRecord(RecordMapper.recordID(space.id))) }
        for item in changes.upsertItems { pending.append(.saveRecord(RecordMapper.recordID(item.id))) }
        for id in changes.deleteIDs { pending.append(.deleteRecord(RecordMapper.recordID(id))) }
        engine.state.add(pendingRecordZoneChanges: pending)
    }

    private func scheduleDevicePublish() {
        guard !devicePublishScheduled else { return }
        devicePublishScheduled = true
        let generation = lifecycleGeneration
        Task { [weak self] in
            try? await Task.sleep(for: Self.devicePublishInterval)
            guard let self, self.lifecycleGeneration == generation else { return }
            self.devicePublishScheduled = false
            self.publishDeviceRecordIfChanged()
        }
    }

    static let presenceRefreshInterval: TimeInterval = 24 * 60 * 60

    func publishDeviceRecordIfChanged(now: Date = Date()) {
        guard let engine, !needsServerBaseline, let tree = delegate?.syncCurrentTree else { return }
        let tabs = DeviceTabs.payload(tree: tree, deviceID: deviceID, name: deviceName, now: now).tabs
        guard shouldPublishDevice(tabs, now: now) else { return }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(deviceRecordID)])
    }

    func shouldPublishDevice(_ tabs: [DeviceTabsPayload.Tab], now: Date) -> Bool {
        tabs != lastPublishedTabs || (lastDevicePublishDate.map {
            now.timeIntervalSince($0) >= Self.presenceRefreshInterval
        } ?? true)
    }

    /// Best effort at quit, next to TabStore.flushSync.
    public func flushForTermination() {
        publishDeviceRecordIfChanged()
        // A session that never configured the engine holds an empty in-memory
        // snapshot; writing it would replace the retained file from an earlier
        // enabled session, erasing the server knowledge and change tags.
        guard snapshotLoaded else { return }
        saveSnapshot()
    }

    // MARK: - Devices

    public func removeDevice(_ id: UUID) {
        snapshot.devices[id] = nil
        saveSnapshot()
        refreshOtherDevices()
        engine?.state.add(pendingRecordZoneChanges: [
            .deleteRecord(CKRecord.ID(recordName: DeviceTabs.recordName(for: id), zoneID: RecordMapper.zoneID)),
        ])
    }

    func refreshOtherDevices() {
        otherDevices = snapshot.otherDevices(excluding: deviceID)
    }

    // MARK: - Cloud data removal

    /// Stops first: a live engine answers the deletion's zoneNotFound errors
    /// by creating the zone again. The flag keeps start() from configuring a
    /// new engine while the zone deletion is in flight.
    public func deleteCloudData() async throws {
        try await deleteCloudData {
            let database = CKContainer(identifier: containerID).privateCloudDatabase
            let result = try await database.modifyRecordZones(saving: [], deleting: [RecordMapper.zoneID])
            guard let deletion = result.deleteResults[RecordMapper.zoneID] else {
                throw CloudDeletionError.missingResult
            }
            try deletion.get()
        }
    }

    enum CloudDeletionError: LocalizedError {
        case missingResult

        var errorDescription: String? { "iCloud did not confirm that Nook data was deleted." }
    }

    func deleteCloudData(using removeZone: () async throws -> Void) async throws {
        guard !deletingCloudData else { return }
        deletingCloudData = true
        defer { deletingCloudData = false }
        stop(discardState: false)
        do {
            try await removeZone()
        } catch let error as CKError where error.code == .zoneNotFound {
            // The desired state already exists.
        } catch {
            log.error("Zone delete failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        stop(discardState: true)
    }

    // MARK: - Persistence

    @discardableResult
    func saveSnapshot() -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try snapshot.save(to: snapshotURL)
            return true
        } catch {
            log.error("Sync snapshot could not be saved: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func loadStateSerialization() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    func saveStateSerialization(_ serialization: CKSyncEngine.State.Serialization) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(serialization) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }
}
