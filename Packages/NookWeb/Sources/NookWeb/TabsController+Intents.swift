// Licensed under GPL-3.0. See LICENSE.
//
//  TabsController+Intents.swift
//  Nook
//
//  Every user-facing change to tabs, folders, spaces and window selection.
//

import Foundation
import NookTabsCore
import WebKit

extension TabsController {
    // MARK: - Open

    /// Creates a tab for `url`: at the top of `parent` when one is given; as the last child of
    /// `opener`, the tab whose page opened the link (`childTabPosition`, when nesting is on); else right below the
    /// window's selected tab (`newTabPosition`). `.newTab` selects it, `.background` loads its
    /// page and leaves selection alone, `.replaceCurrent` loads `url` in the selected page.
    /// `title` stands in for the page title until the page loads.
    @discardableResult
    public func open(url: URL, in window: BrowserWindowState, placement: Placement, parent: Parent? = nil, from opener: UUID? = nil, title: String? = nil) -> UUID? {
        if placement == .replaceCurrent, let selected = window.selectedItemID, let session = ensureSession(for: selected) {
            session.load(url)
            select(selected, in: window)
            return selected
        }
        guard let position = parent.map({ ($0, UUID?.none) })
                ?? opener.flatMap({ childTabPosition(in: window, opener: $0) })
                ?? newTabPosition(in: window, after: window.selectedItemID),
              let id = createTab(url: url, title: title, at: position, in: window)
        else { return nil }

        inheritGuard(id, from: opener)
        if opener != nil { revealTrail(position.0) }
        // A tab an agent's page opened is that agent's too.
        let agent = actingAgent ?? opener.flatMap(agent(of:))
        if let agent { agentTabs.claim(id, for: agent) }

        if placement != .background {
            asAgent(agent) { select(id, in: window) }
            return id
        }

        loadInBackground(id)

        if let opener {
            noteBackgroundOpen(id, opener: opener, in: window)
        }

        return id
    }

    /// Saves a tab at the top of `parent` with no page and no selection, for tabs brought in
    /// rather than opened: an import, or an extension's tab in a set no window shows.
    @discardableResult
    public func addTab(url: URL, title: String? = nil, to parent: Parent, in window: BrowserWindowState) -> UUID? {
        createTab(url: url, title: title, at: (parent, nil), in: window)
    }

    private func createTab(url: URL, title: String?, at position: (Parent, UUID?), in window: BrowserWindowState) -> UUID? {
        let id = UUID()
        let created = perform(owner(of: window), "open") {
            try $0.createTab(id: id, url: url, title: title ?? url.host ?? url.absoluteString, in: position.0, after: position.1)
        }

        return created == nil ? nil : id
    }

    /// WebKit holds a page's media back until its view first joins a window, so the page loads
    /// now and its media starts once the tab is shown.
    private func loadInBackground(_ id: UUID) {
        guard let session = ensureSession(for: id) else { return }

        session.openedInBackground = true
        session.loadWebViewIfNeeded()
        tabEvents?.tabLoaded(session)
    }

    /// Feeds the "Opened in background" toast when the sidebar is hidden; gone after 2 s.
    private func noteBackgroundOpen(_ id: UUID, opener: UUID, in window: BrowserWindowState) {
        guard !window.isSidebarVisible, !isInAgentSpace(opener), !isInAgentSpace(id) else { return }
        window.backgroundOpened.append(id)
        Task { @MainActor [weak window] in
            try? await Task.sleep(for: .seconds(2))
            if window?.backgroundOpened.last == id { window?.backgroundOpened = [] }
        }
    }

    /// Where a new tab goes: right below `anchor` when it is a tab in the window's tabs section,
    /// else the top of that section. A pinned tab or favorite keeps its section to itself.
    /// A new tab is no one's child, so an anchor inside a trail places it below the trail's top tab.
    func newTabPosition(in window: BrowserWindowState, space: UUID? = nil, after anchor: UUID?) -> (Parent, UUID?)? {
        guard let spaceID = space ?? window.spaceID else { return nil }
        let source = tree(owner(of: window))
        if let anchor, var item = source.item(anchor), !item.isFolder,
           source.scope(of: anchor) == .device, source.spaceID(of: anchor) == spaceID {
            while let host = source.trailParent(of: item.id).flatMap(source.item) { item = host }
            return (item.parent, item.id)
        }
        return (.tabs(spaceID: spaceID), nil)
    }

