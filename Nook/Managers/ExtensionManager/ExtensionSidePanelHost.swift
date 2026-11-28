// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionSidePanelHost.swift
//  Nook
//
//  The side panels `chrome.sidePanel` opens, for every extension set: each one's page, the browser
//  window and tab it belongs to, and where the person's keys go while an extension drives the page
//  beside its panel. `ExtensionSidePanelColumn` shows them.
//

import AppKit
import NookDesign
import NookWeb
import SwiftUI
import WebKit

@MainActor
@Observable
final class ExtensionSidePanelHost {
    static let shared = ExtensionSidePanelHost()

    /// One extension page docked in a browser window.
    @MainActor
    final class Panel {
        let documentId = UUID().uuidString
        let view: WKWebView
        let extensionID: String
        let set: UUID
        weak var window: BrowserWindowState?
        /// The tab it belongs to; nil for the whole window.
        let itemID: UUID?
        fileprivate let tab: ExtensionCompatOffscreen.HiddenTab
        fileprivate(set) weak var context: WKWebExtensionContext?
        fileprivate let closed: () -> Void
        fileprivate let delegate: PanelDelegate
        /// Takes first responder the first time it shows, as a panel the person just opened does.
        fileprivate var isNew = true
        /// Set by the column that last took the page; one that is leaving never takes it back.
        var holder = 0
        /// The frame of one of the extension's own sites that the frame host shows over the page, and its relay.
        fileprivate(set) var hosted: ExtensionFrameHost.HostedFrame?
        fileprivate var link: ExtensionFrameHost.PanelLink?
        /// The person last clicked in the hosted frame, or it showed while the panel had the keyboard.
        fileprivate var typesInFrame = false
        /// When the page last loaded again after its web process went.
        fileprivate var reloadedAt: Date?
        /// A crash reported and not yet handled: both views of the process report it in one turn.
        fileprivate var crashPending = false
        /// The page is loading again after a crash: if that load fails, nothing is left to show.
        fileprivate var recovering = false
        /// Counts the documents the page has committed: a host request answers for the document that made it.
        fileprivate var documents = 0
        /// Where the panel's keys go: the hosted frame when the person is typing there.
        var keyView: NSView {
            if typesInFrame, let hosted, hosted.view.superview != nil, !hosted.view.isHidden { return hosted.view }
            return view
        }

        fileprivate init(view: WKWebView, context: WKWebExtensionContext, set: UUID, window: BrowserWindowState, itemID: UUID?,
                         sawTab: @escaping (UUID, WKWebExtensionContext) -> Void, closed: @escaping () -> Void) {
            self.view = view
            extensionID = context.uniqueIdentifier
            self.set = set
            self.window = window
            self.itemID = itemID
            tab = ExtensionCompatOffscreen.HiddenTab(view: view, owner: context.uniqueIdentifier, sawTab: sawTab)
            self.context = context
            self.closed = closed
            delegate = PanelDelegate(webView: view)
        }
    }

    /// Oldest first.
    private(set) var panels: [Panel] = []
    /// By window id: the panel where the person last clicked in that window, or that they just opened.
    @ObservationIgnored private var typingInPanel: [UUID: String] = [:]
    @ObservationIgnored private var monitor: Any?
    /// An input event the monitor saw, once AppKit has dispatched it: from then on it is no longer the person acting.
    @ObservationIgnored private var dispatched: NSEvent?
    /// The view Nook is handing the keyboard to now (`give`).
    @ObservationIgnored private var handing: NSView?
    /// By window: its first responder before the change under way. AppKit reports a change before the new first
    /// responder's `becomeFirstResponder` runs (measured, Task 21), which is where `mayBecomeFirstResponder` reads it.
    @ObservationIgnored private var responders: [ObjectIdentifier: Responders] = [:]
    @MainActor
    private final class Responders {
        var observation: NSKeyValueObservation?
        weak var previous: NSResponder?
        /// The view that gets the keyboard back after a page's request was refused, until the next turn gives it.
        weak var restoring: NSView?
    }

