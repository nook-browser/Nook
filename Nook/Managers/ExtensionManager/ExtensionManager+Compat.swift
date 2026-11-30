// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionManager+Compat.swift
//  Nook
//
//  Wires `ExtensionCompatBridge` to the app: which APIs it answers, and the app services they use.
//

import AppKit
import Foundation
import NookSettings
import NookWeb
import SwiftData
import UserNotifications
import WebKit

extension ExtensionManager {
    /// The stored form of a granted `nativeMessaging`, as `persistGrantedOptionalPermissions` writes it.
    private static var nativeMessagingGrant: String { String(describing: WKWebExtension.Permission.nativeMessaging) }
    /// The Claude extension's Chrome Web Store id, which is its context's `uniqueIdentifier`. Its tab groups show in
    /// Claude's own orange whatever color it gives them: it recolors each group to tell conversations apart in a tab
    /// strip, a sidebar that nests a conversation's tabs under its first tab does not need that, and one color says
    /// "Claude".
    private static let claudeExtensionID = "fcoeoabgfenejglbffodgkkbkcdhcgfn"

    func setupCompatBridge() {
        let offscreen = ExtensionCompatOffscreen()
        offscreen.shimSource = { [weak self] context in
            guard let path = self?.fetchEntity(id: context.uniqueIdentifier)?.packagePath else { return nil }
            return try? String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent(ExtensionCompatPatcher.shimFile), encoding: .utf8)
        }
        offscreen.sawTab = { [weak self] id, context in self?.compatDebugger.sawTab(id, in: context) }
        compatBridge.register(offscreen)
        compatBridge.register(compatWebNavigation)

