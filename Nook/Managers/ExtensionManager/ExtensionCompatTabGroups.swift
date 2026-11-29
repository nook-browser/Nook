// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatTabGroups.swift
//  Nook
//
//  `chrome.tabGroups`: Nook draws no tab groups, so an extension that asks for them gets groups
//  kept here for it, in memory, with ids, titles, colours and members, and nothing is shown. Tab
//  and window ids are the extension's own numbers, which Nook only stores. Every context of the
//  extension sees the same groups, and they go when it unloads. The shim locates each grouped tab with
//  the probe the debugger uses, and the app is told its group as a mark on the tab's item. Foundation
//  and WebKit only, so the bridge's check compiles this file as it is.
//

import Foundation
import WebKit

@MainActor
final class ExtensionCompatTabGroups: ExtensionCompatAPI {
    let name = "tabGroups"
    let permission: String? = "tabGroups"

    /// Sends an event to one extension: through the bridge, except in the harness.
    var emit: (_ event: String, _ arguments: [Any], _ context: WKWebExtensionContext) -> Void
    private let probe: ExtensionCompatTabProbe

    /// A grouped tab as the app shows it: its group's title and colour, and `head`, the item of the group's
    /// earliest-joined member whose item is known, which may be the tab itself.
    struct Mark: Equatable { let title: String; let color: String; let head: UUID? }
    /// Every mark, after a call or an unload that changed any.
    var marksChanged: (([UUID: Mark]) -> Void)?
    /// The colour the app shows for every mark of a context, by its identifier, in place of its groups' own; nil keeps
    /// theirs. The extension still reads its groups' own colours. Asked whenever the marks are worked out.
    /// ponytail: a change of what it answers is not noticed until the marks are next worked out, at the next call or
    /// unload; have the app ask for the marks again if an answer ever changes at run time.
    var tint: ((_ contextID: String) -> String?)?

    init(bridge: ExtensionCompatBridge, probe: ExtensionCompatTabProbe) {
        self.probe = probe
        emit = { [weak bridge] event, arguments, context in bridge?.emit(event, arguments, to: context) }
    }

    /// One mark per item of a grouped tab whose item is known. When two contexts mark one item, the context whose
    /// identifier sorts first wins.
    func marks() -> [UUID: Mark] {
        var marks: [UUID: Mark] = [:]
        for (key, state) in states.sorted(by: { $0.key < $1.key }) {
            let tied = items[key] ?? [:]
            let tinted = tint?(key)
            let members = state.groupOf.compactMap { tab, id in tied[tab].map { (item: $0, id: id, order: state.joined[tab] ?? 0) } }
            var heads: [Int: UUID] = [:]
            for member in members.sorted(by: { $0.order < $1.order }) {
                let head = heads[member.id] ?? member.item
                heads[member.id] = head
                if marks[member.item] == nil, let group = state.groups[member.id] {
                    marks[member.item] = Mark(title: group.title, color: tinted ?? group.color, head: head)
                }
            }
        }
        return marks
    }

    /// Whether a group's title matches a query's pattern, as Chrome matches it: `*` any run of characters, none
    /// included, `?` exactly one, a backslash makes the next character plain (a lone one at the end is a plain
    /// backslash), anything else itself, case-sensitive, by Characters. On a mismatch it goes back to the last `*` only,
    /// so its time is at most the title's length times the pattern's.
    nonisolated static func title(_ title: String, matches pattern: String) -> Bool {
        enum Token: Equatable { case any, one, plain(Character) }
        var tokens: [Token] = [], escaped = false
        for character in pattern {
            if escaped {
                tokens.append(.plain(character))
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                tokens.append(character == "*" ? .any : character == "?" ? .one : .plain(character))
            }
        }
        if escaped { tokens.append(.plain("\\")) }
        let text = Array(title)
        var t = 0, p = 0, star: Int?, resume = 0
        while t < text.count {
            if p < tokens.count, tokens[p] == .any {
                (star, resume, p) = (p, t, p + 1)
            } else if p < tokens.count, tokens[p] == .one || tokens[p] == .plain(text[t]) {
                (t, p) = (t + 1, p + 1)
            } else if let star {
                // The last `*` takes one character more.
                resume += 1
                (t, p) = (resume, star + 1)
            } else {
                return false
            }
        }
        return tokens[p...].allSatisfy { $0 == .any }
    }

