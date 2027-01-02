// Licensed under GPL-3.0. See LICENSE.
//
//  AgentTabs.swift
//  NookTabsCore
//
//  Which DevMCP agent works in which Agent space tab, so several can browse at once. An agent is
//  an MCP session; calls without one share `shared`. A tab no session holds is free: the shared
//  agent works in those, and a session may take one over. In memory only.
//

import Foundation

public struct AgentTabs {
    /// The agent of calls that name no session.
    public static let shared = ""
    private static let pickLimit = 16

    private var owners: [UUID: String] = [:]
    /// Each agent's tabs, latest pick last, so a closed popup falls back to the tab under it.
    private var picks: [String: [UUID]] = [:]

    public init() {}

    /// The agent holding `tab`; the shared one when no session does.
    public func owner(of tab: UUID) -> String { owners[tab] ?? Self.shared }

    /// The tabs `agent` may list and act on, out of the space's tabs in `order`: its own first,
    /// so another agent's new tab never shifts their positions, then the free ones.
    public func visible(to agent: String, in order: [UUID]) -> [UUID] {
        let free = order.filter { owners[$0] == nil }
        return agent == Self.shared ? free : order.filter { owners[$0] == agent } + free
    }

    /// The tab `agent` works in: its latest pick still open to it, else its first tab. A session
    /// never falls back to a free tab, which another agent may be using.
    public func current(of agent: String, in order: [UUID]) -> UUID? {
        let visible = visible(to: agent, in: order)
        return picks[agent]?.last(where: visible.contains) ?? visible.first { owner(of: $0) == agent }
    }

    public mutating func claim(_ tab: UUID, for agent: String) {
        owners[tab] = agent == Self.shared ? nil : agent
    }

    /// Makes `tab` the one `agent` works in, and its own.
    public mutating func pick(_ tab: UUID, for agent: String) {
        claim(tab, for: agent)
        var recent = picks[agent] ?? []
        recent.removeAll { $0 == tab }
        picks[agent] = (recent + [tab]).suffix(Self.pickLimit)
    }

    /// Forgets `agent`; tabs it still holds become free.
    public mutating func release(_ agent: String) {
        owners = owners.filter { $0.value != agent }
        picks[agent] = nil
    }
}
