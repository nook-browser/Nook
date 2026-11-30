// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatSidePanel.swift
//  Nook
//
//  `chrome.sidePanel`: the options and the behaviour an extension sets, and which panels are open,
//  one per tab that has options of its own and one for the extension. The app docks each in its
//  browser window. Foundation and WebKit only.
//

import Foundation
import WebKit

@MainActor
final class ExtensionCompatSidePanel: ExtensionCompatAPI {
    let name = "sidePanel"
    let permission: String? = "sidePanel"

    /// A panel page the app shows: its document, how to bring it forward and how to close it.
    struct Panel {
        var documentId: String
        var focus: () -> Void
        var close: () -> Void
    }
    /// Shows one of the extension's pages as a panel: of `tab` when given, else of the extension. `closed` is for
    /// the panel ending without being asked: the page closed itself, or its tab or window closed.
    var present: ((_ url: URL, _ context: WKWebExtensionContext, _ tab: Int?, _ closed: @escaping () -> Void) -> Panel?)?
    /// The side of the window the app docks panels on, `"left"` or `"right"`.
    var side: () -> String = { "right" }

    struct Options: Equatable {
        var path: String?
        var enabled: Bool?
    }
    private struct State {
        var defaults = Options()
        var tabs: [Int: Options] = [:]
        /// By tab id; nil is the extension-wide panel.
        var open: [Int?: (url: URL, panel: Panel)] = [:]
    }
    private var states: [String: State] = [:]
    /// Extensions whose toolbar button opens the panel. An extension often sets this once, when it is installed.
    private let defaults: UserDefaults
    /// Kept per extension set: the same extension may be installed in several.
    private let behaviorKey: String
    static func behaviorKey(set: UUID?) -> String { "ExtensionSidePanelOpensOnAction" + (set.map { ".\($0.uuidString)" } ?? "") }

    /// `set` is nil for the default extension set.
    init(defaults: UserDefaults = .standard, set: UUID? = nil) {
        self.defaults = defaults
        behaviorKey = Self.behaviorKey(set: set)
    }

    // MARK: - Rules

    /// What applies to a tab: its own options over the extension's, over the manifest's. As in
    /// Chrome, a tab given options of its own has a panel unless those say otherwise.
    static func effective(tab: Options?, defaults: Options, manifest: [String: Any]) -> (path: String?, enabled: Bool) {
        let declared = (manifest["side_panel"] as? [String: Any])?["default_path"] as? String
        return (tab?.path ?? defaults.path ?? declared, tab.map { $0.enabled ?? true } ?? defaults.enabled ?? true)
    }

    /// A panel is a page of the extension itself.
    static func panelURL(_ path: String, base: URL) -> URL? {
        guard let url = URL(string: path, relativeTo: base.appendingPathComponent(""))?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host else { return nil }
        return url
    }

    // MARK: - A frame the app hosts for a panel (`ExtensionFrameHost`)

    /// Which of one window's panels, oldest first, it shows: the selected tab's own before one for the whole window; of
    /// those, the one opened or focused last (the larger `raised`).
    nonisolated static func shownPanel(_ panels: [(tab: UUID?, raised: Int)], selected: UUID?) -> Int? {
        func last(of tab: UUID?) -> Int? {
            panels.indices.filter { panels[$0].tab == tab }.max { panels[$0].raised < panels[$1].raised }
        }
        return selected.flatMap { last(of: $0) } ?? last(of: nil)
    }

    /// Which of one window's panels close when the window runs `windowSet` now: those for the whole window of another
    /// set, whose extension no longer sees the window. A tab's own goes with its tab.
    nonisolated static func strayPanels(_ panels: [(tab: UUID?, set: UUID)], windowSet: UUID) -> [Int] {
        panels.indices.filter { panels[$0].tab == nil && panels[$0].set != windowSet }
    }