    /// Where a tab opened from `opener`'s page goes: with nesting off, like a new tab; else its last child, so a run of links keeps its
    /// order under it (a trail). A tab at the depth limit gets it as its next sibling; a pinned
    /// tab or favorite takes no children, so the tab goes to the top of the tabs section.
    func childTabPosition(in window: BrowserWindowState, opener: UUID) -> (Parent, UUID?)? {
        let source = tree(owner(of: window))
        // An agent page's tabs stay in the Agent space whatever the window shows.
        let spaceID = isInAgentSpace(opener) ? agentSpaceID : window.spaceID
        guard settings.nestTabsFromLinks else { return newTabPosition(in: window, space: spaceID, after: opener) }
        guard source.spaceID(of: opener) == spaceID, source.canTakeChild(opener) else {
            if let item = source.item(opener), source.scope(of: opener) == .device,
               source.spaceID(of: opener) == spaceID {
                return (item.parent, opener)
            }
            return newTabPosition(in: window, space: spaceID, after: opener)
        }
        let trail = Parent.folder(itemID: opener)
        return (trail, source.children(of: trail).last?.id)
    }

    /// A new child shows at once, even when its tab was collapsed.
    private func revealTrail(_ parent: Parent) {
        guard case .folder(let hostID) = parent, item(hostID)?.isFolder == false else { return }
        openFolder(hostID)
    }

    // MARK: - Detached Pages

    /// A page outside the tree, for Peek or a mini window. It loads at once, runs the same
    /// navigation, blocking and dialog code as a tab, and stays out of the sidebar until
    /// `adopt(_:in:)` makes it a tab. `endDetached(_:)` closes it.
    public func openDetached(url: URL, profile: Profile, in window: BrowserWindowState?) -> PageSession {
        let session = PageSession(
            itemID: UUID(), url: url, title: url.host ?? url.absoluteString,
            isPrivate: profile.isEphemeral, controller: self)
        session.detachedProfile = profile
        session.detachedWindow = window
        session.loadWebViewIfNeeded()
        return session
    }

    /// A WebKit-created popup from `opener` shown outside the tree (a sign-in window). It keeps
    /// `window.opener`, and WebKit drives its first navigation.
    func openDetachedPopup(configuration: WKWebViewConfiguration, url: URL?, opener: PageSession) -> PageSession? {
        guard let profile = opener.profile,
              let webView = webViews?.makeWebView(configuration: configuration) else { return nil }
        let pageURL = url ?? URL(string: "about:blank")!
        let session = PageSession(
            itemID: UUID(), url: pageURL, title: pageURL.host ?? pageURL.absoluteString,
            isPrivate: opener.isPrivate, controller: self)
        session.detachedProfile = profile
        session.detachedWindow = window(for: opener)
        session.popupOpenerID = opener.itemID
        // A sign-in flow run for an extension may end in this window. It then closes too.
        if let ends = opener.navigationInterceptor {
            session.navigationInterceptor = { [weak session] url in
                guard ends(url) else { return false }
                DispatchQueue.main.async { session?.onClose?() }
                return true
            }
        }
        session.installPopupWebView(webView)
        return session
    }

    /// Makes a detached page a selected tab of `window`, live view and all: a child of `opener`
    /// when Peek opened it from that tab, else below the selected tab. A window whose space uses
    /// another data store opens the URL fresh instead, and the detached page ends.
    @discardableResult
    public func adopt(_ session: PageSession, in window: BrowserWindowState, from opener: UUID? = nil) -> UUID? {
        guard session.isDetached else { return nil }
        let store = window.privateTree != nil ? window.ephemeralProfile : window.spaceID.flatMap { profile(forSpace: $0) }
        guard store === session.detachedProfile,
              let position = opener.flatMap({ childTabPosition(in: window, opener: $0) })
                ?? newTabPosition(in: window, after: window.selectedItemID),
              perform(owner(of: window), "adopt", {
                  try $0.createTab(id: session.itemID, url: session.url, title: session.title, in: position.0, after: position.1)
              }) != nil
        else {
            let id = open(url: session.url, in: window, placement: .newTab, from: opener)
            if let id { inheritGuard(id, from: session.popupOpenerID) }
            endDetached(session)
            return id
        }
        revealTrail(position.0)
        inheritGuard(session.itemID, from: opener ?? session.popupOpenerID)
        session.detachedProfile = nil
        session.detachedWindow = nil
        session.onClose = nil
        register(session, in: window)
        // Extensions could not see the page while it had no item.
        tabEvents?.tabOpened(session)
        select(session.itemID, in: window)
        return session.itemID
    }

    /// Closes a detached page that never became a tab.
    public func endDetached(_ session: PageSession) {
        guard session.isDetached else { return }
        session.onClose = nil
        session.tearDown()
        tabEvents?.tabClosed(itemID: session.itemID)
    }

