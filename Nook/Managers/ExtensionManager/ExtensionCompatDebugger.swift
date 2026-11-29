// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatDebugger.swift
//  Nook
//
//  `chrome.debugger`: an extension attaches to a tab and drives it with Chrome DevTools Protocol
//  commands, which DebuggerProtocol runs on the tab's web view. The shim names a tab by a handle,
//  the tab's item id, learned from a probe: between `beginProbe` and `endProbe` it asks
//  `chrome.tabs.getZoom` about the tab, and the app reports which tab WebKit asked about. One
//  client at a time may attach to a tab. Foundation and WebKit only, so the bridge's check
//  compiles this file as it is.
//

import Foundation
import WebKit

/// A tab as one extension may drive it. The app supplies it for each command; nothing keeps it.
struct DebuggerPage {
    let webView: WKWebView
    /// Selects the tab in its window.
    let bringToFront: () -> Void
    /// Readies the page for an `Input.*` command: keys type only into the first responder of their window.
    let prepareInput: () -> Void
}

@MainActor
final class ExtensionCompatDebugger: ExtensionCompatAPI {
    let name = "debugger"
    let permission: String? = "debugger"

    /// The tab with this item id as this extension may drive it; nil when there is none or it may not. The one
    /// place access is decided: called for every command but `Page.handleJavaScriptDialog`, which answers the dialog the
    /// session holds, and for every event of an enabled domain and every dialog, so it must stay O(1).
    var page: (UUID, WKWebExtensionContext) -> DebuggerPage? = { _, _ in nil }
    /// On while a client is attached to the tab: the app keeps its page loaded where input reaches it.
    var setDriven: (UUID, Bool) -> Void = { _, _ in }
    /// Sends an event to one extension: through the bridge, except in the harness.
    var emit: (_ event: String, _ arguments: [Any], _ context: WKWebExtensionContext) -> Void
    var now: () -> Date = Date.init

    init(bridge: ExtensionCompatBridge) {
        emit = { [weak bridge] event, arguments, context in bridge?.emit(event, arguments, to: context) }
    }

    /// The protocol versions Chrome attaches with.
    static let versions: Set = ["1.0", "1.1", "1.2", "1.3"]
    /// Commands that run one after another in a session, in the order they arrived.
    static let inputMethods: Set = ["Input.dispatchKeyEvent", "Input.dispatchMouseEvent", "Input.insertText"]
    static let probeLifetime: TimeInterval = 2

    @MainActor private final class Session {
        let contextID: String
        weak var context: WKWebExtensionContext?
        /// Domains whose events the client asked for with `<Domain>.enable`.
        var domains: Set<String> = []
        /// Commands not answered yet, by number, each with the timer of its timeout.
        var pending: [Int: (reply: (Result<Any?, ExtensionCompatError>) -> Void, timer: Task<Void, Never>?)] = [:]
        /// The page's JavaScript dialog, waiting for the client's `Page.handleJavaScriptDialog`.
        var pendingDialog: ((Bool, String?) -> Void)?
        /// The last input command to arrive: the next command starts once it has answered.
        var lastInput: Task<Void, Never>?
        init(_ context: WKWebExtensionContext) {
            contextID = context.uniqueIdentifier
            self.context = context
        }

        /// Answers a command and stops its timer. Nothing when another answer came first.
        func answer(_ number: Int, _ result: Result<Any?, ExtensionCompatError>) {
            guard let command = pending.removeValue(forKey: number) else { return }
            command.timer?.cancel()
            command.reply(result)
        }
    }
    /// By item id: one client per tab, whichever extension holds it.
    private var sessions: [UUID: Session] = [:]
    private var commands = 0
    private var probes: [String: (contextID: String, started: Date, seen: Set<UUID>)] = [:]

    // MARK: - Rules

    /// A CDP error as Chrome puts it in `runtime.lastError.message`.
    static func failure(_ error: DebuggerProtocolError) -> ExtensionCompatError {
        let json = try? JSONSerialization.data(withJSONObject: ["code": error.code, "message": error.message],
                                               options: [.sortedKeys, .withoutEscapingSlashes])
        return ExtensionCompatError(json.map { String(decoding: $0, as: UTF8.self) } ?? error.message)
    }

    /// Chrome's answer to an evaluation its timeout terminated.
    static let terminated: [String: Any] = {
        let error: [String: Any] = ["type": "object", "subtype": "error", "description": "Execution was terminated"]
        return ["result": error, "exceptionDetails": ["text": "Uncaught", "exception": error]]
    }()

