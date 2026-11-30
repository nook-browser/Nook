// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionBridge.swift
//  Nook
//
//  Lightweight adapters exposing tabs/windows to WKWebExtension.
//

import AppKit
import Foundation
import os
import WebKit
import NookTabsCore
import NookWeb

/// One browser window, regular or private.
final class ExtensionWindowAdapter: NSObject, WKWebExtensionWindow {
    let windowID: UUID
    weak var state: BrowserWindowState?
    private unowned let browserManager: BrowserManager
    /// The extension set that announced this window.
    private weak var manager: ExtensionManager?

    init(window: BrowserWindowState, browserManager: BrowserManager, manager: ExtensionManager) {
        self.windowID = window.id
        self.isPrivate = window.isIncognito || window.privateTree != nil
        self.state = window
        self.browserManager = browserManager
        self.manager = manager
        super.init()
    }

    // MARK: - Window Identity

    override func isEqual(_ object: Any?) -> Bool {
        (object as? ExtensionWindowAdapter)?.windowID == windowID
    }

    override var hash: Int { windowID.hashValue }

    private var nsWindow: NSWindow? { state?.window }

    // The order comes from `ExtensionManager.tabOrder(in:)`, kept per space: one query reads it
    // several times per tab, and Observation drops it when the trees, open folders or device
    // state change.
    func activeTab(for extensionContext: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        guard let state, let manager else { return nil }
        if let front = manager.detachedAdapters(in: state).first(where: { $0.isInFront }) {
            return front
        }
        guard let itemID = browserManager.tabs.selectedItemID(in: state) ?? manager.tabOrder(in: state).ids.first else { return nil }
        return manager.adapter(for: itemID)
    }

    func tabs(for extensionContext: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        guard let state, let manager else { return [] }
        return manager.adapters(in: state) + manager.detachedAdapters(in: state)
    }

    func frame(for extensionContext: WKWebExtensionContext) -> CGRect {
        nsWindow?.frame ?? .zero
    }

    func screenFrame(for extensionContext: WKWebExtensionContext) -> CGRect {
        (nsWindow?.screen ?? NSScreen.main)?.frame ?? .zero
    }