        let idle = ExtensionCompatIdle(bridge: compatBridge)
        // Pointer events reach a global monitor without Accessibility access; keys only inside Nook.
        idle.onNextInput = { seen in
            let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
            let monitors = [NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in seen() },
                            NSEvent.addLocalMonitorForEvents(matching: mask) { seen(); return $0 }]
            return { monitors.compactMap { $0 }.forEach(NSEvent.removeMonitor) }
        }
        compatBridge.register(idle)

        let notifications = ExtensionCompatNotifications(bridge: compatBridge)
        if !isDefaultSet { notifications.scope = setID.uuidString + "/" }
        notificationCenter.add(notifications)
        notifications.center = notificationCenter
        notifications.context = { [weak self] in self?.extensionContexts[$0] }
        UNUserNotificationCenter.current().delegate = notificationCenter
        compatBridge.register(notifications)

        let identity = ExtensionCompatIdentity()
        identity.present = { [weak self] url, redirected, closed in self?.presentAuthFlow(url, redirected: redirected, closed: closed) }
        identity.hiddenView = { [weak self] in
            // Never a private window's cookies: the extension may not be allowed in one.
            guard let profile = self?.authFlowSpace()?.profile, !profile.isEphemeral else { return nil }
            return ExtensionCompatSilentPage.view(dataStore: profile.dataStore, userAgent: PlatformUserAgent.custom)
        }
        identity.log = { Self.logger.debug("\($0, privacy: .public)") }
        compatBridge.register(identity)

        let downloads = ExtensionCompatDownloads(bridge: compatBridge)
        // A blob: URL another context made is read where it was made: the offscreen document, or a side panel of this set.
        downloads.pages = { [weak self, weak offscreen] context in
            let panels = ExtensionSidePanelHost.shared.panels.filter { $0.set == self?.setID && $0.extensionID == context.uniqueIdentifier }
            return (offscreen?.view(for: context).map { [$0] } ?? []) + panels.map(\.view)
        }
        // The file joins Nook's own downloads, quarantined as they are, under the profile a sign-in would use and with its
        // privacy. While a panel of the extension is open in a window that reads nothing, it is private with no profile, as
        // that panel's cookie copy is. No profile known is private, as for a page.
        // ponytail: the bridge knows the extension, not which of its pages asked, so a download its worker or a regular
        // window's panel makes while such a panel is open is kept off the list as well; tell the pages apart if that matters.
        downloads.saved = { [weak self] file, source, size, context in
            DownloadManager.setQuarantineAttribute(on: file)
            let profile = self.flatMap { $0.hasPanelReadingNothing(context) ? nil : $0.authFlowSpace()?.profile }
            DownloadManager.shared.listCompletedFile(
                file, size: size, originalURL: source ?? file, from: nil,
                origin: DownloadOrigin(isPrivate: profile?.isEphemeral != false, profileID: profile?.id, pageTitle: nil))
        }
        compatBridge.register(downloads)

        // The panel docks in the browser window in front, as Chrome's does. Its sites' cookies keep its window's profile,
        // and its page loads only once the copy holds them, or none in a private window: a page keeps a session it saw
        // once. A copy not current within 5 s (its cookie stores do not answer) closes a panel whose window reads nothing,
        // which may still hold a profile's session, and opening it again retries; any other panel loads its page anyway,
        // its copy that profile's at worst a moment old: a panel that closes by itself is worse than a late page.
        // A panel whose window reads nothing is refused while another panel of the extension holds a profile's session: one
        // copy serves both.
        compatSidePanel.present = { [weak self] url, context, tab, closed in
            guard let self else { return nil }
            let id = context.uniqueIdentifier
            return ExtensionSidePanelHost.shared.open(url, context: context, perTab: tab != nil, manager: self, closed: { [weak self] in
                closed()
                self?.followSiteCookieSource()
            }, ready: { [weak self, weak context] window, load in
                // A panel asked for before the setup a load queues has run sets it up now: its page waits for the mirror,
                // or, with none, for the copies an earlier session left to go.
                let forgetting = self?.siteCookieMirrors[id] == nil ? context.flatMap { self?.mirrorSiteCookies(of: $0) } : nil
                self?.followSiteCookieSource()
                guard let self else { _ = load(true); return }
                let readsNothing = self.siteCookieSource(of: window).readsNothing
                let settled: (Bool) -> Void = { current in
                    // A panel already gone: nothing to do, nothing to say.
                    guard load(current || !readsNothing), !current else { return }
                    if readsNothing {
                        Self.logger.error("\(id, privacy: .public) side panel closed: its site cookie copy was not emptied within 5 s")
                    } else {
                        Self.logger.error("\(id, privacy: .public) side panel loaded with its site cookie copy not yet current after 5 s")
                    }
                }
                guard let mirror = self.siteCookieMirrors[id] else {
                    guard let forgetting else { _ = load(true); return }
                    return ExtensionCompatSiteCookies.whenDone(forgetting, within: .seconds(5), settled)
                }
                if readsNothing, mirror.isHeldOnStore {
                    Self.logger.error("\(id, privacy: .public) side panel not opened: its window reads no profile's cookies while another panel of the extension holds a profile's session")
                    _ = load(false)
                    return
                }
                mirror.whenCurrent(within: .seconds(5), settled)
            })
        }
        // Panels dock on the side the developer column uses: the left when the sidebar is on the right.
        compatSidePanel.side = { [weak self] in self?.browserManagerRef?.nookSettings?.sidebarPosition == .right ? "left" : "right" }
        compatBridge.register(compatSidePanel)
        // The agent's keys reach the page it drives while the person's focus was in this set's side panel.
        debuggerMayTakeFocus = { [weak self] responder, _ in
            self.map { ExtensionSidePanelHost.shared.isPanel(responder, of: $0.setID) } ?? false
        }

        compatDebugger.page = { [weak self] itemID, context in self?.debuggerPage(itemID, for: context) }
        compatDebugger.setDriven = { [weak self] itemID, on in self?.setDebugged(itemID, on) }
        compatBridge.register(compatDebugger)
        let tabGroups = ExtensionCompatTabGroups(bridge: compatBridge, probe: compatDebugger.probe)
        tabGroups.tint = { $0 == Self.claudeExtensionID ? "claude" : nil }
        // The tabs this set's extensions grouped, as last told: another set's marks are its own to change.
        // ponytail: a tab that leaves its group and joins one again is placed again, and so is every tab of an extension
        // that unloads (an update, a reload, its set going idle) and then groups its tabs again, even one the person
        // moved since; remember the placed tabs past an unload if that ever matters.
        var marked = Set<UUID>()
        tabGroups.marksChanged = { [weak self] marks in
            guard let self, let tabs = self.browserManagerRef?.tabs else { return }
            Self.logger.debug("tab group marks: \(marks.count, privacy: .public)")
            let placements = TabGroupPlacement.newlyPlaced(marks.mapValues(\.head), after: marked)
            tabs.setGroupMarks(tabs.groupMarks.filter { !marked.contains($0.key) }
                .merging(marks.mapValues { TabGroupMark(title: $0.title, color: $0.color, group: $0.head) }) { $1 })
            marked = Set(marks.keys)
            // A tab that joins goes where it would have opened from the head's page, in the window showing the head.
            // ponytail: tabs that join in one change land in id order, not their sidebar order; sort them by display
            // order if extensions often group several tabs Nook had already tied.
            for (item, head) in placements {
                // ponytail: a head inside a closed folder or a collapsed trail is in no window's tab order, so
                // `hostWindow` gives the active window, and when that one shows another space nothing is placed, even
                // if another window shows the head's space; look for that window if it ever matters.
                guard let space = tabs.spaceID(of: head), let window = self.adapter(for: head)?.hostWindow,
                      window.spaceID == space else { continue }
                tabs.adopt(item, openedFrom: head, in: window)
            }
        }
        compatBridge.register(tabGroups)

        // A service worker's WebSocket, which WebKit would freeze (measured). The shim opens one port per socket.
        let sockets = ExtensionCompatWebSocket()
        sockets.userAgent = PlatformUserAgent.custom
        sockets.chromeIDVerified = { [weak self] in self?.hasStoreVerifiedChromeID($0) ?? false }
        sockets.log = { Self.logger.debug("\($0, privacy: .public)") }
        compatBridge.register(sockets)

        compatManagement.installed = { [weak self] in
            guard let self else { return [] }
            return self.installedExtensions.map(self.managementInfo)
        }
        compatManagement.contexts = { [weak self] in Array((self?.extensionContexts ?? [:]).values) }
        compatBridge.register(compatManagement)

        // An extension whose manifest lists nativeMessaging as optional asks for it at run time.
        // WebKit would not prompt, since Nook's channel already holds the permission.
        compatBridge.askForNativeMessaging = { [weak self] context, done in
            guard let self else { return done(false) }
            self.presentPermissionPrompt(
                requestedPermissions: [.nativeMessaging], optionalPermissions: [],
                requestedMatches: [], optionalMatches: [],
                extensionDisplayName: context.webExtension.displayName ?? "Extension",
                isRuntimeRequest: true,
                onDecision: { _, _ in done(true) },
                onCancel: { done(false) },
                extensionLogo: context.webExtension.icon(for: .init(width: 64, height: 64)) ?? NSImage())
        }
        // What the app holds for an extension goes with it: its sites' cookies and its frame host.
        compatBridge.unloaded = { [weak self] context in
            self?.siteCookieMirrors[context.uniqueIdentifier]?.stop()
            self?.frameHost.unload(context)
        }
        compatBridge.nativeMessagingGrantChanged = { [weak self] context, granted in
            guard let self, let entity = self.fetchEntity(id: context.uniqueIdentifier) else { return }
            var grants = Set(entity.grantedOptionalPermissions ?? [])
            if granted { grants.insert(Self.nativeMessagingGrant) } else { grants.remove(Self.nativeMessagingGrant) }
            entity.grantedOptionalPermissions = Array(grants)
            try? self.context.save()
        }
    }

    /// `webNavigation.onHistoryStateUpdated` and `onReferenceFragmentUpdated`, which WebKit never fires.
    func notifySameDocumentNavigation(_ session: PageSession, from old: URL) {
        compatDebugger.pageEvent(session.itemID, method: "Page.navigatedWithinDocument",
                                 params: ["frameId": "main", "url": session.url.absoluteString])
        guard let adapter = openedAdapter(for: session.itemID) else { return }
        compatWebNavigation.sameDocumentNavigation(
            from: old, to: session.url, in: adapter, isPrivate: session.isPrivate, contexts: extensionContexts.values)
    }

    // MARK: - chrome.debugger

    /// The tab as `context` may drive it: a tab of this set with a web view, whose committed
    /// document is one `ExtensionCompatDebugger.mayDrive` allows; a private tab only for an extension allowed in
    /// private windows. Asked for every command, event and dialog.
    private func debuggerPage(_ itemID: UUID, for context: WKWebExtensionContext) -> DebuggerPage? {
        guard let tabs = browserManagerRef?.tabs, let adapter = adapter(for: itemID), adapter.detached == nil,
              let session = tabs.ensureSession(for: itemID), !session.isPrivate || context.hasAccessToPrivateData
        else { return nil }
        // Only a command finds a tab unloaded: an event or a dialog comes from a live page.
        if session.isUnloaded { session.loadWebViewIfNeeded() }
        guard let webView = session.webView,
              ExtensionCompatDebugger.mayDrive(session.committedURL, hasOpener: session.hasOpener,
                                               hasAccess: { context.hasAccess(to: $0, in: adapter) })
        else { return nil }
        return DebuggerPage(webView: webView, bringToFront: { adapter.activate(for: context) { _ in } },
                            prepareInput: { [weak self, weak webView] in if let webView { self?.prepareInput(webView) } })
    }

    /// Keys type only into the first responder of their window: a page a browser window shows becomes it, as far as
    /// `ExtensionCompatDebugger.pageMayTakeFirstResponder` lets it. In its own panel the page is first responder
    /// already.
    private func prepareInput(_ webView: WKWebView) {
        guard let window = webView.window, !(window is DrivenPagePanel), window.firstResponder !== webView,
              ExtensionCompatDebugger.pageMayTakeFirstResponder(webView, from: window.firstResponder, of: window,
                                                                isKey: window.isKeyWindow, mayTake: debuggerMayTakeFocus)
        else { return }
        ExtensionSidePanelHost.shared.moveKeyboard(to: webView, in: window)
    }

    /// A client attached to the tab (on), or its session ended (off): the page is kept where input reaches it, and
    /// its dialogs and console and network log go to the client.
    private func setDebugged(_ itemID: UUID, _ on: Bool) {
        guard let browserManager = browserManagerRef else { return }
        browserManager.setDriven(itemID, on)
        debuggerLoaderIDs[itemID] = nil
        guard let session = browserManager.tabs.session(for: itemID) else { return }
        session.interceptDialog = on ? { [weak self] dialog in
            self?.compatDebugger.interceptDialog(itemID, type: dialog.type, message: dialog.message, defaultPrompt: dialog.defaultPrompt,
                                                 url: dialog.url, respond: dialog.respond) ?? false
        } : nil
        session.onProcessGone = on ? { [weak self] in self?.compatDebugger.tabClosed(itemID) } : nil
        session.setCaptureForced(on)
        session.devCapture?.onEntry = on ? { [weak self] entry in
            for (method, params) in Self.debuggerEvents(for: entry) {
                self?.compatDebugger.pageEvent(itemID, method: method, params: params)
            }
        } : nil
    }

    /// A debugged tab's main frame started a navigation or committed a document, in the commit callback
    /// itself: a client that may not see the new document is detached before anything else runs.
    func debuggerLoadingChanged(_ session: PageSession) {
        let itemID = session.itemID
        guard compatDebugger.isAttached(itemID) else { return }
        switch session.loadingState {
        case .didStartProvisionalNavigation:
            let loader = UUID().uuidString
            debuggerLoaderIDs[itemID] = loader
            let adapter = adapter(for: itemID)
            compatDebugger.navigationStarted(itemID, to: session.webView?.url, loaderId: loader) { url, context in
                adapter.map { adapter in
                    ExtensionCompatDebugger.mayDrive(url, hasOpener: session.hasOpener, hasAccess: { context.hasAccess(to: $0, in: adapter) })
                } ?? false
            }
        case .didCommit:
            let url = session.committedURL ?? URL(string: "about:blank")!
            let origin = url.host.map { "\(url.scheme ?? "")://\($0)" + (url.port.map { ":\($0)" } ?? "") } ?? "null"
            compatDebugger.documentCommitted(itemID, frame: [
                "id": "main", "loaderId": debuggerLoaderIDs.removeValue(forKey: itemID) ?? UUID().uuidString,
                "url": url.absoluteString, "securityOrigin": origin,
                "mimeType": session.isDisplayingPDF ? "application/pdf" : "text/html"])
        default:
            break
        }
    }

    /// A console line or request the page logged, as the CDP events Chrome sends for it.
    private static func debuggerEvents(for entry: DevCapture.Entry) -> [(method: String, params: [String: Any])] {
        switch entry {
        case .console(let line):
            return ExtensionCompatDebugger.consoleEvent(level: line.level, message: line.message, location: line.location, date: line.date)
                .map { [$0] } ?? []
        case .network(let request, let started):
            return ExtensionCompatDebugger.requestEvents(
                id: request.key ?? "", kind: request.kind, method: request.method, url: request.url, started: started,
                state: request.state.rawValue, status: request.status, contentType: request.responseHeaders["content-type"],
                error: request.error, timestamp: ProcessInfo.processInfo.systemUptime)
        }
    }

    /// The space whose cookies a sign-in flow uses: the one in front when it runs this set, else
    /// another window's that does, else the set's first space. Never a profile of another set.
    /// Before any window exists (an extension signs in again at launch), the space the first window
    /// will show: windows reopen from their saved records, the first record first.
    private func authFlowSpace() -> (profile: Profile, window: BrowserWindowState?)? {
        guard let browserManager = browserManagerRef else { return nil }
        let registry = ExtensionSetRegistry.shared
        let front = browserManager.windowRegistry?.mostRecentRegularWindow
        let window = ((front.map { [$0] } ?? []) + browserManager.tabs.regularWindows)
            .first { $0.spaceID != nil && registry.setID(for: $0) == setID }
        // `??` reads the saved records only when no window answers: they are the launch's, before any window exists.
        let space = window?.spaceID
            ?? browserManager.tabs.device.windows.compactMap(\.spaceID)
                .first { browserManager.tabs.tree.space($0) != nil && registry.setID(forSpace: $0) == setID }
            ?? browserManager.tabs.orderedSpaces.first { !$0.isAgent && registry.setID(forSpace: $0.id) == setID }?.id
        return space.flatMap { browserManager.tabs.profile(forSpace: $0) }.map { ($0, window) }
    }

    /// A sign-in page for `identity.launchWebAuthFlow`, in a mini window with the cookies of the space in front.
    private func presentAuthFlow(_ url: URL, redirected: @escaping (URL) -> Bool, closed: @escaping () -> Void) -> (() -> Void)? {
        guard let browserManager = browserManagerRef, let (profile, window) = authFlowSpace() else { return nil }
        let page = browserManager.tabs.openDetached(url: url, profile: profile, in: window)
        page.navigationInterceptor = redirected
        // Closed by the person, or moved to a tab: either way the flow is over.
        let shown = browserManager.externalMiniWindowManager.present(page) { [weak page] in
            page?.navigationInterceptor = nil
            closed()
        }
        guard shown else {
            browserManager.tabs.endDetached(page)
            return nil
        }
        return { [weak page] in page?.onClose?() }
    }

    /// An installed extension as `chrome.management` describes it, with what only a loaded one has.
    func managementInfo(_ installed: InstalledExtension) -> ExtensionCompatManagement.Info {
        var info = installed.managementInfo
        info.baseURL = extensionContexts[installed.id]?.baseURL
        return info
    }

    /// `management.onInstalled`, `onEnabled` and `onDisabled` for the other extensions.
    func notifyManagement(_ extensionId: String, _ change: (ExtensionCompatManagement.Info) -> ExtensionCompatManagement.Change) {
        guard let installed = installedExtensions.first(where: { $0.id == extensionId }) else { return }
        compatManagement.changed(change(managementInfo(installed)))
    }

    /// Tells the bridge what this package may do with native messaging before it can send any. Every load runs this
    /// just before it; the cookies of the extension's own sites follow once it has loaded.
    func loadCompatState(for context: WKWebExtensionContext, entity: ExtensionEntity, load: ExtensionCompatBridge.Load) {
        let added = ExtensionCompatPatcher.addedPermissions(packageAt: URL(fileURLWithPath: entity.packagePath))
        compatBridge.contextLoaded(
            context, ownsChannel: added.contains(ExtensionCompatPatcher.channelPermission),
            nativeMessagingGranted: entity.grantedOptionalPermissions?.contains(Self.nativeMessagingGrant) == true, load: load)
        DispatchQueue.main.async { [weak self, weak context] in
            if let self, let context { self.mirrorSiteCookies(of: context) }
        }
    }

    // MARK: - The cookies of an extension's own sites

    /// A store build's pages check the person's session on the sites its `externally_connectable` names, in the set's
    /// store, where nothing signed them in (measured). Those sites' cookies are copied there from the profile a sign-in
    /// would use, for as long as the extension is loaded and may reach them, and followed while a panel of it is open. A
    /// sideload, even one with a store build's key, gets none. With no mirror, what one wrote in an earlier session is
    /// deleted from the store: the deletion is returned, nil when nothing was left.
    @discardableResult
    private func mirrorSiteCookies(of context: WKWebExtensionContext) -> Task<Void, Never>? {
        let id = context.uniqueIdentifier
        guard context.isLoaded, extensionContexts[id] === context, let store = context.webViewConfiguration?.websiteDataStore
        else { return nil }
        let key = "ExtensionSiteCookies.\(setID.uuidString).\(id)"
        guard hasStoreVerifiedChromeID(context),
              case let hosts = ExtensionCompatSiteCookies.hosts(inManifest: context.webExtension.manifest), !hosts.isEmpty
        else {
            // A mirror of an earlier load would copy for an extension that may have none now.
            siteCookieMirrors[id]?.stop()
            siteCookieMirrors[id] = nil
            return ExtensionCompatSiteCookies.Mirror.forgetCopies(
                in: store.httpCookieStore, defaults: .standard, key: key,
                others: { [weak self] in self?.siteCookieMirrors.filter { $0.key != id }.map(\.value) ?? [] })
        }
        let mirror = siteCookieMirrors[id] ?? ExtensionCompatSiteCookies.Mirror(
            into: store.httpCookieStore, defaults: .standard, key: key,
            log: { Self.logger.debug("\(id, privacy: .public) \($0, privacy: .public)") })
        siteCookieMirrors[id] = mirror
        mirror.hosts = hosts
        mirror.hasAccess = { [weak context] host in
            URL(string: "https://\(host)/").map { context?.hasAccess(to: $0) == true } ?? false
        }
        mirror.sync()
        followSiteCookieSource()
        return nil
    }

    /// The front space or the open panels may have changed. Each mirror copies a profile, never a private one: while a
    /// panel of the extension is open, the profile of the window the first of them opened in, followed until none is open,
    /// so a panel never sees its session change under it; else the one a sign-in would use now, read once.
    /// ponytail: panels of one extension in windows of two profiles all show the first one's session until every one of
    /// them is closed, and a regular window's panel opened while a private window's is open shows no session; a panel whose
    /// window reads no profile's cookies is refused while another panel holds a profile's session (`compatSidePanel.present`).
    /// Hold a source per panel if an extension ever needs two sessions at once.
    func followSiteCookieSource() {
        guard !siteCookieMirrors.isEmpty else { return }
        let front = authFlowSpace()?.profile
        let panels = ExtensionSidePanelHost.shared.panels.filter { $0.set == setID }
        for (id, mirror) in siteCookieMirrors where extensionContexts[id]?.isLoaded == true {
            if let window = panels.first(where: { $0.extensionID == id })?.window {
                let source = siteCookieSource(of: window)
                mirror.hold(source.store, isPrivate: source.readsNothing)
            } else {
                mirror.release()
                mirror.follow(front?.dataStore, isPrivate: front?.isEphemeral ?? false)
            }
        }
    }

    /// Whether a panel of the extension is open in this set in a window that reads no profile's cookies.
    private func hasPanelReadingNothing(_ context: WKWebExtensionContext) -> Bool {
        ExtensionSidePanelHost.shared.panels.contains {
            $0.set == setID && $0.extensionID == context.uniqueIdentifier && $0.window.map { siteCookieSource(of: $0).readsNothing } == true
        }
    }

    /// The store a panel in `window` copies its sites' cookies from, and whether it reads none: a private window, or a
    /// space with no profile or an ephemeral one.
    private func siteCookieSource(of window: BrowserWindowState) -> (store: WKWebsiteDataStore?, readsNothing: Bool) {
        let profile = window.spaceID.flatMap { browserManagerRef?.tabs.profile(forSpace: $0) }
        return (profile?.dataStore, window.isIncognito || profile?.isEphemeral != false)
    }
}