    /// A client drives a web page it has host access to, or a blank page no other page opened, a fragment set in it
    /// or not. A blank document, and a view's initial empty one (`committed` nil), takes the origin of the page that
    /// opened it.
    static func mayDrive(_ committed: URL?, hasOpener: Bool, hasAccess: (URL) -> Bool) -> Bool {
        let unfragmented = committed?.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
        guard let committed, unfragmented != "about:blank" else { return !hasOpener }
        let scheme = committed.scheme?.lowercased()
        return (scheme == "http" || scheme == "https") && hasAccess(committed)
    }

    /// In the key window a driven page takes first responder only from the window, from nobody or from
    /// itself; any other responder keeps it unless `mayTake` allows it. A window that is not key gives it.
    static func pageMayTakeFirstResponder(_ page: WKWebView, from responder: NSResponder?, of window: NSWindow, isKey: Bool,
                                          mayTake: (NSResponder, WKWebView) -> Bool) -> Bool {
        guard isKey, let responder, responder !== window, responder !== page else { return true }
        return mayTake(responder, page)
    }

    /// A console line of the page as Chrome reports it: `Runtime.consoleAPICalled`, or `Runtime.exceptionThrown` for
    /// an uncaught error or rejection, whose `location` is `file:line`, the line counted from 1. Nil for what Chrome
    /// reports elsewhere (a resource that failed to load) or never (Nook's own lines).
    static func consoleEvent(level: String, message: String, location: String?, date: Date) -> (method: String, params: [String: Any])? {
        let timestamp = date.timeIntervalSince1970 * 1000
        switch level {
        case "log", "info", "warn", "error", "debug":
            return ("Runtime.consoleAPICalled", ["type": level == "warn" ? "warning" : level, "args": [DebuggerProtocol.remoteObject(message)],
                                                 "executionContextId": 1, "timestamp": timestamp])
        case "uncaught", "unhandledRejection":
            let at = location ?? ""
            let colon = at.lastIndex(of: ":")
            let error: [String: Any] = ["type": "object", "subtype": "error", "description": message]
            return ("Runtime.exceptionThrown", ["timestamp": timestamp, "exceptionDetails": [
                "text": level == "uncaught" ? "Uncaught" : "Uncaught (in promise)", "url": colon.map { String(at[..<$0]) } ?? at,
                "lineNumber": colon.flatMap { Int(at[at.index(after: $0)...]) }.map { $0 - 1 } ?? 0, "columnNumber": 0,
                "exception": error]])
        default:
            return nil
        }
    }

    /// A request of the page as Chrome reports it: `Network.requestWillBeSent` when it `started`, then
    /// `Network.responseReceived` once its `state` is "done", or `Network.loadingFailed` once "failed".
    /// `timestamp` is in monotonic seconds, as CDP's network events count.
    static func requestEvents(id: String, kind: String, method: String, url: String, started: Bool, state: String,
                              status: Int?, contentType: String?, error: String?, timestamp: Double) -> [(method: String, params: [String: Any])] {
        let type = ["fetch": "Fetch", "xhr": "XHR", "script": "Script", "img": "Image", "link": "Stylesheet", "css": "Stylesheet"][kind] ?? "Other"
        var events: [(method: String, params: [String: Any])] = []
        if started {
            events.append(("Network.requestWillBeSent", ["requestId": id, "request": ["url": url, "method": method],
                                                         "timestamp": timestamp, "type": type]))
        }
        if state == "done" {
            let mimeType = contentType?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            events.append(("Network.responseReceived", ["requestId": id, "type": type, "timestamp": timestamp,
                                                        "response": ["url": url, "status": status ?? 0, "mimeType": mimeType]]))
        } else if state == "failed" {
            events.append(("Network.loadingFailed", ["requestId": id, "errorText": error ?? "", "timestamp": timestamp]))
        }
        return events
    }

    // MARK: - ExtensionCompatAPI