    private struct Group: Equatable {
        let id: Int
        var title = ""
        var color = "grey"
        var collapsed = false
        let windowId: Int
        var info: [String: Any] { ["id": id, "title": title, "color": color, "collapsed": collapsed, "windowId": windowId] }
    }
    /// One extension's groups, the group of each of its grouped tabs, and when each joined it. A group always has a member.
    private struct State {
        var groups: [Int: Group] = [:]
        var groupOf: [Int: Int] = [:]
        var joined: [Int: Int] = [:]
    }
    /// By context identifier.
    private var states: [String: State] = [:]
    // ponytail: a tab closed while no background hears tabs.onRemoved keeps its tie and its mark until the extension unloads.
    /// By context identifier, the item of each tab id a probe located. Apart from `states`: a tab keeps its item while
    /// it is in no group.
    private var items: [String: [Int: UUID]] = [:]
    /// Ids are never reused within a run, whichever extension made the group.
    private var lastID = 0
    /// Counts every join, so that a group's members have an order.
    private var joins = 0

    static let noGroup = -1

    // MARK: - ExtensionCompatAPI

    func call(_ method: String, _ arguments: [Any], from context: WKWebExtensionContext,
              reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        let key = context.uniqueIdentifier
        let marked = marks()
        defer { tell(since: marked) }
        var state = states[key] ?? State()
        var events: [(String, [Any])] = []
        /// The group `value` names, or nil after answering with Chrome's refusal.
        func existing(_ value: Any?) -> Group? {
            if let id = value as? Int, let group = state.groups[id] { return group }
            reply(.failure(ExtensionCompatError("No group with id: \(value.map { "\($0)" } ?? "undefined").")))
            return nil
        }
        let result: Any?
        switch method {
        case "group":
            let options = arguments.first as? [String: Any] ?? [:]
            let tabs = (options["tabIds"] as? [Any] ?? []).compactMap { $0 as? Int }
            guard !tabs.isEmpty else { return reply(.failure(ExtensionCompatError("At least one tab id is required."))) }
            let id: Int
            if let asked = options["groupId"] {
                guard let group = existing(asked) else { return }
                id = group.id
            } else {
                lastID += 1
                id = lastID
                // -1 is chrome.windows.WINDOW_ID_NONE: the shim names the window, and only a group of no tab has none.
                let group = Group(id: id, windowId: options["windowId"] as? Int ?? -1)
                state.groups[id] = group
                events.append(("tabGroups.onCreated", [group.info]))
            }
            move(tabs, to: id, in: &state, events: &events)
            result = id
        case "ungroup":
            move((arguments.first as? [Any] ?? []).compactMap { $0 as? Int }, to: nil, in: &state, events: &events)
            result = nil
        case "get":
            guard let group = existing(arguments.first) else { return }
            result = group.info
        case "query":
            // Every key given must match, as in Chrome: the title as a pattern (`*` any run, `?` one character, a
            // backslash before a plain one), the others as they are. A null key is no key.
            let asked = arguments.first as? [String: Any] ?? [:]
            let wanted = ["windowId", "title", "color", "collapsed"].compactMap { key in
                asked[key].flatMap { $0 is NSNull ? nil : (key, $0) }
            }
            result = state.groups.values.sorted { $0.id < $1.id }.map(\.info).filter { info in
                wanted.allSatisfy { key, value in
                    guard key == "title" else { return (info[key] as? NSObject)?.isEqual(value) == true }
                    guard let pattern = value as? String, let title = info[key] as? String else { return false }
                    return Self.title(title, matches: pattern)
                }
            }
        case "update":
            guard var group = existing(arguments.first) else { return }
            let before = group
            let changes = arguments.dropFirst().first as? [String: Any] ?? [:]
            if let title = changes["title"] as? String { group.title = title }
            if let color = changes["color"] as? String { group.color = color }
            if let collapsed = changes["collapsed"] as? Bool { group.collapsed = collapsed }
            if group != before {
                state.groups[group.id] = group
                events.append(("tabGroups.onUpdated", [group.info]))
            }
            result = group.info
        case "move":
            // Nothing is drawn, so nothing moves; the extension is told it did.
            guard let group = existing(arguments.first) else { return }
            events.append(("tabGroups.onMoved", [group.info]))
            result = group.info
        case "groupsOf":
            result = (arguments.first as? [Any] ?? []).map { ($0 as? Int).flatMap { state.groupOf[$0] } ?? Self.noGroup }
        case "memberships":
            // A context's copy of every grouped tab, which memberChanged then keeps. JSON keys are strings.
            result = Dictionary(uniqueKeysWithValues: state.groupOf.map { (String($0.key), $0.value) })
        case "members":
            let id = arguments.first as? Int
            result = state.groupOf.filter { $0.value == id }.map(\.key).sorted()
        case "beginProbe":
            result = probe.begin(for: key)
        case "endProbe":
            // The extension learns only whether its tab was found; the item stays here. With no tab id the probe only ends.
            let item = (arguments.first as? String).flatMap { probe.end($0, for: key) }
            let tab = arguments.dropFirst().first as? Int
            if let item, let tab { items[key, default: [:]][tab] = item }
            result = item != nil && tab != nil
        case "tabClosed":
            // A closed tab is no update to tell of; only a group it leaves empty is.
            let tab = arguments.first as? Int
            if let tab {
                items[key]?[tab] = nil
                state.joined[tab] = nil
            }
            if let tab, let old = state.groupOf.removeValue(forKey: tab) {
                dropIfEmpty(old, in: &state, events: &events)
            }
            result = nil
        default:
            return reply(.failure(ExtensionCompatError("tabGroups.\(method) is not available")))
        }
        states[key] = state.groups.isEmpty ? nil : state
        events.forEach { emit($0.0, $0.1, context) }
        reply(.success(result))
    }

