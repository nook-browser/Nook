// Licensed under GPL-3.0. See LICENSE.
//
//  LookupManager.swift
//  Nook
//
//  Look It Up: the person types a request, and a tab becomes a page answering it from pages
//  Nook read. This owns the lookups in flight; `LookupPipeline` does the work and `LookupStore`
//  keeps the result. Nothing here runs until a lookup is asked for.
//

import AppKit
import Foundation
import NookSettings
import NookWeb
import OSLog

@MainActor
@Observable
final class LookupManager {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Nook", category: "Lookup")

    /// The stage of each lookup in flight, by lookup id. The tab's cover reads it.
    private(set) var stages: [UUID: LookupStage] = [:]
    /// The pages a lookup in flight is reading, kept once reading has begun.
    private(set) var reading: [UUID: [LookupReadingPage]] = [:]
    /// Lookups whose tab already shows what was written so far: no cover, the rest fills in.
    private(set) var filling: Set<UUID> = []

    /// The newest record waiting to be put in its tab, and the task doing so.
    @ObservationIgnored private var newest: [UUID: LookupRecord] = [:]
    @ObservationIgnored private var showing: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored private var tasks: [UUID: Task<LookupRecord, Never>] = [:]
    /// The request behind each lookup asked about, nil for one whose record could not be read.
    @ObservationIgnored private var requests: [UUID: String?] = [:]
    /// The tab each lookup in flight was started in.
    @ObservationIgnored private var tabs: [UUID: UUID] = [:]
    /// Lookups whose card button is being acted on: a second press meanwhile does nothing.
    @ObservationIgnored private var picking: Set<UUID> = []
    @ObservationIgnored private weak var browserManager: BrowserManager?

    /// The folder `Lookups/` lives in: the one that holds `Tabs/`, so a run against another
    /// state directory keeps its lookups there too.
    let support: URL

    init(browserManager: BrowserManager) {
        self.browserManager = browserManager
        support = browserManager.tabs.lookupSupport ?? browserManager.tabs.directory.deletingLastPathComponent()
    }

    // MARK: - Availability

    /// Whether Shift-Return may start a lookup from `window`: with the setting on, never in a
    /// private window, since the answer is a file on disk, and only with a model to write it.
    func isAvailable(in window: BrowserWindowState) -> Bool {
        browserManager?.nookSettings?.lookupEnabled != false && !window.isIncognito && window.privateTree == nil && hasModel
    }

    /// Asked on every palette keystroke, so it builds nothing.
    private var hasModel: Bool {
        if browserManager?.aiService?.hasSearchProvider == true { return true }
        return hasOnDeviceModel
    }