    func call(_ method: String, _ arguments: [Any], from context: WKWebExtensionContext,
              reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        let id = context.uniqueIdentifier
        let itemID = (arguments.first as? String).flatMap(UUID.init(uuidString:))
        // Where Chrome's message names the tab, the shim words it: only it knows the tab id.
        func fail(_ message: String) { reply(.failure(ExtensionCompatError(message))) }
        switch method {
        case "beginProbe":
            let now = now()
            probes = probes.filter { now.timeIntervalSince($0.value.started) < Self.probeLifetime }
            let token = UUID().uuidString
            probes[token] = (id, now, [])
            reply(.success(token))
        case "endProbe":
            guard let token = arguments.first as? String, let probe = probes[token], probe.contextID == id else {
                return reply(.success(nil))
            }
            probes[token] = nil
            let fresh = now().timeIntervalSince(probe.started) < Self.probeLifetime
            // Two tabs seen is no answer: the extension asked about another tab meanwhile.
            reply(.success(fresh && probe.seen.count == 1 ? probe.seen.first?.uuidString : nil))
        case "attach":
            let version = arguments.dropFirst().first as? String ?? ""
            // Chrome's order: the tab first, so an extension refused it does not learn whether another is attached.
            guard let itemID, page(itemID, context) != nil else { return fail("noTab") }
            guard Self.versions.contains(version) else { return fail("Requested protocol version is not supported: \(version).") }
            guard sessions[itemID] == nil else { return fail("alreadyAttached") }
            sessions[itemID] = Session(context)
            setDriven(itemID, true)
            reply(.success(nil))
        case "detach":
            guard let itemID, sessions[itemID]?.contextID == id else { return fail("notAttached") }
            end(itemID, reason: nil)
            reply(.success(nil))
        case "sendCommand":
            guard let itemID, let session = sessions[itemID], session.contextID == id else { return fail("notAttached") }
            send(arguments.dropFirst().first as? String ?? "", arguments.dropFirst(2).first as? [String: Any] ?? [:],
                 to: session, of: itemID, from: context, reply: reply)
        case "attached":
            // The caller's own sessions, for `getTargets` after a worker restart. Another extension's are not its business.
            reply(.success(sessions.filter { $0.value.contextID == id }.map(\.key.uuidString).sorted()))
        default:
            fail("debugger.\(method) is not available")
        }
    }

    /// The extension is gone, and there is no one left to tell.
    func contextUnloaded(_ context: WKWebExtensionContext) {
        let id = context.uniqueIdentifier
        probes = probes.filter { $0.value.contextID != id }
        for (itemID, session) in sessions where session.contextID == id { end(itemID, reason: nil) }
    }

    // MARK: - App

    /// WebKit asked about this tab for the extension: the answer to its open probes.
    func sawTab(_ itemID: UUID, in context: WKWebExtensionContext) {
        let id = context.uniqueIdentifier
        for (token, probe) in probes where probe.contextID == id { probes[token]?.seen.insert(itemID) }
    }

    func tabClosed(_ itemID: UUID) { end(itemID, reason: "target_closed") }

    func isAttached(_ itemID: UUID) -> Bool { sessions[itemID] != nil }

    /// The tab's main frame committed a document. The client hears of it or, when the app no longer lets it see the
    /// page, the session ends at once, before a command still running there can answer from the new document.
    func documentCommitted(_ itemID: UUID, frame: [String: Any]) {
        guard let session = sessions[itemID] else { return }
        guard let context = session.context, page(itemID, context) != nil else { return end(itemID, reason: "target_closed") }
        event("Page.frameNavigated", ["frame": frame, "type": "Navigation"], in: session, of: itemID)
    }

    /// An event of the page, for the client that enabled its domain. Dropped while the app refuses it the page;
    /// the session stays.
    func pageEvent(_ itemID: UUID, method: String, params: [String: Any]) {
        guard let session = sessions[itemID], session.domains.contains(String(method.prefix { $0 != "." })),
              let context = session.context, page(itemID, context) != nil else { return }
        event(method, params, in: session, of: itemID)
    }

    /// The tab's main frame started a navigation to `url`. Chrome names the destination to every attached client and
    /// detaches one that may not drive it once the document commits. Here only a client that `mayDrive` the address hears
    /// of it, since the address, query included, belongs to a page it may not read; another hears nothing before the
    /// commit ends its session, as Chrome ends it.
    func navigationStarted(_ itemID: UUID, to url: URL?, loaderId: String, mayDrive: (URL?, WKWebExtensionContext) -> Bool) {
        guard let session = sessions[itemID], session.domains.contains("Page"), let context = session.context,
              mayDrive(url, context) else { return }
        pageEvent(itemID, method: "Page.frameStartedNavigating",
                  params: ["frameId": "main", "url": url?.absoluteString ?? "", "loaderId": loaderId, "navigationType": "differentDocument"])
    }

    /// A JavaScript dialog of the page. True when the client takes it: it enabled `Page`, the app lets it see the
    /// page, it is told, and `respond` waits for its `Page.handleJavaScriptDialog`, or for the session to end.
    /// False leaves the dialog to the browser, and `respond` untouched.
    func interceptDialog(_ itemID: UUID, type: String, message: String, defaultPrompt: String?, url: String,
                         respond: @escaping (Bool, String?) -> Void) -> Bool {
        guard let session = sessions[itemID], session.domains.contains("Page"), let context = session.context,
              page(itemID, context) != nil else { return false }
        // One left waiting would never be answered, and its page would hang.
        session.pendingDialog?(false, nil)
        session.pendingDialog = respond
        event("Page.javascriptDialogOpening", ["url": url, "message": message, "type": type,
                                               "hasBrowserHandler": true, "defaultPrompt": defaultPrompt ?? ""],
              in: session, of: itemID)
        return true
    }

    // MARK: - Sessions