    /// A WebKit-created popup from `opener`: a new selected tab in the opener's window whose
    /// session owns `webView`. WebKit drives the popup's first navigation.
    @discardableResult
    func adoptPopup(webView: WKWebView, url: URL?, opener: PageSession) -> UUID? {
        guard let window = window(for: opener), let position = childTabPosition(in: window, opener: opener.itemID)
        else { return nil }
        let id = UUID()
        let pageURL = url ?? URL(string: "about:blank")!
        guard perform(owner(of: window), "popup", {
            try $0.createTab(id: id, url: pageURL, title: "New Tab", in: position.0, after: position.1)
        }) != nil else { return nil }
        inheritGuard(id, from: opener.itemID)
        revealTrail(position.0)
        let session = PageSession(
            itemID: id, url: pageURL, title: "New Tab", isPrivate: window.privateTree != nil,
            controller: self)
        session.isPopupHost = true
        register(session, in: window)
        session.installPopupWebView(webView)
        if let url, url.scheme != nil, url.absoluteString != "about:blank" {
            session.load(url)
        }
        // Select only after the session owns its view, so selection cannot create a second one.
        asAgent(agent(of: opener.itemID)) { select(id, in: window) }
        return id
    }

    private func register(_ session: PageSession, in window: BrowserWindowState) {
        if window.privateTree != nil {
            window.privateSessions[session.itemID] = session
        } else {
            addSession(session)
        }
    }

    // MARK: - Selection

    public func select(_ itemID: UUID, in window: BrowserWindowState) {
        select(itemID, in: window, leaving: selectedSession(in: window))
    }

    /// `previous` is what the window showed before; a space switch has already moved on from it.
    private func select(_ itemID: UUID, in window: BrowserWindowState, leaving previous: PageSession?) {
        let owner = owner(of: window)
        let source = tree(owner)
        guard let item = source.item(itemID) else { return }
        if item.isFolder {
            toggleFolder(itemID)
            return
        }
        window.multiSelection.clear()
        // An agent tab never pulls a window into the Agent space; the person opens it to watch.
        // Their own clicks there move the shared agent, never a session's.
        if isInAgentSpace(itemID) {
            if let actingAgent { return selectForAgent(itemID, as: actingAgent) }
            let owner = agentTabs.owner(of: itemID)
            guard window.spaceID == agentSpaceID else { return selectForAgent(itemID, as: owner) }
            if owner == AgentTabs.shared { agentTabs.pick(itemID, for: owner) }
        }
        // Choosing the tab under History shows it, though the selection does not change.
        window.closeHistoryPage()
        let movedSpace = source.spaceID(of: itemID).map { $0 != window.spaceID } ?? false
        if let spaceID = source.spaceID(of: itemID) {
            window.spaceID = spaceID
        }
        guard let spaceID = window.spaceID else { return }
        if previous?.itemID != itemID { window.beginTabSwitch() }
        if movedSpace { sessionDelegate?.windowSpaceChanged(window) }
        window.selectedItemBySpace[spaceID] = itemID
        window.emptiedSpaces.remove(spaceID)
        if case .main = owner {
            let now = Date()
            device.stampActive(itemID, at: now)
            if let previous, tree.item(previous.itemID) != nil { device.stampActive(previous.itemID, at: now) }
        }
        // The latest window to select a page takes its live view; others show a placeholder.
        takeControl(itemID, in: window)
        var recent = window.recentItemsBySpace[spaceID, default: []]
        recent.removeAll { $0 == itemID }
        recent.append(itemID)
        window.recentItemsBySpace[spaceID] = recent.suffix(Self.recentLimit)

        if let session = ensureSession(for: itemID) {
            if let previous, previous !== session {
                previous.captureSwitcherSnapshot()
                dropStaleSwitcherSnapshots()
            }
            session.loadWebViewIfNeeded()
            tabEvents?.tabLoaded(session)
            session.checkMediaState()
            if session !== previous {
                tabEvents?.tabActivated(new: session, previous: previous)
            }
        }
        mirror(window)
        window.refreshCompositor()
    }

    /// Keeps switcher pictures only for each window's 8 most recent tabs (what the card can show).
    private func dropStaleSwitcherSnapshots() {
        let keep = Set(allWindows.flatMap { recentItems(in: $0).prefix(8) })
        for session in sessions where session.switcherSnapshot != nil && !keep.contains(session.itemID) {
            session.switcherSnapshot = nil
        }
    }

    /// This window's tabs in the space it shows, most recently chosen first, still open ones only.
    public func recentItems(in window: BrowserWindowState) -> [UUID] {
        guard let spaceID = window.spaceID else { return [] }
        let source = tree(owner(of: window))
        return (window.recentItemsBySpace[spaceID] ?? []).reversed().filter { source.item($0) != nil }
    }

    public func selectNext(in window: BrowserWindowState) {
        step(1, in: window)
    }

    public func selectPrevious(in window: BrowserWindowState) {
        step(-1, in: window)
    }

    private func step(_ offset: Int, in window: BrowserWindowState) {
        let order = displayOrder(in: window)
        guard !order.isEmpty else { return }
        let current = window.selectedItemID.flatMap { order.firstIndex(of: $0) } ?? (offset > 0 ? -1 : 0)
        let next = (current + offset + order.count) % order.count
        select(order[next], in: window)
    }

    /// 0-based over `displayOrder(in:)`.
    public func select(index: Int, in window: BrowserWindowState) {
        let order = displayOrder(in: window)
        guard order.indices.contains(index) else { return }
        select(order[index], in: window)
    }