    private var hasOnDeviceModel: Bool {
        if #available(macOS 26, *) {
            return browserManager?.aiService?.usesOnDeviceLookup != false && OnDeviceLookupModel.isAvailable
        }
        return false
    }

    private func model() -> (model: LookupModel, together: Bool)? {
        if #available(macOS 26, *), hasOnDeviceModel { return (OnDeviceLookupModel(), false) }
        guard let search = browserManager?.aiService?.searchProvider() else { return nil }
        return (ProviderLookupModel(provider: search.provider, model: search.model, config: search.config), true)
    }

    // MARK: - Running

    /// Starts a lookup and returns its id at once. Its record and page are on disk from the
    /// start and are rewritten when it ends.
    @discardableResult
    func begin(_ request: String, id: UUID = UUID()) -> UUID {
        let record = LookupRecord(id: id, request: request, searchURL: searchURL(for: request))
        requests[id] = request
        tasks[id] = Task { @MainActor [weak self] in
            guard let self else { return record }
            let finished = await self.work(record)
            self.tasks[id] = nil
            self.newest[id] = nil
            await self.showing[id]?.value
            // Asked again after the wait: the tab may have moved on or closed meanwhile.
            if let session = self.session(for: id), await !session.showLookup(finished), self.session(for: id) === session {
                session.load(LookupStore.pageURL(for: id, in: self.support))
            }
            self.tabs[id] = nil
            self.uncover(id)
            Self.log.info("Lookup ended: \(finished.outcome.rawValue, privacy: .public), \(finished.sources.count) pages, \(finished.seconds, format: .fixed(precision: 1)) s")
            return finished
        }
        return id
    }

    /// Stops a lookup. Its cover and the shapes of what was to come go at once; the work behind
    /// it winds down in its own time.
    func stop(_ id: UUID) {
        tasks[id]?.cancel()
        if filling.contains(id), var record = LookupStore.record(for: id, in: support) {
            record.outcome = .stopped
            show(record)
        }
        uncover(id)
    }

    private func uncover(_ id: UUID) {
        stages[id] = nil
        reading[id] = nil
        filling.remove(id)
    }

    /// The open page of a lookup in flight, nil while its tab is unloaded or elsewhere.
    private func session(for id: UUID) -> PageSession? {
        guard let item = tabs[id], let session = browserManager?.tabs.session(for: item), session.webView != nil,
              LookupStore.lookupID(ofPage: session.url, in: support) == id else { return nil }
        return session
    }

    /// Brings a lookup's open tab up to `record`, one update at a time and always to the newest.
    private func show(_ record: LookupRecord) {
        let id = record.id
        newest[id] = record
        guard showing[id] == nil else { return }
        showing[id] = Task { @MainActor [weak self] in
            while let self, let record = self.newest.removeValue(forKey: id) {
                if let session = self.session(for: id), await session.showLookup(record), self.stages[id] != nil { self.filling.insert(id) }
            }
            self?.showing[id] = nil
        }
    }

    func isRunning(_ id: UUID) -> Bool { tasks[id] != nil }

    private func work(_ start: LookupRecord) async -> LookupRecord {
        guard let browserManager, let chosen = model(), let host = browserManager.lookupReaderHost() else {
            var failed = start
            failed.outcome = .failed
            try? LookupStore.write(failed, in: support)
            return failed
        }
        // Reader pages get a data store of their own, gone with the lookup: no logins, no trace.
        let profile = Profile.createEphemeral()
        defer { profile.destroyEphemeralDataStore() }
        let reader = LookupReader(tabs: browserManager.tabs, host: host, profile: profile)
        var pipeline = LookupPipeline(model: chosen.model, reader: reader, support: support, notesTogether: chosen.together)
        pipeline.log = { Self.log.info("Lookup: \($0, privacy: .public)") }
        pipeline.onPart = { [weak self] record in
            guard let self, self.tasks[start.id]?.isCancelled == false else { return }
            self.show(record)
        }
        return await pipeline.run(start) { [weak self] stage in
            // A stopped lookup keeps running to its next check; its cover stays down.
            guard let self, self.tasks[start.id]?.isCancelled == false else { return }
            self.stages[start.id] = stage
            if case .reading(let pages) = stage { self.reading[start.id] = pages }
        }
    }

    // MARK: - Tabs

    /// Opens a tab for `request` in `window` and starts the lookup behind it. Returns the tab's id.
    /// `space` puts the tab in another space without showing it, which is how DevMCP runs one.
    @discardableResult
    func start(_ request: String, in window: BrowserWindowState, space: UUID? = nil) -> UUID? {
        guard let browserManager, isAvailable(in: window) else { return nil }
        let id = UUID()
        // The placeholder page is on disk before the tab asks for it.
        try? LookupStore.write(LookupRecord(id: id, request: request, searchURL: searchURL(for: request)), in: support)
        begin(request, id: id)
        let item = browserManager.tabs.open(
            url: LookupStore.pageURL(for: id, in: support), in: window, placement: .newTab,
            parent: space.map { .tabs(spaceID: $0) }, title: request)
        if let item { tabs[id] = item } else { stop(id) }
        return item
    }

    /// The stage of the lookup behind an answer page, nil once its tab has something to show.
    /// Asked for every page a window shows, so anything that is not a lookup in flight costs nothing.
    func stage(forPage url: URL) -> LookupStage? {
        guard !stages.isEmpty, url.isFileURL else { return nil }
        return LookupStore.lookupID(ofPage: url, in: support).flatMap { filling.contains($0) ? nil : stages[$0] }
    }

    /// Whether the page is still being added to in plain sight.
    func isFilling(page url: URL) -> Bool {
        guard !filling.isEmpty, url.isFileURL else { return false }
        return LookupStore.lookupID(ofPage: url, in: support).map(filling.contains) ?? false
    }

    func pages(forPage url: URL) -> [LookupReadingPage] {
        LookupStore.lookupID(ofPage: url, in: support).flatMap { reading[$0] } ?? []
    }

    func stop(page url: URL) {
        if let id = LookupStore.lookupID(ofPage: url, in: support) { stop(id) }
    }

    /// A closed tab takes its lookup with it.
    func tabClosed(_ item: UUID) {
        for (id, tab) in tabs where tab == item { stop(id) }
    }

    /// Deletes the folders of lookups nothing points at any more, once at launch. The folder is
    /// looked at off the main actor first: most launches have no lookups, and then that is all.
    func sweep() {
        let support = support
        let cutoff = Date()
        Task.detached(priority: .utility) { [weak self] in
            guard LookupStore.hasLookups(in: support), let kept = await self?.keptLookups() else { return }
            LookupStore.sweep(keeping: kept, in: support, olderThan: cutoff)
        }
    }

    /// Nil when the tab files could not be read: nothing is deleted on a stand-in tree's word.
    private func keptLookups() -> Set<UUID>? {
        browserManager?.tabs.referencedLookupIDs().map { $0.union(tasks.keys) }
    }

    // MARK: - Lookups by Page

    /// The request behind an answer page, for the URL bar.
    func request(forPage url: URL) -> String? {
        guard let id = LookupStore.lookupID(ofPage: url, in: support) else { return nil }
        if let known = requests[id] { return known }
        let saved = LookupStore.record(for: id, in: support)?.request
        requests[id] = .some(saved)
        return saved
    }

    /// The same text as an ordinary search in the person's search engine.
    private func searchURL(for request: String) -> URL? {
        let template = browserManager?.nookSettings?.resolvedSearchEngineTemplate ?? SearchProvider.google.queryTemplate
        return URL(string: normalizeURL(request, queryTemplate: template))
    }

    // MARK: - The Card Button

    private static let bookingLoadSeconds = 12.0
    /// After the load, for the page to draw its time buttons.
    private static let bookingSettleSeconds = 2.0

    /// The button on a booking card. Opens the place's page on the party and day as a child tab,
    /// selected, and presses the asked time there once. All of it comes from the saved record.
    func pick(card: Int, from session: PageSession) {
        guard let browserManager, let id = LookupStore.lookupID(ofPage: session.url, in: support), !picking.contains(id),
              let record = LookupStore.record(for: id, in: support), record.sources.indices.contains(card - 1),
              let url = record.sources[card - 1].prefilledURL, BookingSites.isVenuePage(url),
              let booking = record.booking, let asked = booking.time.flatMap(LookupTimes.display),
              // No window is active while the app sits in the background.
              let window = browserManager.tabs.window(for: session) ?? browserManager.windowRegistry?.mostRecentRegularWindow,
              let tab = browserManager.tabs.open(url: url, in: window, placement: .newTab, from: session.itemID)
        else { return Self.log.info("Card button \(card) ignored: nothing in the record to act on") }
        let tabs = browserManager.tabs
        tabs.markGuarded(tab)
        guard let page = tabs.session(for: tab), page.guardsCommits else { return }
        picking.insert(id)
        Task { @MainActor [weak self, weak window] in
            defer { self?.picking.remove(id) }
            await page.finishedLoading(within: Self.bookingLoadSeconds)
            try? await Task.sleep(for: .seconds(Self.bookingSettleSeconds))
            // Only on the page this opened, and only while the person is still looking at it.
            guard let window, tabs.session(for: tab) === page, page.webView != nil,
                  page.isAgentPage ? tabs.agentItem == tab : tabs.selectedSession(in: window) === page,
                  PageSession.isSameSite(page.url.host, url.host), page.url.path == url.path else { return }
            let labels = await page.readControlLabels()
            if let index = CommitGuard.timeControl(in: labels, for: asked), await page.clickControl(at: index) { return }
            // The page no longer shows that time: the task goes to the chat, unsent.
            guard !page.isAgentPage, tabs.selectedSession(in: window) === page, let time = booking.time,
                  let task = LookupTimes.chatDraft(people: booking.people, date: booking.date, time: time) else { return }
            self?.browserManager?.showChatDraft(task, in: window)
        }
    }
}
