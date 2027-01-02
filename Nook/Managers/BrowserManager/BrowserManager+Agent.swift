// Licensed under GPL-3.0. See LICENSE.
//
//  BrowserManager+Agent.swift
//  Nook
//
//  Keeps each DevMCP agent's page rendering while the person looks at another space. WebKit
//  treats a page outside any window as hidden (no rendering, 1 Hz timers), so the agents' pages
//  sit in a browser window, in a view placed outside the window's content area: nothing draws,
//  no tracking area or click reaches them, and WebKit still counts them visible. After 30 s with
//  no tool call from its agent a page leaves the window and costs what a background tab does.
//

import AppKit
import WebKit
import NookTabsCore
import NookWeb

@MainActor private var agentIdle: [String: Task<Void, Never>] = [:]
/// Agents whose page is out of the window for being idle; their next tool call clears it.
@MainActor private var agentParked: Set<String> = []

extension BrowserManager {
    private static let agentIdleDelay: Duration = .seconds(30)
    /// How long after parking an agent's tabs are closed.
    private static let agentCloseDelay: Duration = .seconds(30 * 60)

    func installAgentPageHost() {
        tabs.onAgentPage = { [weak self] session in
            guard let self, let agent = self.tabs.agent(of: session.itemID),
                  !agentParked.contains(agent) || self.tabs.hasAgentCall(agent) else { return }
            agentParked.remove(agent)
            self.hostAgentPage(session)
            self.scheduleAgentIdle(agent)
        }
    }

    /// `agent`'s page, loaded, in a window and counted as used. Nil when it has no tab;
    /// throws when the tab's page cannot be made.
    func agentWebView(for agent: String) throws -> WKWebView? {
        guard let id = tabs.agentItem(for: agent) else { return nil }
        guard let session = tabs.ensureSession(for: id) else { throw AgentPageError.noPage }
        session.loadWebViewIfNeeded()
        guard let view = session.webView else { throw AgentPageError.noPage }
        compositorManager.markTabAccessed(id)
        agentParked.remove(agent)
        hostAgentPage(session)
        scheduleAgentIdle(agent)
        return view
    }

    /// Puts an agent's page in the active window's hidden host when no open window holds it; a
    /// window that shows the Agent space takes it from there itself.
    func hostAgentPage(_ session: PageSession) {
        guard tabs.isAgentItem(session.itemID), let view = session.webView,
              let window = windowRegistry?.mostRecentRegularWindow?.window,
              let content = window.contentView else { return }
        dropStaleAgentPages()
        // Already in a window that is still open; a closed one no longer renders it.
        if let current = view.window, current === window || current.isVisible || current.isMiniaturized { return }
        let host = content.subviews.first { $0 is AgentPageHostView } ?? {
            let host = AgentPageHostView(frame: content.bounds.offsetBy(dx: -AgentPageHostView.offset, dy: 0))
            host.autoresizingMask = [.width, .height]
            host.alphaValue = 0
            // Clipped and outside the content area, so its visible rect, and every tracking area
            // in it, is empty.
            host.clipsToBounds = true
            content.addSubview(host, positioned: .below, relativeTo: nil)
            return host
        }()
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
    }

    /// One page per agent: a page its agent has moved on from goes back to being a background tab.
    private func dropStaleAgentPages() {
        for state in tabs.regularWindows {
            for host in state.window?.contentView?.subviews ?? [] where host is AgentPageHostView {
                for page in host.subviews {
                    let item = (page as? FocusableWKWebView)?.owningSession?.itemID
                    if item.map(tabs.isAgentItem) != true { page.removeFromSuperview() }
                }
            }
        }
    }

    /// Takes `agent`'s page out of its host once it has made no call for `agentIdleDelay`.
    private func scheduleAgentIdle(_ agent: String) {
        agentIdle[agent]?.cancel()
        agentIdle[agent] = Task { @MainActor [weak self] in
            repeat {
                try? await Task.sleep(for: Self.agentIdleDelay)
                if Task.isCancelled { return }
            } while self?.tabs.hasAgentCall(agent) == true
            guard let self, let view = self.tabs.agentItem(for: agent).flatMap(self.tabs.session(for:))?.webView,
                  view.superview is AgentPageHostView else { return }
            agentParked.insert(agent)
            view.removeFromSuperview()
            try? await Task.sleep(for: Self.agentCloseDelay)
            if Task.isCancelled { return }
            self.closeIdleAgentTabs(of: agent)
        }
    }

    /// Closes `agent`'s regular tabs and forgets it, unless it has a call running. While a window
    /// shows the Agent space its tabs stay, free for any agent.
    func closeIdleAgentTabs(of agent: String) {
        guard let space = tabs.agentSpaceID, !tabs.hasAgentCall(agent) else { return }
        let page = tabs.agentItem(for: agent).flatMap(tabs.session(for:))?.webView
        if !tabs.regularWindows.contains(where: { $0.spaceID == space }) { tabs.closeAgentTabs(of: agent) }
        tabs.releaseAgent(agent)
        agentParked.remove(agent)
        agentIdle.removeValue(forKey: agent)?.cancel()
        // A kept tab's page stops rendering with its agent.
        if let page, page.superview is AgentPageHostView { page.removeFromSuperview() }
    }
}

enum AgentPageError: LocalizedError {
    case noPage
    var errorDescription: String? { "The Agent space's tab has no page" }
}

/// Holds the agents' pages out of sight: transparent, outside the content area, never the target
/// of a click.
final class AgentPageHostView: NSView {
    /// How far left of the content area the host sits; wider than any window.
    static let offset: CGFloat = 20_000
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { [] }
}