    public func selectLast(in window: BrowserWindowState) {
        guard let last = displayOrder(in: window).last else { return }
        select(last, in: window)
    }

    /// Shows a space; its remembered selection (or first item) becomes selected. The space owns
    /// its login context, so this is also the data store, history and cookie switch.
    public func setSpace(_ spaceID: UUID, in window: BrowserWindowState) {
        let source = tree(owner(of: window))
        guard source.space(spaceID) != nil else { return }
        let previous = selectedSession(in: window)
        let changed = window.spaceID != spaceID
        if changed { window.multiSelection.clear() }
        window.spaceID = spaceID
        if changed { sessionDelegate?.windowSpaceChanged(window) }
        let order = displayOrder(in: window)
        if let remembered = window.selectedItemBySpace[spaceID], order.contains(remembered) {
            select(remembered, in: window, leaving: previous)
        } else if !window.emptiedSpaces.contains(spaceID), let first = order.first {
            select(first, in: window, leaving: previous)
        } else {
            window.selectedItemBySpace[spaceID] = nil
            mirror(window)
            window.refreshCompositor()
        }
    }

    /// False when there is no next space, the window being on the last one or the Agent space.
    @discardableResult
    public func selectNextSpace(in window: BrowserWindowState) -> Bool {
        stepSpace(1, in: window)
    }

    @discardableResult
    public func selectPreviousSpace(in window: BrowserWindowState) -> Bool {
        stepSpace(-1, in: window)
    }

    /// 0-based over the window's switchable spaces, the Agent space left out.
    public func selectSpace(at index: Int, in window: BrowserWindowState) {
        let spaces = userSpaces(for: window)
        guard spaces.indices.contains(index) else { return }
        setSpace(spaces[index].id, in: window)
    }

    /// The spaces a person switches between: the Agent space is reached only from its sidebar row.
    public func userSpaces(for window: BrowserWindowState) -> [SpaceRecord] {
        switchableSpaces(for: window).filter { !$0.isAgent }
    }

    private func stepSpace(_ offset: Int, in window: BrowserWindowState) -> Bool {
        let spaces = userSpaces(for: window)
        guard spaces.count > 1, let current = spaces.firstIndex(where: { $0.id == window.spaceID }) else { return false }
        let next = current + offset
        guard spaces.indices.contains(next) else { return false }
        setSpace(spaces[next].id, in: window)
        return true
    }

    // MARK: - Close

    /// A pinned or favorite tab ends its page and keeps the item. Anything in the tabs section,
    /// and any folder, is removed into the reopen history.
    public func close(_ itemID: UUID, archive: Bool = true) {
        guard let owner = owner(ofItem: itemID) else { return }
        let source = tree(owner)
        guard let item = source.item(itemID) else { return }
        if !item.isFolder, source.scope(of: itemID) == .synced {
            // The page it showed, so Reopen Closed Tab can bring it back in place.
            var page = session(for: itemID).map { OpenPage(url: $0.url, title: $0.title) }
            if page == nil, case .main = owner { page = device.openPages[itemID] }
            moveSelectionOff([itemID])
            endSession(itemID)
            if let page, let section = source.section(of: itemID) {
                let entry = ClosedEntry(items: [item], section: section, closedAt: Date(), endedPage: page)
                switch owner {
                case .main:
                    recordClosed(entry)
                case .privateWindow(let window):
                    window.privateClosed.append(entry)
                    if window.privateClosed.count > DeviceState.closedLimit { window.privateClosed.removeFirst() }
                }
            }
            save()
            return
        }
        // A tab with a trail closes alone; its children move up into its place.
        remove(itemID, promotingChildren: !item.isFolder, archiving: archive ? .closed : nil)
    }

    /// Deletes an item and its subtree from the sidebar, pinned tabs and favorites included.
    /// Pages end; reopening the closed entry puts it back in its place.
    public func remove(_ itemID: UUID) {
        remove(itemID, promotingChildren: false)
    }

    func remove(_ itemID: UUID, promotingChildren: Bool, archiving reason: ArchiveReason? = .closed) {
        guard let owner = owner(ofItem: itemID) else { return }
        let ids = promotingChildren ? [itemID] : tree(owner).subtree(of: itemID)
        if let item = tree(owner).item(itemID) { dismissFromLiveFolder(item) }
        moveSelectionOff(Set(ids))
        let marked = guardedAmong(ids)
        var closedEntry: ClosedEntry?
        let change = perform(owner, "remove") { tree in
            let result = try tree.close(itemID, promotingChildren: promotingChildren)
            closedEntry = result.closed
            return result.change
        }
        guard change != nil, var closedEntry else { return }
        closedEntry.carry(marked)
        for id in ids { endSession(id) }
        switch owner {
        case .main:
            if reason != .auto { recordClosed(closedEntry) }
            if let reason { archiveClosed(closedEntry, reason: reason) }
        case .privateWindow(let window):
            window.privateClosed.append(closedEntry)
            if window.privateClosed.count > DeviceState.closedLimit { window.privateClosed.removeFirst() }
        }
    }

