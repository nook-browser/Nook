// Licensed under GPL-3.0. See LICENSE.
//
//  TabsController+Agent.swift
//  NookWeb
//
//  The Agent space: where DevMCP agents browse, with the person's logins. Agent activity never
//  changes what a window shows; the person opens the space to watch, like any other.
//

import Foundation
import NookTabsCore

extension TabsController {
    public var agentSpaceID: UUID? { tree.agentSpace?.id }

    public func isInAgentSpace(_ itemID: UUID) -> Bool {
        guard let agent = agentSpaceID else { return false }
        return tree.spaceID(of: itemID) == agent
    }

    /// The Agent space, made on first use with the logins of `window`'s space.
    @discardableResult
    public func ensureAgentSpace(loginsFrom window: BrowserWindowState?) -> UUID? {
        if let existing = agentSpaceID { return existing }
        var made: UUID?
        perform(.main, "agentSpace", undoable: false) { tree in
            guard let result = tree.ensureAgentSpace(loginsFrom: window?.spaceID) else { throw TreeError.missingSpace }
            made = result.id
            return result.change
        }
        return made
    }

    /// The Agent space's tabs, closed folders and trails included: collapsing one while watching
    /// must not move an agent off its tab.
    private var agentOrder: [UUID] { agentSpaceID.map(allTabs(inSpace:)) ?? [] }

    /// The agent working in `itemID`, nil outside the Agent space.
    public func agent(of itemID: UUID) -> String? {
        isInAgentSpace(itemID) ? agentTabs.owner(of: itemID) : nil
    }

    /// The tabs `agent`'s tools list and act on.
    public func agentOrder(for agent: String) -> [UUID] { agentTabs.visible(to: agent, in: agentOrder) }

    /// The tab `agent` works in.
    public func agentItem(for agent: String) -> UUID? { agentTabs.current(of: agent, in: agentOrder) }

    /// Whether some agent works in `itemID` now.
    public func isAgentItem(_ itemID: UUID) -> Bool {
        agent(of: itemID).map { agentItem(for: $0) == itemID } ?? false
    }

    /// Runs `body` with the tabs it opens or selects counted as `agent`'s.
    public func asAgent<T>(_ agent: String?, _ body: () -> T) -> T {
        let previous = actingAgent
        actingAgent = agent
        defer { actingAgent = previous }
        return body()
    }

    /// Makes `itemID` the tab `agent` works in. Windows showing the Agent space show it, except one
    /// on the page of another agent at work; the others only remember it for when the person opens the space.
    /// The page loads either way.
    func selectForAgent(_ itemID: UUID, as agent: String) {
        guard let space = agentSpaceID, tree.spaceID(of: itemID) == space else { return }
        agentTabs.pick(itemID, for: agent)
        asAgent(nil) {
            for other in regularWindows {
                if other.spaceID == space {
                    if let shown = other.selectedItemID, shown == itemID || isHeld(shown, against: agent) { continue }
                    select(itemID, in: other)
                } else {
                    other.selectedItemBySpace[space] = itemID
                    other.emptiedSpaces.remove(space)
                    mirror(other)
                }
            }
        }
        guard let session = ensureSession(for: itemID) else { return }
        session.loadWebViewIfNeeded()
        onAgentPage?(session)
    }

    /// Whether `shown` is where an agent other than `agent` is working.
    private func isHeld(_ shown: UUID, against agent: String) -> Bool {
        let owner = agentTabs.owner(of: shown)
        return owner != agent && workingAgents.contains(owner) && isAgentItem(shown)
    }

    /// Closes `agent`'s regular tabs and returns how many items went. For the shared agent that is
    /// every free tab and folder; a folder holding another agent's tab stays.
    @discardableResult
    public func closeAgentTabs(of agent: String) -> Int {
        guard let space = agentSpaceID else { return 0 }
        var closed = 0
        if agent == AgentTabs.shared {
            for root in children(of: .tabs(spaceID: space))
            where tree.subtree(of: root.id).allSatisfy({ agentTabs.owner(of: $0) == agent }) {
                remove(root.id)
                closed += 1
            }
        }
        let rest = agentOrder.filter { agentTabs.owner(of: $0) == agent && section(of: $0) == .tabs(spaceID: space) }
        close(rest)
        return closed + rest.count
    }

    /// Forgets `agent`; tabs it still holds become free.
    public func releaseAgent(_ agent: String) {
        agentTabs.release(agent)
        workingAgents.remove(agent)
    }
}

extension PageSession {
    /// A page in the Agent space, or a quiet reader page: it opens no window, sheet or panel and
    /// records no history.
    public var isAgentPage: Bool { isQuiet || controller?.isInAgentSpace(itemID) == true }
}