    /// The extension is gone, and there is no one left to tell.
    func contextUnloaded(_ context: WKWebExtensionContext) {
        let marked = marks()
        states[context.uniqueIdentifier] = nil
        items[context.uniqueIdentifier] = nil
        tell(since: marked)
    }

    /// The app hears of the marks when they changed, and only then.
    private func tell(since before: [UUID: Mark]) {
        let now = marks()
        if now != before { marksChanged?(now) }
    }

    // MARK: - Members

    /// Puts each tab in `group`, or in none. Tells of every tab whose group changed, and removes a group left empty.
    private func move(_ tabs: [Int], to group: Int?, in state: inout State, events: inout [(String, [Any])]) {
        var left: [Int] = []
        for tab in tabs where state.groupOf[tab] != group {
            if let old = state.groupOf[tab] { left.append(old) }
            state.groupOf[tab] = group
            joins += 1
            state.joined[tab] = group == nil ? nil : joins
            events.append(("tabGroups.memberChanged", [tab, group ?? Self.noGroup]))
        }
        left.forEach { dropIfEmpty($0, in: &state, events: &events) }
    }

    private func dropIfEmpty(_ id: Int, in state: inout State, events: inout [(String, [Any])]) {
        guard !state.groupOf.values.contains(id), let group = state.groups.removeValue(forKey: id) else { return }
        events.append(("tabGroups.onRemoved", [group.info]))
    }
}