    public func close(_ itemIDs: [UUID], archive: Bool = true) {
        grouped {
            // Move every window off the group once, so no member is selected just to be closed.
            moveSelectionOff(Set(itemIDs))
            for id in itemIDs { close(id, archive: archive) }
        }
    }

    public func closeSelected(in window: BrowserWindowState) {
        guard let selected = window.selectedItemID else { return }
        close(selected)
    }

    /// The tab whose page opened `itemID`, which Back returns to once the page has no history.
    public func opener(of itemID: UUID) -> UUID? {
        owner(ofItem: itemID).flatMap { tree($0).trailParent(of: itemID) }
            ?? routedFrom[itemID].flatMap { tree.item($0) != nil ? $0 : nil }
    }

    /// Back with no page left: shows the tab that opened `itemID` and closes it, as Safari and
    /// Zen do. Reopen Closed Tab brings it back.
    public func returnToOpener(_ itemID: UUID, in window: BrowserWindowState) {
        guard let opener = opener(of: itemID) else { return }
        select(opener, in: window)
        close(itemID)
    }

    /// Restores the newest closed entry and selects it. A private window reopens from its own
    /// in-memory history.
    public func reopenLastClosed(in window: BrowserWindowState) {
        let owner = owner(of: window)
        let isPrivate = window.privateTree != nil
        guard let entry = isPrivate ? window.privateClosed.last : device.closed.last,
              let fallbackSpace = window.spaceID ?? tree(owner).orderedSpaces.first?.id else { return }
        // A pinned tab or favorite whose page was closed: reopen that page on the same item.
        if let page = entry.endedPage, let root = entry.items.first, tree(owner).item(root.id) != nil {
            if isPrivate {
                window.privateClosed.removeLast()
            } else {
                dropLastClosed()
                setOpenPage(root.id, page)
            }
            select(root.id, in: window)
            save()
            return
        }
        guard perform(owner, "reopen", { try $0.reopen(entry, fallback: .tabs(spaceID: fallbackSpace)) }) != nil else { return }
        restoreGuard(entry.guarded)
        if isPrivate {
            window.privateClosed.removeLast()
        } else {
            dropLastClosed()
        }
        let restored = entry.items.map(\.id)
        // Older entries for the same items (a page close, then a delete) must not restore them twice.
        if !isPrivate { dropClosed(containing: Set(restored)); dropArchived(containing: Set(restored)) }
        for host in entry.items where host.isFolder || entry.items.contains(where: { $0.parent == .folder(itemID: host.id) }) {
            openFolder(host.id)
        }
        if let firstTab = restored.first(where: { tree(owner).item($0)?.isFolder == false }) {
            select(firstTab, in: window)
        }
    }

    static let recentLimit = 30

    /// Before items disappear (or a pinned tab's page ends), every window selecting one returns
    /// to the item it selected before, else the next item in display order, else the previous.
    func moveSelectionOff(_ ids: Set<UUID>, in windows: [BrowserWindowState]? = nil) {
        for window in windows ?? allWindows {
            for space in window.recentItemsBySpace.keys {
                window.recentItemsBySpace[space]?.removeAll { ids.contains($0) }
            }
            if let split = window.split, ids.contains(split.leftItemID) || ids.contains(split.rightItemID) {
                window.split = nil
            }
            guard let selected = window.selectedItemID, ids.contains(selected), let spaceID = window.spaceID else {
                for (space, item) in window.selectedItemBySpace where ids.contains(item) {
                    window.selectedItemBySpace[space] = nil
                }
                continue
            }
            let order = displayOrder(in: window)
            let index = order.firstIndex(of: selected)
            // Recent items stay eligible inside collapsed folders; ones moved to another space do not.
            let source = tree(owner(of: window))
            // Only open tabs qualify: every tab in the tabs section, and pinned tabs or favorites
            // whose page is still open. With none left the window shows the empty space.
            let isOpen: (UUID) -> Bool = { id in
                // A reopened page is recorded before its session exists.
                source.scope(of: id) == .device || self.session(for: id) != nil || self.device.openPages[id] != nil
            }
            let recent = (window.recentItemsBySpace[spaceID] ?? []).reversed().filter { id in
                guard let item = source.item(id), !item.isFolder, isOpen(id) else { return false }
                return source.spaceID(of: id) == spaceID
            }
            let candidates = recent
                + order.dropFirst(index.map { $0 + 1 } ?? 0).filter { !ids.contains($0) && isOpen($0) }
                + order.prefix(index ?? 0).reversed().filter { !ids.contains($0) && isOpen($0) }
            for (space, item) in window.selectedItemBySpace where ids.contains(item) {
                window.selectedItemBySpace[space] = nil
            }
            if let next = candidates.first {
                select(next, in: window)
            } else {
                window.selectedItemBySpace[spaceID] = nil
                window.emptiedSpaces.insert(spaceID)
                mirror(window)
                window.refreshCompositor()
            }
        }
    }

