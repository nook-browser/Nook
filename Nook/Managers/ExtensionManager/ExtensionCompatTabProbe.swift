// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatTabProbe.swift
//  Nook
//
//  Which of Nook's tabs an extension's tab id names: between `begin` and `end` the shim asks WebKit
//  about the tab, WebKit asks the app about it, and the app reports the tab's item id with `saw`.
//  The debugger and the tab groups share one. Foundation only, so the bridge's check compiles this
//  file as it is.
//

import Foundation

final class ExtensionCompatTabProbe {
    static let lifetime: TimeInterval = 2
    var now: () -> Date = Date.init

    private var open: [String: (contextID: String, started: Date, seen: Set<UUID>)] = [:]

    /// A token for one probe of this context. Probes past their lifetime go.
    func begin(for contextID: String) -> String {
        let now = now()
        open = open.filter { now.timeIntervalSince($0.value.started) < Self.lifetime }
        let token = UUID().uuidString
        open[token] = (contextID, now, [])
        return token
    }

    /// The one item seen while the probe was open. Nil for none or two, a stale token, or another context's token,
    /// which stays open for its own context.
    func end(_ token: String, for contextID: String) -> UUID? {
        guard let probe = open[token], probe.contextID == contextID else { return nil }
        open[token] = nil
        let fresh = now().timeIntervalSince(probe.started) < Self.lifetime
        // Two tabs seen is no answer: the extension asked about another tab meanwhile.
        return fresh && probe.seen.count == 1 ? probe.seen.first : nil
    }

    /// WebKit asked about this tab for the extension: the answer to its open probes.
    func saw(_ itemID: UUID, for contextID: String) {
        for (token, probe) in open where probe.contextID == contextID { open[token]?.seen.insert(itemID) }
    }

    /// The extension is gone: its probes go along.
    func forget(_ contextID: String) {
        open = open.filter { $0.value.contextID != contextID }
    }
}