    private func send(_ method: String, _ params: [String: Any], to session: Session, of itemID: UUID,
                      from context: WKWebExtensionContext, reply: @escaping (Result<Any?, ExtensionCompatError>) -> Void) {
        func fail(_ code: Int, _ message: String) { reply(.failure(Self.failure(DebuggerProtocolError(code: code, message: message)))) }
        if method == "Page.handleJavaScriptDialog" {
            // Needs no page: it answers the dialog the session holds.
            guard let accept = params["accept"] as? Bool else { return fail(-32602, "Invalid parameters") }
            guard let respond = session.pendingDialog else { return fail(-32602, "No dialog is showing") }
            session.pendingDialog = nil
            let text = params["promptText"] as? String
            respond(accept, text)
            event("Page.javascriptDialogClosed", ["result": accept, "userInput": text ?? ""], in: session, of: itemID)
            return reply(.success([String: Any]()))
        }
        commands += 1
        let number = commands
        session.pending[number] = (reply, nil)
        // The extension's `type` sends every key without awaiting the one before, and Chrome keeps them in order: input
        // runs one after another, and any other command waits for the input that arrived before it, and for nothing else.
        let before = session.lastInput
        let task = Task {
            await before?.value
            // Answered meanwhile: the session ended, and nothing of it runs any more.
            guard session.pending[number] != nil else { return }
            await run(method, params, number, in: session, of: itemID, from: context)
        }
        if Self.inputMethods.contains(method) { session.lastInput = task }
    }

    /// Runs one command of the session once its turn has come, and answers it.
    private func run(_ method: String, _ params: [String: Any], _ number: Int, in session: Session, of itemID: UUID,
                     from context: WKWebExtensionContext) async {
        func fail(_ code: Int, _ message: String) {
            session.answer(number, .failure(Self.failure(DebuggerProtocolError(code: code, message: message))))
        }
        // Asked for each command: the app may have reloaded the tab into a new view, or no longer let this extension in.
        guard let page = page(itemID, context) else { return fail(-32000, "Target closed") }
        if method == "Page.bringToFront" {
            page.bringToFront()
            return session.answer(number, .success([String: Any]()))
        }
        // The page cannot take input while its dialog waits for the client: the command answers at once. A press or text
        // goes nowhere, since WebKit would deliver it once the dialog closes, a right press then opening a menu nothing
        // guards. A release still goes, unawaited: the page may have opened the dialog from the press it ends.
        if Self.inputMethods.contains(method), session.pendingDialog != nil {
            let type = params["type"] as? String
            if type == "keyUp" || type == "mouseReleased" { _ = try? await DebuggerProtocol.run(method, params, in: page.webView, waits: false) }
            return session.answer(number, .success([String: Any]()))
        }
        if method.hasPrefix("Input.") { page.prepareInput() }
        // WebKit cannot stop a script, so the timeout answers in its place, as Chrome does on terminating it.
        if method == "Runtime.evaluate", let timeout = (params["timeout"] as? NSNumber)?.doubleValue, timeout.isFinite {
            session.pending[number]?.timer = Task {
                // Clamped: a Duration that large would trap.
                do { try await Task.sleep(for: .milliseconds(min(max(timeout, 0), 1e9))) } catch { return }
                session.answer(number, .success(Self.terminated))
            }
        }
        let domain = String(method.prefix { $0 != "." })
        do {
            let result = try await DebuggerProtocol.run(method, params, in: page.webView)
            if method == domain + ".enable" { session.domains.insert(domain) }
            if method == domain + ".disable" { session.domains.remove(domain) }
            session.answer(number, .success(result))
        } catch {
            // `run` throws nothing else; the fallback keeps this task from throwing, so every command is answered.
            let error = error as? DebuggerProtocolError ?? DebuggerProtocolError(code: -32000, message: error.localizedDescription)
            session.answer(number, .failure(Self.failure(error)))
        }
    }

    private func event(_ method: String, _ params: [String: Any], in session: Session, of itemID: UUID) {
        guard session.domains.contains(String(method.prefix { $0 != "." })), let context = session.context else { return }
        emit("debugger.onEvent", [itemID.uuidString, method, params], context)
    }

    /// Ends the session on a tab: its commands fail, its dialog is dismissed and the app lets the page go.
    /// `reason` goes to the client as `onDetach`; nil when it detached itself or is gone.
    private func end(_ itemID: UUID, reason: String?) {
        guard let session = sessions.removeValue(forKey: itemID) else { return }
        session.pending.keys.forEach { session.answer($0, .failure(ExtensionCompatError("Detached while handling command."))) }
        session.pendingDialog?(false, nil)
        session.pendingDialog = nil
        setDriven(itemID, false)
        if let reason, let context = session.context { emit("debugger.onDetach", [itemID.uuidString, reason], context) }
    }
}
