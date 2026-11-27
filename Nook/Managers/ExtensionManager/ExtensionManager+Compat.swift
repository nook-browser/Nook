// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionManager+Compat.swift
//  Nook
//
//  Wires `ExtensionCompatBridge` to the app: which APIs it answers, and the app services they use.
//

import AppKit
import Foundation
import NookWeb
import SwiftData
import UserNotifications
import WebKit

extension ExtensionManager {
    /// The stored form of a granted `nativeMessaging`, as `persistGrantedOptionalPermissions` writes it.
    private static var nativeMessagingGrant: String { String(describing: WKWebExtension.Permission.nativeMessaging) }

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
            // A configuration of its own, so no extension's scripts run in the page.
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = profile.dataStore
            // Nobody can click in it, so nothing in it plays.
            configuration.mediaTypesRequiringUserActionForPlayback = .all
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
            view.customUserAgent = PlatformUserAgent.custom
            return view
        }
        compatBridge.register(identity)

        // Nook has no side panel: the page gets the window `windows.create({type: "popup"})` gets, at a panel's proportions.
        compatSidePanel.present = { [weak self] url, context, closed in
            guard let self, let controller = self.extensionController,
                  let popup = self.openExtensionPopupWindow(
                      url, frame: CGRect(x: CGFloat.nan, y: CGFloat.nan, width: 400, height: 720), focused: true,
                      extensionContext: context, controller: controller, closed: closed)
            else { return nil }
            return ExtensionCompatSidePanel.Panel(focus: { [weak popup] in popup?.show() }, close: { [weak popup] in popup?.window.close() })
        }
        compatBridge.register(compatSidePanel)

        compatDebugger.page = { [weak self] itemID, context in self?.debuggerPage(itemID, for: context) }
        compatDebugger.setDriven = { [weak self] itemID, on in self?.setDebugged(itemID, on) }
        compatBridge.register(compatDebugger)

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

    /// The tab as `context` may drive it (rulings R14, R17): a tab of this set with a web view, whose committed
    /// document is a web page the extension has host access to, or a blank one; a private tab only for an extension
    /// allowed in private windows. Never a Nook page, an extension's page or a file. Asked for every command, event
    /// and dialog.
    private func debuggerPage(_ itemID: UUID, for context: WKWebExtensionContext) -> DebuggerPage? {
        guard let tabs = browserManagerRef?.tabs, let adapter = adapter(for: itemID), adapter.detached == nil,
              let session = tabs.ensureSession(for: itemID), !session.isPrivate || context.hasAccessToPrivateData
        else { return nil }
        // Only a command finds a tab unloaded: an event or a dialog comes from a live page.
        if session.isUnloaded { session.loadWebViewIfNeeded() }
        guard let webView = session.webView else { return nil }
        // Until its first commit a view shows its initial empty document.
        let url = session.committedURL ?? URL(string: "about:blank")!
        let isWeb = url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https"
        guard url.absoluteString == "about:blank" || (isWeb && context.hasAccess(to: url, in: adapter)) else { return nil }
        return DebuggerPage(webView: webView, bringToFront: { adapter.activate(for: context) { _ in } },
                            prepareInput: { [weak webView] in if let webView { Self.prepareInput(webView) } })
    }

    /// Keys type only into the first responder of their window. A page a browser window shows becomes it, unless that
    /// window is key and the person is typing elsewhere in it. In its own panel the page is first responder already.
    private static func prepareInput(_ webView: WKWebView) {
        guard let window = webView.window, !(window is DrivenPagePanel), window.firstResponder !== webView,
              !(window.isKeyWindow && window.firstResponder is NSText) else { return }
        window.makeFirstResponder(webView)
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

    /// A debugged tab's main frame started a navigation or committed a document (ruling R5), in the commit callback
    /// itself: a client that may not see the new document is detached before anything else runs.
    func debuggerLoadingChanged(_ session: PageSession) {
        let itemID = session.itemID
        guard compatDebugger.isAttached(itemID) else { return }
        switch session.loadingState {
        case .didStartProvisionalNavigation:
            let loader = UUID().uuidString
            debuggerLoaderIDs[itemID] = loader
            compatDebugger.pageEvent(itemID, method: "Page.frameStartedNavigating", params: [
                "frameId": "main", "url": session.webView?.url?.absoluteString ?? "", "loaderId": loader,
                "navigationType": "differentDocument"])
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
    private static func debuggerEvents(for entry: DevCapture.Entry) -> [(String, [String: Any])] {
        switch entry {
        case .console(let line):
            let timestamp = line.date.timeIntervalSince1970 * 1000
            switch line.level {
            case "log", "info", "warn", "error", "debug":
                return [("Runtime.consoleAPICalled", [
                    "type": line.level == "warn" ? "warning" : line.level, "args": [DebuggerProtocol.remoteObject(line.message)],
                    "executionContextId": 1, "timestamp": timestamp])]
            case "uncaught", "unhandledRejection":
                // `file:line`, the line counted from 1; CDP counts from 0.
                let at = line.location ?? ""
                let colon = at.lastIndex(of: ":")
                let lineNumber = colon.flatMap { Int(at[at.index(after: $0)...]) }.map { $0 - 1 } ?? 0
                let error: [String: Any] = ["type": "object", "subtype": "error", "description": line.message]
                return [("Runtime.exceptionThrown", ["timestamp": timestamp, "exceptionDetails": [
                    "text": line.level == "uncaught" ? "Uncaught" : "Uncaught (in promise)",
                    "url": colon.map { String(at[..<$0]) } ?? at, "lineNumber": lineNumber, "columnNumber": 0,
                    "exception": error]])]
            default:
                // A resource that failed to load, or a line Nook wrote itself.
                return []
            }
        case .network(let request, let started):
            let id = request.key ?? ""
            let type = ["fetch": "Fetch", "xhr": "XHR", "script": "Script", "img": "Image", "link": "Stylesheet",
                        "css": "Stylesheet"][request.kind] ?? "Other"
            // CDP's network timestamps are monotonic seconds.
            let timestamp = ProcessInfo.processInfo.systemUptime
            var events: [(String, [String: Any])] = []
            if started {
                events.append(("Network.requestWillBeSent", ["requestId": id, "request": ["url": request.url, "method": request.method],
                                                             "timestamp": timestamp, "type": type]))
            }
            switch request.state {
            case .done:
                let mimeType = request.responseHeaders["content-type"]?.split(separator: ";").first
                    .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                events.append(("Network.responseReceived", ["requestId": id, "type": type, "timestamp": timestamp,
                                                            "response": ["url": request.url, "status": request.status ?? 0, "mimeType": mimeType]]))
            case .failed:
                events.append(("Network.loadingFailed", ["requestId": id, "errorText": request.error ?? "", "timestamp": timestamp]))
            case .pending:
                break
            }
            return events
        }
    }

    /// The space whose cookies a sign-in flow uses: the one in front when it runs this set, else
    /// another window's that does, else the set's first space. Never a profile of another set.
    private func authFlowSpace() -> (profile: Profile, window: BrowserWindowState?)? {
        guard let browserManager = browserManagerRef else { return nil }
        let registry = ExtensionSetRegistry.shared
        let front = browserManager.windowRegistry?.mostRecentRegularWindow
        let window = ((front.map { [$0] } ?? []) + browserManager.tabs.regularWindows)
            .first { $0.spaceID != nil && registry.setID(for: $0) == setID }
        let space = window?.spaceID ?? browserManager.tabs.orderedSpaces
            .first { !$0.isAgent && registry.setID(forSpace: $0.id) == setID }?.id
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

    /// Tells the bridge what this package may do with native messaging before it can send any.
    func loadCompatState(for context: WKWebExtensionContext, entity: ExtensionEntity) {
        let added = ExtensionCompatPatcher.addedPermissions(packageAt: URL(fileURLWithPath: entity.packagePath))
        compatBridge.contextLoaded(
            context, ownsChannel: added.contains(ExtensionCompatPatcher.channelPermission),
            nativeMessagingGranted: entity.grantedOptionalPermissions?.contains(Self.nativeMessagingGrant) == true)
    }
}

extension InstalledExtension {
    var managementInfo: ExtensionCompatManagement.Info {
        ExtensionCompatManagement.Info(
            id: id, name: name, version: version, description: description ?? "", enabled: isEnabled, manifest: manifest,
            added: ExtensionCompatPatcher.addedPermissions(packageAt: URL(fileURLWithPath: packagePath)))
    }
}