    private init() {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            let closing = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panels.filter { $0.window == nil || $0.window?.window === closing }.forEach(self.close)
                if let closing { self.responders[ObjectIdentifier(closing)] = nil }
            }
        }
    }

    // MARK: - Opening and closing

    /// Opens `url` as a panel of the browser window in front, and of the tab selected there when `perTab`. The page is
    /// hosted as the offscreen document is: a tab in no window, announced to its own extension only, so WebKit routes
    /// its messages and ports and no window or tab list shows it. Nil when no window of the set may show it.
    func open(_ url: URL, context: WKWebExtensionContext, perTab: Bool, manager: ExtensionManager,
              closed: @escaping () -> Void) -> ExtensionCompatSidePanel.Panel? {
        guard let window = frontWindow(set: manager.setID, context: context),
              let configuration = context.webViewConfiguration else { return nil }
        // Handlers are keyed by name, so the view gets a controller of its own, as an extension tab does.
        configuration.userContentController = WKUserContentController()
        PopupClipboardHandler.install(in: configuration.userContentController, retainedBy: manager)
        // While another tab is selected the page is in no window, where WebKit would suspend it, and an agent run
        // lives in it (E15). This copy's preferences are its own.
        configuration.preferences.inactiveSchedulingPolicy = .none
        let view = PanelWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 720), configuration: configuration)
        view.isInspectable = true
        let panel = Panel(view: view, context: context, set: manager.setID, window: window, itemID: perTab ? window.selectedItemID : nil,
                          sawTab: { [weak manager] id, context in manager?.compatDebugger.sawTab(id, in: context) }, closed: closed)
        panel.delegate.extensionName = context.webExtension.displayName
        panel.delegate.home = url
        panel.delegate.closed = { [weak self, weak panel] in if let panel { self?.close(panel) } }
        panel.delegate.openTab = { [weak self, weak panel] url in if let panel { self?.openTab(url, from: panel) } }
        // A new document of the panel's page (a reload, a page of its own) has none of the old one's frames: the old one
        // is gone at the commit, not when a load starts, since a load may never commit.
        panel.delegate.committed = { [weak self, weak panel] in
            guard let panel else { return }
            panel.documents += 1
            self?.endHosted(panel)
        }
        panel.delegate.processGone = { [weak self, weak panel] in if let panel { self?.processGone(panel) } }
        panel.delegate.finished = { [weak panel] in panel?.recovering = false }
        // A reload after a crash that fails leaves a blank page: the panel closes instead.
        panel.delegate.failed = { [weak self, weak panel] in
            guard let self, let panel, panel.recovering else { return }
            self.close(panel)
        }
        // A store build's own site in a frame is shown by the frame host (Task 19, E23, E24). Its handler is there from the
        // page's start: the shim takes part only where it finds it.
        let frameHosts = manager.frameHost.hosts(for: context)
        if !frameHosts.isEmpty {
            let link = ExtensionFrameHost.PanelLink()
            link.panelView = view
            panel.link = link
            configuration.userContentController.add(link, name: ExtensionFrameHost.handlerName)
            panel.delegate.hostFrame = { [weak self, weak panel, weak manager] url, decide in
                guard let self, let panel, let manager, url.scheme == "https", let host = url.host,
                      ExtensionCompatSiteCookies.covers(host, frameHosts) else { return decide(.allow) }
                self.hostFrame(url, hosts: frameHosts, in: panel, manager: manager, decide: decide)
            }
        }
        view.uiDelegate = panel.delegate
        view.navigationDelegate = panel.delegate
        withAnimation(NookDesign.Motion.standard) { panels.append(panel) }
        typingInPanel[window.id] = panel.documentId
        watchInput()
        // The context's own call, where the controller's would tell every extension of the tab.
        context.didOpenTab(panel.tab)
        view.load(URLRequest(url: url))
        return ExtensionCompatSidePanel.Panel(
            documentId: panel.documentId,
            focus: { [weak self, weak panel] in if let panel { self?.focus(panel) } },
            close: { [weak self, weak panel] in if let panel { self?.close(panel) } })
    }

    /// The window in front when it runs the set, else another that does; a private one only for an extension
    /// allowed in private windows.
    private func frontWindow(set: UUID, context: WKWebExtensionContext) -> BrowserWindowState? {
        let registry = ExtensionSetRegistry.shared
        guard let windows = registry.browserManager?.windowRegistry else { return nil }
        return ((windows.activeWindow.map { [$0] } ?? []) + windows.allWindows).first {
            $0.window != nil && registry.setID(for: $0) == set && (!$0.isIncognito || context.hasAccessToPrivateData)
        }
    }

    /// Ends a panel: the compat class asked, the page called `window.close()`, or its tab, window or extension went.
    func close(_ panel: Panel) {
        guard let index = panels.firstIndex(where: { $0 === panel }) else { return }
        // Keys that went to the panel go to the page again, not nowhere until a click.
        if let nsWindow = panel.view.window, let responder = nsWindow.firstResponder as? NSView, responder.isDescendant(of: panel.view),
           let page = page(of: panel) {
            give(page, in: nsWindow)
        }
        // The view leaves the window with the column, so the panel slides out with its page.
        withAnimation(NookDesign.Motion.standard) { _ = panels.remove(at: index) }
        if let window = panel.window, typingInPanel[window.id] == panel.documentId { typingInPanel[window.id] = nil }
        if panels.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        // The extension loses the tab now; the page stays on screen for the slide out (Motion.standard, 0.22 s) and
        // goes with the column. A hosted frame goes at once.
        endHosted(panel)
        panel.delegate.hostFrame = nil
        panel.context?.didCloseTab(panel.tab, windowIsClosing: false)
        panel.view.uiDelegate = nil
        panel.view.navigationDelegate = nil
        panel.view.stopLoading()
        panel.closed()
    }

    /// The frame goes; keys it had go to the tab's page, as a closing panel's do.
    private func endHosted(_ panel: Panel) {
        if let view = panel.hosted?.view, let window = view.window, let responder = window.firstResponder as? NSView,
           responder.isDescendant(of: view), let page = page(of: panel) {
            panel.typesInFrame = false
            if let state = panel.window, typingInPanel[state.id] == panel.documentId { typingInPanel[state.id] = nil }
            give(page, in: window)
        }
        panel.hosted?.end()
        panel.hosted = nil
    }

    /// The page of the tab selected in the panel's window.
    private func page(of panel: Panel) -> NSView? {
        guard let window = panel.window, let item = window.selectedItemID else { return nil }
        return ExtensionSetRegistry.shared.browserManager?.getWebView(for: item, in: window.id)
    }

    /// The panel's page, or the frame it hosts, lost its web process; the two share one (measured). The frame goes and
    /// the page loads again; a second crash within 30 s of that reload closes the panel, and after 30 s the count starts
    /// again. Every crash ends in a reload or a close: never a dead page.
    private func processGone(_ panel: Panel) {
        guard panels.contains(where: { $0 === panel }), !panel.crashPending else { return }
        // WebKit tells every view of a process in the same turn: the other view's report is this crash.
        panel.crashPending = true
        endHosted(panel)
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.panels.contains(where: { $0 === panel }) else { return }
            panel.crashPending = false
            let now = Date()
            if let at = panel.reloadedAt, now.timeIntervalSince(at) < 30 { return self.close(panel) }
            guard let home = panel.delegate.home else { return self.close(panel) }
            panel.reloadedAt = now
            panel.recovering = true
            panel.view.load(URLRequest(url: home))
        }
    }

    /// A frame of the panel's page starts to load one of the extension's own sites. The page is asked for that frame; when
    /// it has it, the frame stays on its first, empty document and the frame host shows the address over its box. Any
    /// other case loads as it would, so a frame Nook cannot host stays as it is.
    private func hostFrame(_ url: URL, hosts: [(host: String, subdomains: Bool)], in panel: Panel, manager: ExtensionManager,
                           decide: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let context = panel.context else { return decide(.allow) }
        // The document that asks: a reply that comes after another document committed hosts nothing.
        let document = panel.documents
        manager.frameHost.companion(for: context) { [weak self, weak panel, weak manager] companion in
            guard let self, let panel, let manager, let companion, self.panels.contains(where: { $0 === panel }),
                  panel.documents == document else {
                return decide(.allow)
            }
            let token = UUID().uuidString
            panel.view.callAsyncJavaScript(ExtensionFrameHost.dispatch, arguments: ["d": ["op": "host", "token": token, "url": url.absoluteString]],
                                           in: nil, in: .page) { [weak self, weak panel, weak manager] result in
                guard let self, let panel, let manager, let context = panel.context, self.panels.contains(where: { $0 === panel }),
                      panel.documents == document, case .success(let answer) = result, let attributes = answer as? [String: Any]
                else { return decide(.allow) }
                guard let hosted = ExtensionFrameHost.HostedFrame(
                    url, hosts: hosts, attributes: attributes, token: token, context: context, companion: companion, over: panel.view,
                    sawTab: { [weak manager] id, context in manager?.compatDebugger.sawTab(id, in: context) })
                else {
                    // The page let go of its frame for Nook: it gets it back, and loads it as it would.
                    panel.view.callAsyncJavaScript(ExtensionFrameHost.dispatch, arguments: ["d": ["op": "unhost", "token": token]],
                                                   in: nil, in: .page, completionHandler: nil)
                    return decide(.allow)
                }
                decide(.cancel)
                panel.hosted?.end()
                panel.hosted = hosted
                panel.link?.hosted = hosted
                hosted.openTab = { [weak self, weak panel] url in if let panel { self?.openTab(url, from: panel) } }
                hosted.gone = { [weak self, weak panel, weak hosted] in
                    guard let panel, let hosted, panel.hosted === hosted else { return }
                    self?.endHosted(panel)
                }
                hosted.crashed = { [weak self, weak panel] in if let panel { self?.processGone(panel) } }
                // Keys the panel had go to the framed page once it shows, as focus goes into a frame that takes it.
                hosted.showed = { [weak self, weak panel] in
                    guard let self, let panel, let window = panel.view.window, window.firstResponder === panel.view else { return }
                    panel.typesInFrame = true
                    self.give(panel.keyView, in: window)
                }
            }
        }
    }

    /// A link the panel's page follows away from the extension, or opens in a new window: a new tab in front, in the
    /// space its window shows. Only where the extension may send a tab.
    private func openTab(_ url: URL, from panel: Panel) {
        guard let window = panel.window, let context = panel.context, ExtensionManager.extensionMayOpen(url, for: context)
        else { return }
        ExtensionSetRegistry.shared.browserManager?.tabs.open(url: url, in: window, placement: .newTab)
    }

    func tabClosed(_ itemID: UUID) {
        panels.filter { $0.itemID == itemID }.forEach(close)
    }

    /// A tab that moved to a space another window shows takes its panel along; one that left the set closes it.
    func tabMoved(_ itemID: UUID) {
        let registry = ExtensionSetRegistry.shared
        guard let windows = registry.browserManager?.windowRegistry,
              let space = registry.browserManager?.tabs.tree.spaceID(of: itemID) else { return }
        let moving = panels.filter { $0.itemID == itemID && $0.window?.spaceID != space }
        guard !moving.isEmpty else { return }
        for panel in moving {
            guard let window = ((windows.activeWindow.map { [$0] } ?? []) + windows.allWindows)
                .first(where: { $0.spaceID == space && $0.window != nil }) else { continue }
            guard registry.setID(for: window) == panel.set else { close(panel); continue }
            panel.window = window
            // Any column of the new window may take the page.
            panel.holder = 0
        }
        // Which window a panel shows in is not observed: the list changing is what views watch.
        panels = panels
    }

    // MARK: - Showing

    /// The panel `window` shows: its selected tab's before the window's own, the one opened last first.
    func panel(in window: BrowserWindowState) -> Panel? {
        let mine = panels.filter { $0.window === window }
        return mine.last { $0.itemID != nil && $0.itemID == window.selectedItemID } ?? mine.last { $0.itemID == nil }
    }

    /// The column put the panel's page in its window. First responder changes on the next turn, out of SwiftUI's update.
    func didShow(_ panel: Panel) {
        if let window = panel.view.window { watchResponder(of: window) }
        guard panel.isNew else { return }
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel.isNew, self.panels.contains(where: { $0 === panel }),
                  let window = panel.view.window else { return }
            panel.isNew = false
            self.give(panel.keyView, in: window)
        }
    }

    /// Brings the panel's page keyboard focus while it shows. It selects no tab.
    func focus(_ panel: Panel) {
        guard let window = panel.view.window else { return }
        give(panel.keyView, in: window)
    }

    /// Whether `responder` is in a panel of `set`: the agent's keys may take first responder from it (ruling R32).
    func isPanel(_ responder: NSResponder, of set: UUID) -> Bool {
        guard let view = responder as? NSView else { return false }
        return panels.contains { $0.set == set && view.isDescendant(of: $0.view) }
    }

    // MARK: - Keyboard (ruling R30)

    /// A window has one first responder, which the agent takes for the page it drives. The person's own keys go where
    /// they last clicked: into the panel when that was the panel, or when they just opened it. `DebuggerProtocol` hands
    /// the agent's clicks to the view, so they never come here; a key of the agent's that the page leaves unhandled
    /// does come back through `NSApp.sendEvent`, and is skipped.
    private func watchInput() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            if let self, let window = event.window {
                if event.type != .keyDown { self.mouseDown(event, in: window) }
                else if !DebuggerProtocol.sent(event) { self.keyDown(in: window) }
                // The main queue runs this once AppKit has dispatched the event.
                DispatchQueue.main.async { [weak self] in self?.dispatched = event }
            }
            return event
        }
    }

    /// The browser window state of a window that has panels.
    private func state(of window: NSWindow) -> BrowserWindowState? {
        panels.lazy.compactMap(\.window).first { $0.window === window }
    }

    private func mouseDown(_ event: NSEvent, in window: NSWindow) {
        guard let state = state(of: window) else { return }
        let hit = window.contentView?.hitTest(event.locationInWindow)
        // A click while WebKit's autocorrection bubble shows is spent by AppKit on accepting the correction: the web view
        // under the pointer gets neither the keyboard nor the click (measured, Task 21: no first responder change, no
        // mouseDown). Accepted here first, the click goes through. The bubble is the holder's, or the clicked page's when
        // that page moved its own focus. Remove when AppKit delivers that click.
        let entry = responders[ObjectIdentifier(window)]
        if let web = hit.flatMap({ sequence(first: $0, next: \.superview).first { $0 is WKWebView } }) {
            // The view a refused request is about to give the keyboard back to holds it as far as the person knows.
            let holder = (window.firstResponder as? WKWebView) ?? (entry?.restoring as? WKWebView)
            if holder !== web {
                for view in [holder, web].compactMap({ $0 }) { NSSpellChecker.shared.dismissCorrectionIndicator(for: view) }
            }
            // The click decides where the keyboard goes.
            entry?.restoring = nil
        }
        let clicked = panels.first { $0.view.window === window && hit?.isDescendant(of: $0.view) == true }
        typingInPanel[state.id] = clicked?.documentId
        if let clicked { clicked.typesInFrame = clicked.hosted.map { hit?.isDescendant(of: $0.view) == true } ?? false }
    }

    /// Only a panel that shows in the window takes the keys, and only from a driven page.
    private func keyDown(in window: NSWindow) {
        guard let id = state(of: window).flatMap({ typingInPanel[$0.id] }),
              let panel = panels.first(where: { $0.documentId == id }), panel.view.window === window,
              let responder = window.firstResponder, isDrivenPage(responder) else { return }
        give(panel.keyView, in: window)
    }

    /// Moves the keyboard for the person or for Nook: `mayBecomeFirstResponder` lets it into or out of a panel.
    func give(_ view: NSView, in window: NSWindow) {
        handing = view
        defer { handing = nil }
        window.makeFirstResponder(view)
    }

    /// WebKit makes a web view first responder when its page calls `focus()`, even from a view that does not hold the
    /// keyboard (measured, Task 21: an offscreen tab's page took it from the hosted chat). Into or out of a panel only the
    /// person moves the keyboard, with an input event being dispatched, or Nook (`give`); a page's request is refused, and
    /// the view that held the keyboard gets it back. VoiceOver and Switch Control move it the way a page does, so with
    /// either on nothing is refused.
    /// shortcut: a Tab that WebKit passes to the next key view crosses into or out of a panel only by a click, upgrade
    /// when a panel joins the window's key view loop.
    func mayBecomeFirstResponder(_ view: NSView) -> Bool {
        guard let window = view.window, let previous = responders[ObjectIdentifier(window)]?.previous as? NSView,
              previous !== view, previous.window === window, previous is WKWebView,
              isInPanel(view) || isInPanel(previous), handing !== view, !isPersonsInput(in: window),
              !NSWorkspace.shared.isVoiceOverEnabled, !NSWorkspace.shared.isSwitchControlEnabled else { return true }
        // AppKit makes the window first responder when the new one refuses, once the old one has resigned.
        let entry = responders[ObjectIdentifier(window)]
        entry?.restoring = previous
        DispatchQueue.main.async { [weak self, weak window, weak previous, weak entry] in
            guard let self, let window, let previous, let entry, entry.restoring === previous else { return }
            entry.restoring = nil
            guard previous.window === window, window.firstResponder === window else { return }
            self.give(previous, in: window)
        }
        return false
    }

    private func isInPanel(_ view: NSView) -> Bool {
        panels.contains { view.isDescendant(of: $0.view) }
    }

    /// A click or key in `window` that AppKit is dispatching now.
    private func isPersonsInput(in window: NSWindow) -> Bool {
        guard let event = NSApp.currentEvent, event.window === window, event !== dispatched else { return false }
        return [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].contains(event.type)
    }

    private func watchResponder(of window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard responders[id] == nil else { return }
        let entry = Responders()
        entry.observation = window.observe(\.firstResponder, options: [.old]) { [weak entry] _, change in
            MainActor.assumeIsolated { entry?.previous = change.oldValue ?? nil }
        }
        responders[id] = entry
    }

    /// Whether `responder` is the page of a tab a debugger client is attached to.
    private func isDrivenPage(_ responder: NSResponder) -> Bool {
        let registry = ExtensionSetRegistry.shared
        guard let view = responder as? NSView,
              let page = sequence(first: view, next: \.superview).first(where: { $0 is WKWebView }) as? WKWebView,
              let session = registry.browserManager?.tabs.session(for: page) else { return false }
        return registry.loadedManagers.contains { $0.compatDebugger.isAttached(session.itemID) }
    }
}