extension InstalledExtension {
    var managementInfo: ExtensionCompatManagement.Info {
        ExtensionCompatManagement.Info(
            id: id, name: name, version: version, description: description ?? "", enabled: isEnabled, manifest: manifest,
            added: ExtensionCompatPatcher.addedPermissions(packageAt: URL(fileURLWithPath: packagePath)))
    }
}

extension WKWebExtension.MatchPattern {
    /// False for a pattern that names extension pages, under either scheme WebKit's patterns take for them: no context is
    /// ever granted one. With the strip (`ExtensionCompatPatcher.stripExtensionPagePatterns`),
    /// the shim's refusal and the denial in `registerContext`, no extension's script reaches another extension's page,
    /// except in one case, measured and kept as a known limit: an extension granted every host of http or https
    /// (`<all_urls>`, `*://*/*`, `https://*/*`, even `https://*/x/*`) or any `file://` pattern that registers, at run
    /// time, a content script whose pattern names an extension-page scheme. WebKit injects it, MAIN world too, whatever
    /// is denied to that extension, pattern or address, and whenever it was denied. Short of `unsupportedAPIs` dropping
    /// the extension's whole `scripting` namespace, the only granularity WebKit honours (it ignores member names), no
    /// public API keeps it out, and Nook takes `scripting` from no extension. A store build's shim refuses the call, but
    /// only cooperatively: deleting its own property brings WebKit's function back. An ephemeral data store for the page
    /// keeps out only extensions not allowed in private windows, and the page loses its storage.
    var mayBeGranted: Bool { !ExtensionCompatPatcher.namesExtensionPages(String(describing: self)) }

    /// Every page of every extension, denied to each context: a granted `<all_urls>` covers extension pages, and
    /// `scripting.executeScript` ran in another extension's page in a tab with that page's API (measured).
    /// WebKit keeps a context's own pages its own whatever is denied. A known difference it brings: an extension with `tabs`
    /// reads an empty address for another extension's page in a tab, where Chrome shows it. Remove when WebKit's
    /// `<all_urls>` stops covering other extensions' pages.
    static var extensionPages: WKWebExtension.MatchPattern? { try? WKWebExtension.MatchPattern(string: "webkit-extension://*/*") }
}