    func focus(for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let window = nsWindow else {
            completionHandler(Self.error(1, "No window to focus"))
            return
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        completionHandler(nil)
    }

    /// Fixed at creation: WebKit caches it.
    let isPrivate: Bool

    func isPrivate(for extensionContext: WKWebExtensionContext) -> Bool { isPrivate }

    func windowType(for extensionContext: WKWebExtensionContext) -> WKWebExtension.WindowType {
        return .normal
    }

    func windowState(for extensionContext: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window = nsWindow else { return .normal }
        if window.isMiniaturized { return .minimized }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        return .normal
    }

    func setWindowState(_ windowState: WKWebExtension.WindowState, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let window = nsWindow else {
            completionHandler(Self.error(4, "No window available"))
            return
        }

        switch windowState {
        case .minimized:
            window.miniaturize(nil)
        case .maximized:
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.zoom(nil)
        case .fullscreen:
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        case .normal:
            if window.isMiniaturized {
                window.deminiaturize(nil)
            } else if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
        @unknown default:
            break
        }

        completionHandler(nil)
    }

    func setFrame(_ frame: CGRect, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let window = nsWindow else {
            completionHandler(Self.error(2, "No window to set frame on"))
            return
        }
        window.setFrame(frame, display: true)
        completionHandler(nil)
    }

    func close(for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let window = nsWindow else {
            completionHandler(Self.error(3, "No window to close"))
            return
        }
        window.performClose(nil)
        completionHandler(nil)
    }

    private static func error(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "ExtensionWindowAdapter", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// One tab item, keyed by item id. The page session is resolved on each call, so an unloaded
/// tab keeps the same adapter, and a reopened tab (same id) compares equal to its old adapter.
final class ExtensionTabAdapter: NSObject, WKWebExtensionTab {
    let itemID: UUID
    private unowned let browserManager: BrowserManager
    /// The extension set this tab belongs to.
    private weak var manager: ExtensionManager?

    /// Set for a Peek or mini window page, which has no item until it is adopted.
    private weak var detachedPage: PageSession?

    init(itemID: UUID, browserManager: BrowserManager, manager: ExtensionManager, detachedPage: PageSession? = nil) {
        self.itemID = itemID
        self.browserManager = browserManager
        self.manager = manager
        self.detachedPage = detachedPage
        super.init()
    }

    // MARK: - Identity (consistent across lookups)

    override func isEqual(_ object: Any?) -> Bool {
        (object as? ExtensionTabAdapter)?.itemID == itemID
    }

    override var hash: Int { itemID.hashValue }

    private var tabs: TabsController { browserManager.tabs }
    private var session: PageSession? { detached ?? tabs.session(for: itemID) }

    /// The page while it is still a Peek or mini window page; nil once adopted as a tab.
    var detached: PageSession? { detachedPage.flatMap { $0.isDetached ? $0 : nil } }

    /// A detached page is in front when Peek shows it over its window or its mini window is key.
    var isInFront: Bool {
        guard let page = detached else { return false }
        guard let window = page.webView?.window else { return true }
        return window.isKeyWindow || window.isMainWindow || window === page.detachedWindow?.window
    }

    /// A page of a private window, Peek and sign-in popups included.
    var isPrivate: Bool {
        detached?.isPrivate ?? session?.isPrivate ?? (privateWindow != nil)
    }

    private var privateWindow: BrowserWindowState? {
        if let page = detached { return page.isPrivate ? page.detachedWindow : nil }
        return browserManager.windowRegistry?.allWindows.first { $0.privateTree?.item(itemID) != nil }
    }

    /// The window this tab belongs to: its private window, else the focused window when it shows
    /// the tab, else any regular window that shows it, else the focused regular window.
    var hostWindow: BrowserWindowState? {
        if isPrivate { return privateWindow.flatMap { $0.privateTree != nil ? $0 : nil } }
        let registry = browserManager.windowRegistry
        let regular = (registry?.allWindows ?? []).filter { $0.privateTree == nil }
        let active = registry?.activeWindow.flatMap { $0.privateTree == nil ? $0 : nil }
        if let page = detached {
            return page.detachedWindow.flatMap { $0.privateTree == nil ? $0 : nil } ?? active ?? regular.first
        }
        let candidates = (active.map { [$0] } ?? []) + regular.filter { $0 !== active }
        return candidates.first { manager?.tabOrder(in: $0).contains(itemID) == true } ?? active ?? regular.first
    }

    private func error(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "ExtensionTabAdapter", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func url(for extensionContext: WKWebExtensionContext) -> URL? {
        if let session { return session.url }
        if case .tab(let url, _)? = tabs.item(itemID)?.kind { return url }
        return nil
    }

    func title(for extensionContext: WKWebExtensionContext) -> String? {
        if let session { return session.title }
        if case .tab(_, let title)? = tabs.item(itemID)?.kind { return title }
        return nil
    }

    func isSelected(for extensionContext: WKWebExtensionContext) -> Bool {
        if detached != nil { return isInFront }
        return tabs.activeWindowSession?.itemID == itemID
    }

    func indexInWindow(for extensionContext: WKWebExtensionContext) -> Int {
        guard let window = hostWindow else { return 0 }
        let order = manager?.tabOrder(in: window) ?? .empty
        return order.index(of: itemID) ?? (detached != nil ? order.count : 0)
    }

    func isLoadingComplete(for extensionContext: WKWebExtensionContext) -> Bool {
        !(session?.isLoading ?? false)
    }

    func isPinned(for extensionContext: WKWebExtensionContext) -> Bool {
        switch tabs.section(of: itemID) {
        case .pinned?, .favorites?: return true
        default: return false
        }
    }

    func isMuted(for extensionContext: WKWebExtensionContext) -> Bool {
        session?.isAudioMuted ?? false
    }

    func isPlayingAudio(for extensionContext: WKWebExtensionContext) -> Bool {
        session?.hasPlayingAudio ?? false
    }

    func isReaderModeActive(for extensionContext: WKWebExtensionContext) -> Bool {
        return false
    }

    func webView(for extensionContext: WKWebExtensionContext) -> WKWebView? {
        // The existing view only, never lazy creation. Tabs are registered with the controller
        // before the compositor assigns a window, so `assignedWebView` would be nil here and
        // WebKit could not match content script messages to this adapter.
        session?.webView
    }

    func activate(for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let page = detached {
            page.webView?.window?.makeKeyAndOrderFront(nil)
            completionHandler(nil)
            return
        }
        guard let window = hostWindow else {
            completionHandler(error(2, "No window"))
            return
        }
        tabs.select(itemID, in: window)
        completionHandler(nil)
    }

    func close(for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let page = detached { page.onClose?() } else { tabs.close(itemID, archive: false) }
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        // An unloaded page reloads by loading its saved URL, without selecting the tab.
        guard let webView = session?.webView else {
            guard let page = tabs.ensureSession(for: itemID) else {
                completionHandler(error(1, "No webview"))
                return
            }
            page.refresh()
            completionHandler(nil)
            return
        }
        if fromOrigin {
            webView.reloadFromOrigin()
        } else {
            webView.reload()
        }
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard ExtensionManager.extensionMayOpen(url, for: extensionContext) else {
            completionHandler(error(4, "Extensions cannot open \(url.scheme ?? "this") URLs"))
            return
        }
        // An unloaded tab gets a page (not selected) that loads `url` directly.
        guard let page = tabs.ensureSession(for: itemID) else {
            completionHandler(error(3, "Tab is not loaded"))
            return
        }
        if page.isUnloaded {
            page.url = url
            page.loadWebViewIfNeeded()
        } else {
            page.load(url)
        }
        completionHandler(nil)
    }

    func setMuted(_ muted: Bool, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        session?.setMuted(muted)
        completionHandler(nil)
    }

    func setZoomFactor(_ zoomFactor: Double, for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        session?.webView?.pageZoom = zoomFactor
        completionHandler(nil)
    }

    func zoomFactor(for extensionContext: WKWebExtensionContext) -> Double {
        // The debugger's probe learns which tab the extension named from this question.
        manager?.compatDebugger.sawTab(itemID, in: extensionContext)
        return Double(session?.webView?.pageZoom ?? 1.0)
    }

    func shouldGrantPermissionsOnUserGesture(for extensionContext: WKWebExtensionContext) -> Bool {
        return true
    }

    func window(for extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        hostWindow.flatMap { manager?.windowAdapter(for: $0) }
    }
}
