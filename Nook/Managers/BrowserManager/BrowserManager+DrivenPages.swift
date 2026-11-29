// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserManager+DrivenPages.swift
//  Nook
//
//  Where a page a debugger client drives lives. Input reaches a page only in a window, and keys
//  only as its window's first responder (DebuggerProtocol.swift), so a driven page no browser
//  window shows sits in an off-screen panel of its own, first responder there. Never hidden in the
//  person's window: a page focusing a field there takes their first responder. A window that shows
//  the tab takes the view; when it lets go while the tab is still driven, the view goes back.
//

import AppKit
import WebKit
import NookWeb

extension BrowserManager {
    /// On: the tab's page loads and stays where input reaches it. Off: it is an ordinary tab again.
    func setDriven(_ itemID: UUID, _ on: Bool) {
        guard on else { return DrivenPagePanel.release(itemID) }
        guard let session = tabs.ensureSession(for: itemID) else { return }
        session.loadWebViewIfNeeded()
        guard let view = session.webView else { return }
        // The size of the page area of the window the tab belongs to.
        let area = tabs.window(for: session).flatMap { webViewCoordinator?.compositorContainerView(for: $0.id)?.bounds.size }
        DrivenPagePanel.drive(view, of: itemID, size: area.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? DrivenPagePanel.defaultSize)
    }

    /// The tab's view is going (closed, unloaded, replaced): its debugger session ends, which closes its panel, and a
    /// command still running in the page lets the view go, also when the client detached before.
    func releaseDrivenPage(_ session: PageSession) {
        guard DrivenPagePanel.viewReleased(session.itemID), let view = session.webView else { return }
        ExtensionSetRegistry.shared.loadedManagers.forEach { $0.compatDebugger.tabClosed(session.itemID) }
        // Leaving the document settles a promise an evaluation awaits forever, whose task holds the view. Once the
        // page has let go of the view, so it hears nothing of this load.
        DispatchQueue.main.async {
            (view as? FocusableWKWebView)?.owningSession = nil
            view.load(URLRequest(url: URL(string: "about:blank")!))
        }
    }
}

extension NSView {
    /// False in a driven page's panel: that window is off screen and never key, so a sheet or panel begun there could
    /// never be answered. False too for a driven page's view in no window: a browser window let go of it and its panel
    /// takes it back on a later turn (`DrivenPagePanel.viewLeftWindow`); nobody sees the page meanwhile. Every presenter
    /// then answers at once, as it does for an agent page. A windowless view of a tab that is not driven may still ask.
    var canShowDialogs: Bool {
        if window is DrivenPagePanel { return false }
        guard window == nil, let itemID = (self as? FocusableWKWebView)?.owningSession?.itemID else { return true }
        return !DrivenPagePanel.isDriven(itemID)
    }
}

/// A driven page's window while no browser window shows it: off screen, borderless, non-activating, never key or
/// main, with the page its first responder. The panel DebuggerProtocolCheck measures. One per driven tab.
final class DrivenPagePanel: NSPanel {
    static let defaultSize = NSSize(width: 1280, height: 800)
    /// By item id, for as long as the tab is driven, wherever its view is.
    private static var panels: [UUID: DrivenPagePanel] = [:]
    /// Items whose current view a client has driven: a command it left running may hold the view after a detach.
    private static var drivenViews: Set<UUID> = []

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static func isDriven(_ itemID: UUID) -> Bool { panels[itemID] != nil }

    /// The item's view is going: whether a client drove it since it was made.
    static func viewReleased(_ itemID: UUID) -> Bool { drivenViews.remove(itemID) != nil }

    static func drive(_ view: WKWebView, of itemID: UUID, size: NSSize) {
        drivenViews.insert(itemID)
        let panel = panels[itemID] ?? {
            let panel = DrivenPagePanel(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: size),
                                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSView(frame: NSRect(origin: .zero, size: size))
            panel.orderBack(nil)
            panels[itemID] = panel
            return panel
        }()
        panel.host(view, size: size)
    }

    /// The tab is no longer driven: its view, unless a window shows it, is a background tab's again, in no window.
    static func release(_ itemID: UUID) {
        guard let panel = panels.removeValue(forKey: itemID) else { return }
        panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
        panel.close()
    }

    /// A window let go of a driven page's view. Once the compositor has finished moving views, the view goes back
    /// to its panel if no other window took it.
    static func viewLeftWindow(_ view: FocusableWKWebView) {
        guard let itemID = view.owningSession?.itemID, isDriven(itemID) else { return }
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window == nil, view.owningSession?.webView === view, let panel = panels[itemID] else { return }
            panel.host(view, size: view.frame.isEmpty ? defaultSize : view.frame.size)
        }
    }

    /// Takes the view, sized like the page area it comes from, unless a browser window has it: one hidden with the app
    /// (Cmd-H) or minimized shows it again when it comes back.
    private func host(_ view: WKWebView, size: NSSize) {
        if let window = view.window, window !== self { return }
        setContentSize(size)
        view.frame = contentView?.bounds ?? NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]
        contentView?.addSubview(view)
        makeFirstResponder(view)
    }
}