    // MARK: - Move

    public func move(_ itemID: UUID, to parent: Parent, after: UUID?) {
        guard let owner = owner(ofItem: itemID) else { return }
        let current = session(for: itemID)
        let wasSynced = tree(owner).scope(of: itemID) == .synced
        let currentURL = current?.url ?? (wasSynced ? device.openPages[itemID]?.url : nil)
        // Extensions see the move against the window list the tab was in.
        // ponytail: only the moved item is reported, not tabs inside a moved folder.
        let oldWindow = regularWindows.first { displayOrder(in: $0).contains(itemID) }
        let oldIndex = oldWindow.flatMap { displayOrder(in: $0).firstIndex(of: itemID) }
        let before = tree(owner).item(itemID)
        guard perform(owner, "move", { try $0.move(itemID, to: parent, after: after, currentURL: currentURL) }) != nil else { return }
        if let before, before.parent != parent { dismissFromLiveFolder(before) }
        guard case .main = owner else { return }
        let isSynced = tree.scope(of: itemID) == .synced
        if current != nil {
            tabEvents?.tabMoved(itemID: itemID, from: oldIndex, in: oldWindow, pinnedChanged: wasSynced != isSynced)
        }
        if wasSynced, !isSynced {
            for id in tree.subtree(of: itemID) { setOpenPage(id, nil) }
        } else if !wasSynced, isSynced {
            for id in tree.subtree(of: itemID) {
                guard let page = session(for: id), tree.item(id)?.isFolder == false else { continue }
                setOpenPage(id, OpenPage(url: page.url, title: page.title))
            }
            if case .pinned = tree.section(of: itemID) {
                onTabsPinned?(tree.subtree(of: itemID).filter { tree.item($0)?.isFolder == false })
            }
        }
        unloadPagesOnWrongDataStore(tree.subtree(of: itemID))
        for window in regularWindows { window.refreshCompositor() }
    }

    public func drop(_ itemID: UUID, section: Parent, rows: [Row], index: Int, intoFolder: Bool) {
        let source = treeHolding(section)
        let target = source.dropTarget(section: section, rows: rows, index: index, intoFolder: intoFolder, dragged: itemID)
        if case .folder(let folderID) = target.parent { openFolder(folderID) }
        move(itemID, to: target.parent, after: target.after)
    }

    /// Appends to a pinned section (`.pinned`) or favorites (`.favorites`).
    public func pin(_ itemID: UUID, to parent: Parent) {
        move(itemID, to: parent, after: children(of: parent).last?.id)
    }

    /// Moves a pinned tab or favorite to the top of its space's tabs section.
    public func unpin(_ itemID: UUID) {
        guard let spaceID = unpinSpaceID(itemID) else { return }
        move(itemID, to: .tabs(spaceID: spaceID), after: nil)
    }

    func unpinSpaceID(_ itemID: UUID) -> UUID? {
        spaceID(of: itemID) ?? allWindows.first(where: { $0.selectedItemID == itemID })?.spaceID
    }

    public func rename(_ itemID: UUID, _ customTitle: String?) {
        guard let owner = owner(ofItem: itemID) else { return }
        perform(owner, "rename") { try $0.rename(itemID, customTitle: customTitle) }
    }

    /// A copy of a tab showing its current page: next to it in the tabs section, or at the top of
    /// the window's tabs section for pinned tabs and favorites. The copy is selected.
    @discardableResult
    public func duplicate(_ itemID: UUID, in window: BrowserWindowState) -> UUID? {
        guard let owner = owner(ofItem: itemID), let item = tree(owner).item(itemID),
              case .tab(let url, let pageTitle) = item.kind else { return nil }
        let page = session(for: itemID)
        let deviceScope = tree(owner).scope(of: itemID) == .device
        guard let target = deviceScope ? item.parent : window.spaceID.map({ Parent.tabs(spaceID: $0) }) else { return nil }
        let id = UUID()
        guard perform(owner, "duplicate", {
            var change = try $0.createTab(id: id, url: page?.url ?? url, title: page?.title ?? pageTitle, in: target, after: deviceScope ? itemID : nil)
            if let customTitle = item.customTitle { change.merge(try $0.rename(id, customTitle: customTitle)) }
            return change
        }) != nil else { return nil }
        inheritGuard(id, from: itemID)
        select(id, in: window)
        return id
    }

    // MARK: - Home URL

    /// Loads a synced tab's home URL in its page.
    public func resetToHome(_ itemID: UUID) {
        guard let item = item(itemID), let home = item.url, let owner = owner(ofItem: itemID),
              tree(owner).scope(of: itemID) == .synced else { return }
        if let page = session(for: itemID) {
            page.load(home)
        } else if case .main = owner {
            setOpenPage(itemID, nil)
        }
    }