/// A panel's page, and the site its frame hosts: a page's own `focus()` moves no keyboard into or out of a panel.
final class PanelWebView: WKWebView {
    override func becomeFirstResponder() -> Bool {
        ExtensionSidePanelHost.shared.mayBecomeFirstResponder(self) && super.becomeFirstResponder()
    }
}

/// The panel page's dialogs and file pickers are an extension popup's. `window.close()` closes the panel, as the Claude
/// panel does when its toolbar button is clicked again. Its main frame stays on the extension: a link elsewhere, or
/// one for a new window, opens in a tab.
private final class PanelDelegate: PopupUIDelegate, WKNavigationDelegate {
    var closed: (() -> Void)?
    var openTab: ((URL) -> Void)?
    /// A frame the page itself started begins a navigation; the host decides it.
    var hostFrame: ((URL, @escaping (WKNavigationActionPolicy) -> Void) -> Void)?
    /// The main frame committed another document.
    var committed: (() -> Void)?
    /// The main frame's load finished, or failed.
    var finished: (() -> Void)?
    var failed: (() -> Void)?
    var processGone: (() -> Void)?
    /// The page the panel opened, whose origin its main frame keeps.
    var home: URL?

    func webViewDidClose(_ webView: WKWebView) { closed?() }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed?() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished?() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed?() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed?() }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { processGone?() }

    /// No "Reload Extension Popup": reloading the panel would lose what it holds, a conversation for one.
    override func webView(_ webView: WKWebView, contextMenu: NSMenu) -> NSMenu { contextMenu }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // `sourceFrame` is nil for a navigation the app started, whatever its type says.
        if navigationAction.targetFrame?.isMainFrame == false, (navigationAction.sourceFrame as WKFrameInfo?)?.isMainFrame == true,
           let url = navigationAction.request.url, let hostFrame {
            return hostFrame(url, decisionHandler)
        }
        guard navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
              url.scheme != home?.scheme || url.host != home?.host else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        open(url)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        navigationAction.request.url.map(open)
        return nil
    }

    /// Opens `url` in a tab; a blank page is nothing to open.
    private func open(_ url: URL) {
        guard !url.absoluteString.isEmpty, url.absoluteString != "about:blank" else { return }
        openTab?(url)
    }
}