    /// Which of one window's panels close because their tab runs another set now, given each panel's set and its tab's set
    /// as it is now (nil for a panel for the whole window, which `strayPanels` decides): the tab stayed where it was while
    /// its profile changed set, and the panel's extension no longer sees it. One whose tab kept its set stays, whatever
    /// space the window shows.
    nonisolated static func panelsOfTabsInAnotherSet(_ panels: [(set: UUID, tabSet: UUID?)]) -> [Int] {
        panels.indices.filter { index in panels[index].tabSet.map { $0 != panels[index].set } == true }
    }

    /// A hosted frame's box as the panel's page reports it (CSS pixels of its viewport), in points of the panel's view:
    /// nil unless the state is one of the three, every number is finite, no size is negative, nothing lies beyond
    /// `largest` points once scaled, and the box is at most four times as wide and as tall as the panel's view. The page is the extension's own, but a frame that is no rectangle must never reach
    /// AppKit: a NaN frame traps. A box partly outside the view keeps its size: the panel's container
    /// clips it, as a frame partly scrolled out is clipped, rather than the site reflowing in a smaller viewport.
    nonisolated static func hostedFrameBox(_ box: [String: Any], in bounds: CGRect, scale: CGFloat, flipped: Bool)
        -> (state: String, frame: CGRect)? {
        func number(_ key: String) -> CGFloat? {
            guard let value = box[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite
            else { return nil }
            return CGFloat(value.doubleValue)
        }
        guard let state = box["state"] as? String, ["shown", "hidden", "gone"].contains(state) else { return nil }
        if state == "gone" { return (state, .zero) }
        guard let x = number("x"), let y = number("y"), let width = number("width"), let height = number("height"),
              width >= 0, height >= 0, scale.isFinite, scale > 0, !bounds.isNull, !bounds.isInfinite else { return nil }
        var frame = CGRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale)
        guard [frame.minX, frame.minY, frame.width, frame.height].allSatisfy({ $0.isFinite && abs($0) <= largest }),
              // A view many times the panel's own size would cost gigapixels of backing store.
              frame.width <= 4 * bounds.width, frame.height <= 4 * bounds.height else { return nil }
        if !flipped { frame.origin.y = bounds.height - frame.maxY }
        return (state, frame)
    }
    /// Beyond this a box is absurd for any panel.
    nonisolated static let largest: CGFloat = 32_768