    /// Makes a synced tab's current page its home URL.
    public func setHomeToCurrent(_ itemID: UUID) {
        guard let current = session(for: itemID)?.url ?? device.openPages[itemID]?.url else { return }
        setHome(itemID, url: current)
    }

    public func setHome(_ itemID: UUID, url: URL) {
        guard let owner = owner(ofItem: itemID) else { return }
        perform(owner, "setHome") { try $0.setURL(itemID, url) }
    }

    // MARK: - Folders

    @discardableResult
    public func createFolder(title: String, in parent: Parent, after: UUID?) -> UUID? {
        let owner: TabsController.Owner?
        switch parent {
        case .favorites(let spaceID), .pinned(let spaceID), .tabs(let spaceID): owner = self.owner(ofSpace: spaceID)
        case .folder(let folderID): owner = self.owner(ofItem: folderID)
        }
        guard let owner else { return nil }
        let id = UUID()
        guard perform(owner, "createFolder", { try $0.createFolder(id: id, title: title, in: parent, after: after) }) != nil else {
            return nil
        }
        openFolder(id)
        return id
    }

    public func toggleFolder(_ folderID: UUID) {
        if isOpen(folder: folderID) {
            setFolder(folderID, open: false)
        } else {
            setFolder(folderID, open: true)
        }
    }

    public func setAllFolders(open: Bool, space spaceID: UUID) {
        guard let owner = owner(ofSpace: spaceID) else { return }
        let source = tree(owner)
        let roots = source.children(of: .pinned(spaceID: spaceID)) + source.children(of: .tabs(spaceID: spaceID))
        for root in roots {
            for id in source.subtree(of: root.id) where source.item(id)?.isFolder == true || source.hasChildren(id) {
                setFolder(id, open: open)
            }
        }
    }

    public func openFolder(_ folderID: UUID) {
        setFolder(folderID, open: true)
    }

    // MARK: - Spaces

    /// A new space in a new profile with an empty website data store, so it starts logged out.
    /// `sharingLoginsWith` puts it in that space's profile instead.
    @discardableResult
    public func createSpace(name: String, icon: String, accentHex: String, after: UUID?, sharingLoginsWith: UUID? = nil, profileName: String? = nil) -> UUID? {
        let id = UUID()
        let store = sharingLoginsWith.flatMap { tree.dataStoreID(for: $0) }
        guard perform(.main, "createSpace", {
            $0.createSpace(id: id, name: name, icon: icon, accentHex: accentHex, after: after, dataStoreID: store,
                           profileName: store == nil ? profileName : nil)
        }) != nil else { return nil }
        return id
    }

    /// The Agent space keeps its name and look, so it never passes for an ordinary space.
    public func updateSpace(_ spaceID: UUID, name: String?, icon: String?, accentHex: String?) {
        guard let owner = owner(ofSpace: spaceID), spaceID != agentSpaceID else { return }
        perform(owner, "updateSpace") { try $0.updateSpace(spaceID, name: name, icon: icon, accentHex: accentHex) }
    }

    /// Not undoable: the editor writes on every drag step, and each would be an undo entry.
    public func setTheme(_ theme: SpaceTheme, forSpace spaceID: UUID) {
        guard let owner = owner(ofSpace: spaceID), spaceID != agentSpaceID else { return }
        perform(owner, "setTheme", undoable: false) { try $0.setTheme(spaceID, theme: theme) }
    }

    func moveSpace(_ spaceID: UUID, after: UUID?) {
        guard let owner = owner(ofSpace: spaceID) else { return }
        perform(owner, "moveSpace") { try $0.moveSpace(spaceID, after: after) }
    }

    // MARK: - Profiles

    public var profiles: [ProfileSummary] { tree.profiles }

    /// Moves a space into the profile with store `storeID`, or a new one when nil. Its pages
    /// reload on the new store, and the store it left is cleared when no space uses it any more.
    public func setProfile(_ spaceID: UUID, to storeID: UUID?, name: String? = nil) {
        guard case .main? = owner(ofSpace: spaceID), let old = profile(forSpace: spaceID),
              perform(.main, "setProfile", { try $0.setProfile(spaceID, to: storeID, name: name) }) != nil
        else { return }
        if storeID == nil, let new = tree.dataStoreID(for: spaceID), new != old.id { onProfileSplit?(new, old.id) }
        unloadPagesOnWrongDataStore(items(inSpace: spaceID).map(\.id))
        if let agent = agentSpaceID { unloadPagesOnWrongDataStore(items(inSpace: agent).map(\.id)) }
        for window in regularWindows where window.spaceID == spaceID { sessionDelegate?.windowSpaceChanged(window) }
        if !tree.orderedSpaces.contains(where: { tree.dataStoreID(for: $0.id) == old.id }) {
            forgetProfile(old.id)
            Task { await old.clearAllData() }
        }
    }

