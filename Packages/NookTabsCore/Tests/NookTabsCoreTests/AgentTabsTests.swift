// Licensed under GPL-3.0. See LICENSE.
import Foundation
import Testing
@testable import NookTabsCore

struct AgentTabsTests {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    @Test func agentsKeepTheirOwnCurrentTab() {
        var tabs = AgentTabs()
        tabs.pick(a, for: "one")
        tabs.pick(b, for: "two")
        tabs.pick(c, for: "two")
        #expect(tabs.current(of: "one", in: [c, b, a]) == a)
        #expect(tabs.current(of: "two", in: [c, b, a]) == c)
        // A closed tab falls back to the one picked before it.
        #expect(tabs.current(of: "two", in: [b, a]) == b)
        #expect(tabs.current(of: "two", in: [a]) == nil)
    }

    @Test func ownTabsComeFirstAndOthersStayHidden() {
        var tabs = AgentTabs()
        tabs.pick(b, for: "one")
        tabs.pick(c, for: "two")
        #expect(tabs.visible(to: "one", in: [a, c, d, b]) == [b, a, d])
        #expect(tabs.visible(to: AgentTabs.shared, in: [a, c, d, b]) == [a, d])
    }

    @Test func sharedAgentStartsOnTheFirstFreeTabAndSessionsOnNone() {
        var tabs = AgentTabs()
        tabs.pick(a, for: "one")
        #expect(tabs.current(of: AgentTabs.shared, in: [a, b]) == b)
        #expect(tabs.current(of: "two", in: [a, b]) == nil)
        // Taking a free tab over hides it from the shared agent.
        tabs.pick(b, for: AgentTabs.shared)
        tabs.pick(b, for: "two")
        #expect(tabs.current(of: AgentTabs.shared, in: [a, b]) == nil)
    }

    @Test func releaseFreesOnlyThatAgentsTabs() {
        var tabs = AgentTabs()
        tabs.pick(a, for: "one")
        tabs.pick(b, for: "two")
        tabs.release("one")
        #expect(tabs.owner(of: a) == AgentTabs.shared)
        #expect(tabs.current(of: "one", in: [a, b]) == nil)
        #expect(tabs.current(of: "two", in: [a, b]) == b)
    }
}