    /// The query of the frame host's wrapper page: the address and the frame's attributes, each a parameter. A `+` is
    /// encoded, since the page reads its query with `URLSearchParams`, which takes a bare `+` for a space. An attribute
    /// that is no string within the limit is left out, but a `sandbox` gives no query: left out, the frame would have none.
    nonisolated static func hostedFrameQuery(_ address: URL, attributes: [String: Any]) -> String? {
        func usable(_ key: String) -> String? { (attributes[key] as? String).flatMap { $0.utf16.count <= 4096 ? $0 : nil } }
        if attributes["sandbox"] != nil, usable("sandbox") == nil { return nil }
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "src", value: address.absoluteString)]
            + ["allow", "sandbox", "referrerpolicy", "name"].compactMap { key in usable(key).map { URLQueryItem(name: key, value: $0) } }
        return components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }

    /// Whether a message of `size` UTF-16 units for a hosted frame may wait for its wrapper page to be ready, behind
    /// `waiting` messages of `units` in all: at most 16 messages wait, and at most `limit` units together.
    nonisolated static func hostedFrameMayQueue(_ size: Int, behind waiting: Int, of units: Int, limit: Int) -> Bool {
        waiting < 16 && size <= limit - units
    }

    // MARK: - ExtensionCompatAPI

    func call(_ method: String, _ arguments: [Any], from context: WKWebExtensionContext,
              reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        let id = context.uniqueIdentifier
        let details = arguments.first as? [String: Any] ?? [:]
        let tabID = (details["tabId"] as? NSNumber)?.intValue
        switch method {
        case "setOptions":
            var state = states[id] ?? State()
            var options = tabID.flatMap { state.tabs[$0] } ?? (tabID == nil ? state.defaults : Options())
            if let path = details["path"] as? String { options.path = path }
            if let enabled = details["enabled"] as? Bool { options.enabled = enabled }
            if let tabID { state.tabs[tabID] = options } else { state.defaults = options }
            states[id] = state
            // Chrome closes a panel that is switched off.
            if options.enabled == false { close(id, tabID) }
            reply(.success(nil))
        case "getOptions":
            let state = states[id] ?? State()
            let now = Self.effective(tab: tabID.flatMap { state.tabs[$0] }, defaults: state.defaults, manifest: context.webExtension.manifest)
            var out: [String: Any] = ["enabled": now.enabled]
            out["path"] = now.path
            out["tabId"] = tabID
            reply(.success(out))
        case "setPanelBehavior":
            if let opens = details["openPanelOnActionClick"] as? Bool { setOpensOnActionClick(opens, for: id) }
            reply(.success(nil))
        case "getPanelBehavior":
            reply(.success(["openPanelOnActionClick": opensOnActionClick(context)]))
        case "open":
            open(context, tab: tabID).map { reply(.failure($0)) } ?? reply(.success(nil))
        case "close":
            close(id, Self.panelKey(tabID, in: states[id] ?? State()))
            reply(.success(nil))
        case "contexts":
            // For runtime.getContexts, which the shim answers from this.
            let open = states[id].map { Array($0.open.values) } ?? []
            reply(.success(open.map { ["url": $0.url.absoluteString, "documentId": $0.panel.documentId] }))
        case "getLayout":
            reply(.success(["side": side()]))
        default:
            reply(.failure(ExtensionCompatError("sidePanel.\(method) is not available")))
        }
    }

    func contextUnloaded(_ context: WKWebExtensionContext) {
        states.removeValue(forKey: context.uniqueIdentifier)?.open.values.forEach { $0.panel.close() }
    }

    // MARK: - The panel

    /// Whether a click on the toolbar button should open the panel. The app asks when the button has no popup.
    func opensOnActionClick(_ context: WKWebExtensionContext) -> Bool {
        ExtensionCompatBridge.declares("sidePanel", in: context)
            && (defaults.dictionary(forKey: behaviorKey)?[context.uniqueIdentifier] as? Bool) == true
    }

    private func setOpensOnActionClick(_ opens: Bool, for id: String) {
        var all = defaults.dictionary(forKey: behaviorKey) ?? [:]
        all[id] = opens ? true : nil
        defaults.set(all, forKey: behaviorKey)
    }

    /// The extension was removed: nothing of it is kept.
    func forget(_ id: String) { setOpensOnActionClick(false, for: id) }

    /// Which panel a call naming `tab` means: as in Chrome, a tab has one of its own only once it was given options
    /// of its own, and shows the extension's otherwise.
    private static func panelKey(_ tab: Int?, in state: State) -> Int? {
        tab.flatMap { state.tabs[$0] != nil ? $0 : nil }
    }

    /// Opens the panel that applies to `tab`, or brings it forward. Returns why not.
    @discardableResult
    func open(_ context: WKWebExtensionContext, tab: Int? = nil) -> ExtensionCompatError? {
        let id = context.uniqueIdentifier
        let state = states[id] ?? State()
        let key = Self.panelKey(tab, in: state)
        let now = Self.effective(tab: key.flatMap { state.tabs[$0] }, defaults: state.defaults, manifest: context.webExtension.manifest)
        guard now.enabled else { return ExtensionCompatError("The side panel is disabled.") }
        guard let path = now.path, let url = Self.panelURL(path, base: context.baseURL) else {
            return ExtensionCompatError("No side panel page is set.")
        }
        if let open = state.open[key], open.url == url {
            open.panel.focus()
            return nil
        }
        close(id, key)
        // Only this panel's end forgets it: one it replaced may still report its own.
        var documentId: String?
        guard let panel = present?(url, context, key, { [weak self] in
            guard let self, self.states[id]?.open[key]?.panel.documentId == documentId else { return }
            self.states[id]?.open[key] = nil
        }) else {
            return ExtensionCompatError("The side panel could not be opened.")
        }
        documentId = panel.documentId
        states[id, default: State()].open[key] = (url, panel)
        return nil
    }

    private func close(_ id: String, _ key: Int?) {
        guard let open = states[id]?.open.removeValue(forKey: key) else { return }
        open.panel.close()
    }
}