    public func renameProfile(_ storeID: UUID, to name: String) {
        perform(.main, "renameProfile") { try $0.renameProfile(storeID, to: name) }
    }

    /// Pages whose item now belongs to another space reload on that space's data store.
    func unloadPagesOnWrongDataStore(_ ids: [UUID]) {
        for id in ids {
            guard let page = session(for: id), let view = page.webView,
                  page.profile?.dataStore !== view.configuration.websiteDataStore else { continue }
            unload(id)
        }
    }

    /// Deletes a space; its items go to the reopen history and its website data is cleared
    /// unless another space shares it.
    /// Windows showing it move to another space.
    public func deleteSpace(_ spaceID: UUID) {
        guard let owner = owner(ofSpace: spaceID) else { return }
        let source = tree(owner)
        let ids = (source.children(of: .favorites(spaceID: spaceID))
                   + source.children(of: .pinned(spaceID: spaceID))
                   + source.children(of: .tabs(spaceID: spaceID)))
            .flatMap { source.subtree(of: $0.id) }
        // Read while the space still exists. The Agent space's data store is borrowed from the
        // person's space, so it is never cleared, and its tabs stay out of the reopen history.
        let isAgent = source.space(spaceID)?.isAgent == true
        let deleted = isAgent ? nil : profile(forSpace: spaceID)
        let marked = guardedAmong(ids)
        var closed: [ClosedEntry] = []
        guard perform(owner, "deleteSpace", { tree in
            let result = try tree.deleteSpace(spaceID)
            closed = result.closed
            return result.change
        }) != nil else { return }
        for id in ids { endSession(id) }
        if case .main = owner, !isAgent {
            for var entry in closed {
                entry.carry(marked)
                recordClosed(entry)
            }
        }
        if case .main = owner, archive.entries.contains(where: { $0.spaceID == spaceID }) {
            archive.entries.removeAll { $0.spaceID == spaceID }
            saveArchive()
        }
        let spaces = tree(owner).orderedSpaces
        let remaining = spaces.filter { !$0.isAgent } + spaces.filter(\.isAgent)
        for window in allWindows where window.spaceID == spaceID {
            window.selectedItemBySpace[spaceID] = nil
            if let next = remaining.first {
                window.spaceID = nil
                setSpace(next.id, in: window)
            }
        }
        if case .main = owner, let profile = deleted,
           !tree.orderedSpaces.contains(where: { tree.dataStoreID(for: $0.id) == profile.id }) {
            // Its cookies and logins go with it, since no other space uses this data store.
            forgetProfile(profile.id)
            Task { await profile.clearAllData() }
            // The Agent space may have borrowed its logins from this one.
            if let agent = agentSpaceID { unloadPagesOnWrongDataStore(items(inSpace: agent).map(\.id)) }
        }
    }

    // MARK: - Unload

    /// Releases an item's web views; selection first moves off windows showing it.
    public func unload(_ itemID: UUID) {
        guard let page = session(for: itemID) else { return }
        if isVisibleInAnyWindow(itemID) { moveSelectionOff([itemID]) }
        page.unload()
    }

    /// Unloads every page no window shows, except pages playing audio or in picture-in-picture.
    public func unloadAllHidden() {
        for page in sessions where !page.isUnloaded && !isOnScreen(page.itemID)
            && !page.hasPlayingAudio && !page.hasPiPActive {
            page.unload()
        }
    }

    // MARK: - External Undo

    /// Applies a change built elsewhere (the tab organizer's undo) to the main tree.
    public func apply(_ change: Change) {
        applyTreeChange(change, tombstoneSyncedRemovals: true)
    }

    func applyTreeChange(_ change: Change, tombstoneSyncedRemovals: Bool,
                         reconcile: ((Set<UUID>) -> Void)? = nil) {
        let before = Set(tree.items.keys.filter { tree.item($0) != nil })
        if reconcile == nil {
            moveSelectionOff(Set(change.items.compactMap { id, value in value == nil || value?.deletedAt != nil ? id : nil }))
        }
        perform(.main, "apply", undoable: false) { tree in
            tree.apply(change, tombstoneSyncedRemovals: tombstoneSyncedRemovals)
        }
        let removed = before.filter { tree.item($0) == nil }
        for id in removed { endSession(id) }
        reconcile?(removed)
        // Items the change brought back must not also reopen from the history.
        let restored = Set(change.items.keys.filter { !before.contains($0) && tree.item($0) != nil })
        // A tab comes back with the guard it closed with; the entries that carry it go next.
        for marks in device.closed.map(\.guarded) + archive.entries.map(\.guarded) { restoreGuard(marks?.intersection(restored)) }
        dropClosed(containing: restored)
        dropArchived(containing: restored)
        for window in regularWindows { window.refreshCompositor() }
        save()
    }
}
