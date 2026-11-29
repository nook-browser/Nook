// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatBridgeCheck.swift
//  Nook
//
//  The rules of the extension bridge that need no running extension. Compiles the shipped sources:
//
//    swiftc Nook/Managers/ExtensionManager/ExtensionCompat[A-Z]*.swift \
//           Nook/Managers/ExtensionManager/DebuggerProtocol.swift \
//           scripts/tests/ExtensionCompatBridgeCheck.swift \
//           -o /tmp/extension-bridge-check && /tmp/extension-bridge-check
//

import Foundation
import Network
import WebKit

@main
struct ExtensionCompatBridgeCheck {
    @MainActor
    static func main() {
        // First: after the extension checks below, blocks sent to the main queue no longer run while this program spins.
        keyboardGate()
        wake()
        loadKind()
        webNavigation()
        idle()
        notifications()
        management()
        identity()
        silentFlow()
        silentFlowReachesRedirect()
        offscreenTimersRun()
        sidePanel()
        sidePanelPerTab()
        sidePanelContextsListsOpenPanels()
        sidePanelCloseOneTab()
        sidePanelDisabledTabCloses()
        sidePanelClosedByPageForgetsIt()
        sidePanelLayoutSide()
        sidePanelShownInAWindow()
        sidePanelWindowLeavesItsSet()
        sidePanelTabChangedSetInPlace()
        consent()
        debuggerSessions()
        debuggerAccess()
        debuggerFocus()
        debuggerCaptureEvents()
        debuggerCommandOrder()
        tabGroups()
        socketEchoesTextAndBinary()
        socketCarriesCloseCodes()
        socketSendsOriginAndProtocol()
        socketPortGoneClosesConnection()
        socketRefusedConnection()
        socketRefusesRedirect()
        socketLargeMessage()
        socketTooLargeAndSessionGone()
        socketLateCallbackOfAnEndedSession()
        socketLimit()
        downloadWritesUniqueFile()
        filenameCannotEscapeFolder()
        searchById()
        onChangedCompletes()
        downloadRefusesOtherURLs()
        downloadNeedsPermission()
        blobReadWhereItWasMade()
        largeDownload()
        dataURLDecodedByNook()
        siteCookieHostsFromManifest()
        siteCookiesMirror()
        siteCookiesNeverFromPrivate()
        siteCookiesHeldWhileAPanelIsOpen()
        siteCookiesFollowedOnlyWhileHeld()
        siteCookiesCurrentBeforeAPanelLoads()
        siteCookiesTellWhetherHeldOnAStore()
        siteCookiesHoldCutsAWaitingPass()
        siteCookiesStartCleanOnAMove()
        siteCookiesHoldDuringARunningPass()
        siteCookiesPrivateHoldStartsEmpty()
        siteCookiesHoldReleasedBeforeItsPass()
        siteCookiesPrivateHoldDuringARunningPass()
        siteCookiesForgottenWithoutAMirror()
        siteCookiesWaitIsBounded()
        siteCookiesForgettingLeavesAnotherExtensionsCopy()
        siteCookiesRecopyDuringARunningPass()
        siteCookiesCopiesCarryNoSameSite()
        siteCookiesSetInTheCopyLoseSameSite()
        siteCookiesCopySentAgainWithSameSiteIsStillACopy()
        siteCookiesCopyNotWatchedOnceReleased()
        siteCookiesStoppedWatchesNothing()
        siteCookiesTwoMirrorsShareTheCopy()
        siteCookiesWithoutSameSiteCopiedAsTheyAre()
        siteCookiesSetInTheCopyRewrittenAtOnce()
        hostedFrameBoxRefusesWhatIsNoRectangle()
        hostedFrameQueryEncodesPlus()
        hostedFrameQueueIsBounded()
        hostedFrameOriginIsOneOfTheSites()
        print("ExtensionCompatBridgeCheck passed")
    }

    /// The consent sheet names a permission WebKit does not know when the manifest asks for it and Nook answers it.
    @MainActor
    static func consent() {
        typealias B = ExtensionCompatBridge
        let bridge = B()
        [ExtensionCompatIdentity(), ExtensionCompatOffscreen(), ExtensionCompatSidePanel()].forEach(bridge.register)
        precondition(bridge.gatedPermissions == ["identity", "offscreen", "sidePanel"])

        let loaded = testExtension([
            "manifest_version": 3, "name": "Consent", "version": "1.0", "background": ["service_worker": "sw.js"],
            "permissions": ["storage", "management", "identity", "nativeMessaging", "notARealPermission"],
            "optional_permissions": ["idle"]])

        // Nook's own channel stays hidden. A name nothing answers stays out, and so does an optional one.
        let bridged: Set = ["offscreen", "idle", "notifications", "management", "identity", "sidePanel", "webNavigation"]
        let shown = B.consentPermissions(of: loaded, hiding: ["nativeMessaging"], bridged: bridged)
        precondition(shown == ["storage", "management", "identity"], "\(shown.sorted())")
    }

    /// An extension package with this manifest and an empty service worker, loaded by WebKit.
    @MainActor
    static func testExtension(_ manifest: [String: Any]) -> WKWebExtension {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-bridge-check-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try! JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        try! Data().write(to: folder.appendingPathComponent("sw.js"))
        var loaded: WKWebExtension?
        Task { @MainActor in loaded = try? await WKWebExtension(resourceBaseURL: folder) }
        spin(10) { loaded != nil }
        guard let loaded else { preconditionFailure("the test extension did not load") }
        return loaded
    }

    @MainActor
    static func spin(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date() + seconds
        while !done() && Date() < end { RunLoop.main.run(until: Date() + 0.02) }
    }

    /// An event for a background that listens wakes it unless the event just reached the background's own port.
    @MainActor
    static func wake() {
        typealias B = ExtensionCompatBridge
        // A popup that listens is no stand-in for the sleeping worker.
        precondition(B.mustWake(backgroundListens: true, reachedBackground: false))
        precondition(!B.mustWake(backgroundListens: true, reachedBackground: true))
        // An event only a page asked for wakes nothing.
        precondition(!B.mustWake(backgroundListens: false, reachedBackground: false))
    }

    /// What a load was, which the shim asks before it hands the extension a `runtime.onInstalled` with reason "install":
    /// WebKit gives that reason to every load after its controller's first five seconds, an enable among them.
    @MainActor
    static func loadKind() {
        typealias B = ExtensionCompatBridge
        let bridge = B()
        let context = WKWebExtensionContext(for: testExtension(["manifest_version": 3, "name": "Load", "version": "1.0"]))
        context.uniqueIdentifier = "load-kind"
        func ask() -> Any? {
            var answer: Any?
            bridge.handle(["api": "nook", "method": "load"], from: context) { reply, _ in answer = (reply as? [String: Any])?["result"] }
            return answer
        }
        // Nook never described this load: no answer, and the shim hands the event on as WebKit gave it.
        precondition(ask() is NSNull)
        for (load, kind) in [(B.Load.install, "install"), (.launch, "launch"), (.enable, "enable")] {
            bridge.contextLoaded(context, ownsChannel: true, nativeMessagingGranted: false, load: load)
            let answer = ask() as? [String: Any]
            precondition(answer?["kind"] as? String == kind && answer?["previousVersion"] == nil, kind)
        }
        // An update names the version that ran before: the shim reports a reinstall of the same version as an update from it.
        bridge.contextLoaded(context, ownsChannel: true, nativeMessagingGranted: false, load: .update(from: "0.9"))
        let update = ask() as? [String: Any]
        precondition(update?["kind"] as? String == "update" && update?["previousVersion"] as? String == "0.9")
        bridge.contextUnloaded(context)
        precondition(ask() is NSNull)
    }

    /// Who may move the keyboard into or out of a side panel, on real views in a window that is never shown. A request no
    /// event and no `moveKeyboard` stands behind is a page's `focus()`.
    @MainActor
    static func keyboardGate() {
        _ = NSApplication.shared
        let gate = ExtensionCompatKeyboard()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        func view() -> GateView { let v = GateView(frame: NSRect(x: 0, y: 0, width: 40, height: 40)); v.gate = gate; return v }
        let page = view(), panelPage = view(), hosted = view(), other = view(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        for v in [page, panelPage, other, field] as [NSView] { window.contentView!.addSubview(v) }
        panelPage.addSubview(hosted)
        gate.panel = { $0.isDescendant(of: panelPage) ? panelPage : nil }
        gate.fallback = { _ in other }
        gate.watch(window)
        func turn() { spin(0.1) { false } }
        func holder() -> NSResponder? { (window.firstResponder as? NSTextView)?.delegate as? NSResponder ?? window.firstResponder }

        // One request into the panel, then two and three in one turn, from one page and from two: one restore, the page keeps it.
        for requests in [[panelPage], [panelPage, panelPage], [panelPage, hosted], [panelPage, hosted, panelPage]] {
            gate.moveKeyboard(to: page, in: window)
            let before = page.became
            requests.forEach { window.makeFirstResponder($0) }
            precondition(window.firstResponder === window, "\(requests.count) requests: refused at once")
            turn()
            precondition(window.firstResponder === page && page.became == before + 1, "\(requests.count) requests: one restore")
        }
        // Out of the panel into a page: refused. Inside one panel a page moves it.
        gate.moveKeyboard(to: hosted, in: window)
        window.makeFirstResponder(page)
        turn()
        precondition(window.firstResponder === hosted)
        window.makeFirstResponder(panelPage)
        precondition(window.firstResponder === panelPage)
        // The person's event: let through while AppKit dispatches it, and no longer once the run loop runs again.
        gate.moveKeyboard(to: page, in: window)
        gate.personActs(in: window)
        window.makeFirstResponder(hosted)
        precondition(window.firstResponder === hosted)
        turn()
        window.makeFirstResponder(page)
        turn()
        precondition(window.firstResponder === hosted, "the mark ended with the dispatch")
        // The holder gone before its restore: the tab's page.
        window.makeFirstResponder(other)
        hosted.removeFromSuperview()
        turn()
        precondition(window.firstResponder === other)
        panelPage.addSubview(hosted)
        // A restore waiting for a panel or a frame that closes, goes or hides in the same turn goes where the hand-over away
        // from it sends the keyboard: the tab's page for a closing panel or a frame that goes, the panel's page for a frame
        // that hides. Never the window, a view on its way out or a hidden one.
        gate.moveKeyboard(to: panelPage, in: window)
        window.makeFirstResponder(page)
        gate.redirectRestore(from: panelPage, to: page, in: window)
        turn()
        precondition(window.firstResponder === page, "a closing panel's restore: \(String(describing: window.firstResponder))")
        gate.moveKeyboard(to: hosted, in: window)
        window.makeFirstResponder(page)
        hosted.removeFromSuperview()
        gate.redirectRestore(from: hosted, to: page, in: window)
        turn()
        precondition(window.firstResponder === page, "a frame's restore after it went: \(String(describing: window.firstResponder))")
        panelPage.addSubview(hosted)
        gate.moveKeyboard(to: hosted, in: window)
        window.makeFirstResponder(page)
        hosted.isHidden = true
        gate.redirectRestore(from: hosted, to: panelPage, in: window)
        turn()
        precondition(window.firstResponder === panelPage, "a hidden frame's restore: \(String(describing: window.firstResponder))")
        hosted.isHidden = false
        // A native text field: refused, it gets the keyboard back with its text and caret (AppKit ends its editing through
        // the window first, so the field, not the window, held it); let through when the app says so for it.
        gate.moveKeyboard(to: field, in: window)
        let editor = window.firstResponder as! NSTextView
        editor.insertText("https://exa", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        window.makeFirstResponder(panelPage)
        turn()
        precondition(holder() === field && field.stringValue == "https://exa", "\(String(describing: holder())) \(field.stringValue)")
        precondition((window.firstResponder as? NSTextView)?.selectedRange() == NSRange(location: 5, length: 0))
        gate.refusesForNative = { $0 !== field }
        window.makeFirstResponder(panelPage)
        precondition(window.firstResponder === panelPage)
    }

    /// `idle`: the state an extension is told, and when Nook next has to look.
    @MainActor
    static func idle() {
        typealias Idle = ExtensionCompatIdle
        // A locked screen is `locked` however recent the last input.
        precondition(Idle.state(locked: true, idleFor: 0, interval: 60) == .locked)
        precondition(Idle.state(locked: false, idleFor: 59.9, interval: 60) == .active)
        precondition(Idle.state(locked: false, idleFor: 60, interval: 60) == .idle)
        // Chrome's bounds: nothing shorter than 15 seconds, so no extension can ask for a tight timer.
        precondition(Idle.interval(1) == 15 && Idle.interval(0.001) == 15 && Idle.interval(-5) == 15)
        precondition(Idle.interval(90) == 90 && Idle.interval(1e12) == 14_400)
        precondition(Idle.interval("60") == nil && Idle.interval(nil) == nil && Idle.interval(Double.nan) == nil)
        // An active watcher is read again when it would turn idle, the earliest of them first.
        precondition(Idle.nextCheck([(.active, 60), (.active, 15)], idleFor: 5) == 10.5)
        precondition(Idle.nextCheck([(.active, 15)], idleFor: 400) == 0.5)
        // Idle or locked, no timer runs: the input monitor ends one and the unlock notification the other.
        precondition(Idle.nextCheck([(.idle, 60), (.locked, 15)], idleFor: 500) == nil)
        precondition(Idle.nextCheck([(.idle, 15)], idleFor: 500) == nil)
        precondition(Idle.nextCheck([(.locked, 15)], idleFor: 500) == nil)
        // One active watcher among them keeps its own deadline.
        precondition(Idle.nextCheck([(.idle, 15), (.active, 60)], idleFor: 20) == 40.5)
        // No listener, no timer.
        precondition(Idle.nextCheck([], idleFor: 0) == nil)
    }

    /// `notifications`: whose notification an identifier names, what is shown, and how many may be posted.
    @MainActor
    static func notifications() {
        typealias N = ExtensionCompatNotifications
        // The extension's own id may hold anything. The extension it belongs to never changes with it.
        for id in ["plain", "with.dots", "line\nbreak", "\n\nnook.ext\nother\nx", ""] {
            let parsed = N.parse(N.identifier(id, in: "abcdef"))
            precondition(parsed?.contextID == "abcdef" && parsed?.id == id)
        }
        precondition(N.parse("focusable-webview-1") == nil && N.parse("nook.ext\n\nx") == nil && N.parse("other\nabc\nx") == nil)

        // The same extension in two extension sets: each set answers only for what it posted.
        let plain = N(bridge: ExtensionCompatBridge()), scoped = N(bridge: ExtensionCompatBridge())
        scoped.scope = "SET/"
        let fromPlain = N.identifier("n1", in: plain.scope + "abcdef"), fromScoped = N.identifier("n1", in: scoped.scope + "abcdef")
        precondition(plain.owns(fromPlain) && !plain.owns(fromScoped))
        precondition(scoped.owns(fromScoped) && !scoped.owns(fromPlain))

        let made = N.notification(["type": "list", "title": "T", "message": "M", "contextMessage": "C",
                                   "items": [["title": "a", "message": "one"], ["title": "b"]],
                                   "buttons": [["title": "Yes"], ["title": "No"], ["title": "Third"], ["icon": "x"]]],
                                  identifier: "i", extensionName: "Ext")!
        precondition(made.title == "T" && made.subtitle == "Ext" && made.body == "M\nC\na one\nb")
        // Chrome shows two buttons at most.
        precondition(made.buttons == ["Yes", "No"] && !made.silent)
        // A new notification needs a title and a message.
        precondition(N.notification(["title": "T"], identifier: "i", extensionName: "Ext") == nil)
        precondition(N.notification(["message": "M"], identifier: "i", extensionName: "Ext") == nil)
        // An update changes what it names and keeps the rest.
        let updated = N.notification(["message": "New", "silent": true], identifier: "i", extensionName: "Ext", over: made)!
        precondition(updated.title == "T" && updated.body == "New" && updated.buttons == ["Yes", "No"] && updated.silent)
        // Nothing an extension sends is shown at any length.
        let long = N.notification(["title": String(repeating: "t", count: 5000), "message": String(repeating: "m", count: 50_000)],
                                  identifier: "i", extensionName: "Ext")!
        precondition(long.title.count == N.titleLimit && long.body.count == N.bodyLimit)

        // An id of any length is not kept, and one notification past the limit takes the oldest down.
        precondition(N.accepts(id: String(repeating: "i", count: N.idLimit)) && !N.accepts(id: String(repeating: "i", count: N.idLimit + 1)))
        precondition(N.overflow([("c", 3), ("a", 1), ("b", 2)], limit: 3).isEmpty)
        precondition(N.overflow([("c", 3), ("a", 1), ("d", 4), ("b", 2)], limit: 2) == ["a", "b"])
        precondition(N.overflow([("a", 1)], limit: 0) == ["a"])

        let now = Date()
        precondition(N.mayPost(after: [], now: now))
        precondition(N.mayPost(after: Array(repeating: now.addingTimeInterval(-5), count: N.postsPerMinute - 1), now: now))
        precondition(!N.mayPost(after: Array(repeating: now.addingTimeInterval(-5), count: N.postsPerMinute), now: now))
        // Posts older than a minute no longer count.
        precondition(N.mayPost(after: Array(repeating: now.addingTimeInterval(-61), count: 500), now: now))
    }

    /// `management`: what one extension is told about another.
    @MainActor
    static func management() {
        typealias M = ExtensionCompatManagement
        let mv3 = M.extensionInfo(M.Info(
            id: "abc", name: "Name", version: "1.2", description: "About", enabled: true,
            manifest: ["short_name": "__MSG_short__", "homepage_url": "https://example.com/", "options_ui": ["page": "options.html"],
                       "permissions": ["tabs", "nativeMessaging", "storage"], "host_permissions": ["https://*.example.com/*"]],
            added: ["nativeMessaging"], baseURL: URL(string: "webkit-extension://abc")))
        precondition(mv3["id"] as? String == "abc" && mv3["enabled"] as? Bool == true && mv3["type"] as? String == "extension")
        // A name still in its `__MSG_` form is not shown.
        precondition(mv3["shortName"] as? String == "Name")
        // The permission Nook added for its own channel is not the extension's.
        precondition(mv3["permissions"] as? [String] == ["tabs", "storage"])
        precondition(mv3["hostPermissions"] as? [String] == ["https://*.example.com/*"])
        precondition(mv3["optionsUrl"] as? String == "webkit-extension://abc/options.html")
        precondition(mv3["homepageUrl"] as? String == "https://example.com/" && mv3["updateUrl"] == nil)

        let mv2 = M.extensionInfo(M.Info(
            id: "def", name: "Old", version: "0.1", description: "", enabled: false,
            manifest: ["short_name": "O", "options_page": "o.html", "permissions": ["tabs", "<all_urls>", "*://*.test/*"]]))
        precondition(mv2["shortName"] as? String == "O" && mv2["enabled"] as? Bool == false)
        precondition(mv2["permissions"] as? [String] == ["tabs"])
        precondition(mv2["hostPermissions"] as? [String] == ["<all_urls>", "*://*.test/*"])
        // A disabled extension has no pages to open.
        precondition(mv2["optionsUrl"] as? String == "")
    }

    /// `identity`: where a flow may start, and the one address that ends it.
    @MainActor
    static func identity() {
        typealias I = ExtensionCompatIdentity
        func url(_ text: String) -> URL { URL(string: text)! }
        precondition(I.isRedirect(url("https://abcdef.chromiumapp.org/cb?code=1#x"), for: "abcdef"))
        precondition(I.isRedirect(url("https://ABCDEF.chromiumapp.org"), for: "abcdef"))
        // Another extension's address, a look-alike host, or plain http never ends the flow.
        precondition(!I.isRedirect(url("https://other.chromiumapp.org/cb"), for: "abcdef"))
        precondition(!I.isRedirect(url("https://abcdef.chromiumapp.org.evil.test/cb"), for: "abcdef"))
        precondition(!I.isRedirect(url("https://evil.test/abcdef.chromiumapp.org"), for: "abcdef"))
        precondition(!I.isRedirect(url("https://xabcdef.chromiumapp.org/"), for: "abcdef"))
        precondition(!I.isRedirect(url("http://abcdef.chromiumapp.org/cb"), for: "abcdef"))
        precondition(I.mayStart(at: url("https://accounts.example.com/o/oauth2/auth?x=1")))
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,x", "webkit-extension://abcdef/page.html", "https:///nohost", "about:blank"] {
            precondition(!I.mayStart(at: url(bad)), bad)
        }
    }

    /// `identity` with no window: pages from a server on this Mac, in a real web view.
    @MainActor
    static func silentFlow() {
        typealias I = ExtensionCompatIdentity
        precondition(I.silentLimit(nil) == 60 && I.silentLimit(5000) == 5 && I.silentLimit(600_000) == 60)
        precondition(I.silentLimit(-1) == 60 && I.silentLimit("5000") == 60)
        // Unseen, a page loads over TLS only: no router, no plain-http port on this Mac.
        precondition(I.mayLoadUnseen(at: URL(string: "https://accounts.example.com/o/oauth2/auth")!))
        for bad in ["http://192.168.1.1/", "http://localhost:8080/", "http://accounts.example.com/", "file:///etc/passwd", "https:///nohost"] {
            precondition(!I.mayLoadUnseen(at: URL(string: bad)!), bad)
        }

        let back = silentRedirect
        let (listener, port) = localServer { path in
            let moved = ["/go": back, "/hop": "/page", "/app": "nook://open?url=x"][path]
            let body = path == "/late" ? "<script>setTimeout(function () { location.href = '\(back)' }, 200)</script>" : "<body>Sign in"
            return moved.map { "HTTP/1.1 302 Found\r\nLocation: \($0)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" } ?? htmlAnswer(body)
        }

        // The server here speaks plain http, so every case but `shipped` runs under the rule for a window.
        func expect(_ path: String, waits: Bool = false, limit: TimeInterval = 20, shipped: Bool = false,
                    atLimit: Bool = false, gives wanted: String) {
            let started = Date()
            let got = silentAnswer("http://127.0.0.1:\(port)\(path)", waits: waits, limit: limit, mayLoad: shipped ? I.mayLoadUnseen : I.mayStart)
            precondition(got == wanted, "\(path): \(got ?? "no answer")")
            // The time limit gives the same answer as a page that stays, so say which of them answered.
            let waited = Date().timeIntervalSince(started)
            precondition(atLimit == (waited >= limit - 0.1), "\(path): answered after \(waited) s")
        }
        let needsPerson = "error: User interaction required."
        // The provider sends the person straight back: the flow ends at that address.
        expect("/go", gives: back)
        // A page that loads and stays wants the person, after a hop too.
        expect("/page", gives: needsPerson)
        expect("/hop", gives: needsPerson)
        // A provider that redirects from script is waited for only when the extension says so, and not for ever.
        expect("/late", gives: needsPerson)
        expect("/late", waits: true, gives: back)
        expect("/page", waits: true, limit: 1, atLimit: true, gives: needsPerson)
        // A redirect out of the web goes nowhere, and under the shipped rule neither does plain http.
        let notLoaded = "error: Authorization page could not be loaded."
        expect("/app", gives: notLoaded)
        expect("/go", shipped: true, gives: notLoaded)
        listener.cancel()
    }

    static let silentRedirect = "https://abcdef.chromiumapp.org/cb?code=1"

    /// What a flow without the person answers for `address`, in a view built as the app builds it, in no window.
    @MainActor
    static func silentAnswer(_ address: String, waits: Bool, limit: TimeInterval, mayLoad: @escaping (URL) -> Bool) -> String? {
        var got: String?
        let page = ExtensionCompatSilentPage(
            view: ExtensionCompatSilentPage.view(dataStore: .nonPersistent(), userAgent: nil),
            extensionID: "abcdef", waitsAfterLoad: waits, limit: limit, mayLoad: mayLoad
        ) { result in
            switch result {
            case .success(let value): got = value as? String ?? "no address"
            case .failure(let error): got = "error: " + error.message
            }
        }
        page.load(URL(string: address)!)
        spin(limit + 10) { got != nil }
        page.stop()
        return got
    }

    /// A provider whose script redirects a while after the page loaded is reached although nobody sees the view.
    /// Out of every window WebKit suspends a page about 3.2 s after it loaded unless told not to (measured), so
    /// the script waits longer than that.
    @MainActor
    static func silentFlowReachesRedirect() {
        let back = silentRedirect
        let (listener, port) = localServer { _ in htmlAnswer("<script>setTimeout(function () { location.href = '\(back)' }, 8000)</script>") }
        let started = Date()
        let got = silentAnswer("http://127.0.0.1:\(port)/slow", waits: true, limit: 20, mayLoad: { _ in true })
        print("silentFlowReachesRedirect: \(got ?? "no answer") after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        precondition(got == back, "a redirect 8 s after load: \(got ?? "no answer")")
        listener.cancel()
    }

    /// The offscreen document's timers run although nobody sees it, and the policy that lets them is the
    /// document's own: the extension's other pages keep WebKit's. A document whose web process ended is gone, as
    /// `closeDocument` ends one, so that the extension can make it again.
    @MainActor
    static func offscreenTimersRun() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-offscreen-check-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest: [String: Any] = ["manifest_version": 3, "name": "Offscreen", "version": "1.0",
                                       "background": ["service_worker": "sw.js"], "permissions": ["offscreen"]]
        try! JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        try! Data().write(to: folder.appendingPathComponent("sw.js"))
        try! Data("<script src=\"timer.js\"></script>".utf8).write(to: folder.appendingPathComponent("offscreen.html"))
        try! Data("globalThis.fired = []; setInterval(() => globalThis.fired.push(Date.now()), 250);".utf8)
            .write(to: folder.appendingPathComponent("timer.js"))
        var package: WKWebExtension?
        Task { @MainActor in package = try? await WKWebExtension(resourceBaseURL: folder) }
        spin(10) { package != nil }
        guard let package else { preconditionFailure("the offscreen test extension did not load") }
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        let context = WKWebExtensionContext(for: package)
        try! controller.load(context)
        defer { try? controller.unload(context) }

        let offscreen = ExtensionCompatOffscreen()
        var created: Result<Any?, ExtensionCompatError>?
        offscreen.call("createDocument", [["url": "offscreen.html", "reasons": ["DOM_PARSER"], "justification": "check"]],
                       from: context) { created = $0 }
        spin(20) { created != nil }
        guard case .success = created, let view = offscreen.view(for: context)
        else { preconditionFailure("no offscreen document: \(String(describing: created))") }
        spin(10) { false }
        // All of them, and those of the last 5 s. Here the extension's worker keeps the process awake, so the timer
        // runs under WebKit's default policy too (measured); in the app it stopped, so the policy is checked below.
        var fired: [Int]?
        view.evaluateJavaScript("[fired.length, fired.filter(t => t > Date.now() - 5000).length]") { value, _ in
            fired = (value as? [NSNumber])?.map(\.intValue) ?? []
        }
        spin(10) { fired != nil }
        let counts = fired.map { "\($0)" } ?? "no answer"
        print("offscreenTimersRun: a 250 ms timer fired [in 10 s, in the last 5 s] \(counts)")
        // Chrome runs a hidden page's timers about once a second.
        precondition((fired?.last ?? 0) >= 3, "offscreen timer fired [in 10 s, in the last 5 s] \(counts)")
        precondition(view.configuration.preferences.inactiveSchedulingPolicy == .none)
        // The document's policy did not leak to the extension's other pages, whatever WebKit's default.
        precondition(context.webViewConfiguration?.preferences.inactiveSchedulingPolicy != WKPreferences.InactiveSchedulingPolicy.none)
        precondition(controller.configuration.webViewConfiguration.preferences.inactiveSchedulingPolicy != WKPreferences.InactiveSchedulingPolicy.none)
        // WebKit's report that the document's process ended, as it reaches the delegate.
        (offscreen as WKNavigationDelegate).webViewWebContentProcessDidTerminate?(view)
        var has: Result<Any?, ExtensionCompatError>?
        offscreen.call("hasDocument", [], from: context) { has = $0 }
        guard case .success(let value) = has, value as? Bool == false
        else { preconditionFailure("a document whose process ended is still there: \(String(describing: has))") }
        created = nil
        offscreen.call("createDocument", [["url": "offscreen.html", "reasons": ["DOM_PARSER"], "justification": "check"]],
                       from: context) { created = $0 }
        spin(20) { created != nil }
        guard case .success = created, let again = offscreen.view(for: context), again !== view
        else { preconditionFailure("no new offscreen document after a crash: \(String(describing: created))") }
        offscreen.call("closeDocument", [], from: context) { _ in }
    }

    /// A plain-http server on 127.0.0.1 that answers each request with `answer(path)`, a whole HTTP response.
    @MainActor
    static func localServer(_ answer: @escaping @Sendable (String) -> String) -> (NWListener, UInt16) {
        let local = NWParameters.tcp
        local.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try! NWListener(using: local)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                connection.send(content: Data(answer(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
        spin(5) { listener.state == .ready }
        guard listener.state == .ready, let port = listener.port?.rawValue else { preconditionFailure("no local server") }
        return (listener, port)
    }

    static func htmlAnswer(_ body: String) -> String {
        "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }

    /// `sidePanel`: which page a tab's panel is, and that it is the extension's own.
    @MainActor
    static func sidePanel() {
        typealias P = ExtensionCompatSidePanel
        let manifest: [String: Any] = ["side_panel": ["default_path": "panel.html"]]
        var now = P.effective(tab: nil, defaults: P.Options(), manifest: manifest)
        precondition(now.path == "panel.html" && now.enabled)
        now = P.effective(tab: nil, defaults: P.Options(path: "other.html", enabled: false), manifest: manifest)
        precondition(now.path == "other.html" && !now.enabled)
        // A tab's own options win, each one by itself.
        now = P.effective(tab: P.Options(path: nil, enabled: true), defaults: P.Options(path: "other.html", enabled: false), manifest: manifest)
        precondition(now.path == "other.html" && now.enabled)
        now = P.effective(tab: P.Options(path: "tab.html", enabled: nil), defaults: P.Options(path: nil, enabled: false), manifest: manifest)
        precondition(now.path == "tab.html" && now.enabled)
        precondition(!P.effective(tab: P.Options(path: nil, enabled: false), defaults: P.Options(), manifest: manifest).enabled)
        precondition(P.effective(tab: nil, defaults: P.Options(), manifest: [:]).path == nil)

        let base = URL(string: "webkit-extension://abc")!
        precondition(P.panelURL("panel.html", base: base)?.absoluteString == "webkit-extension://abc/panel.html")
        precondition(P.panelURL("/dir/panel.html?x=1", base: base)?.absoluteString == "webkit-extension://abc/dir/panel.html?x=1")
        for bad in ["https://example.com/panel.html", "//example.com/panel.html", "webkit-extension://other/panel.html", "file:///etc/passwd", "javascript:alert(1)"] {
            precondition(P.panelURL(bad, base: base) == nil, bad)
        }
    }

    /// The panels the app showed for a side panel class: each is a record of what happened to it.
    @MainActor
    final class PanelRecord {
        let url: String
        let tab: Int?
        let documentId: String
        /// The app's side ending it: the page closed itself, or its tab or window went.
        let closedByApp: () -> Void
        var focused = 0
        var closed = 0
        init(url: String, tab: Int?, documentId: String, closedByApp: @escaping () -> Void) {
            self.url = url
            self.tab = tab
            self.documentId = documentId
            self.closedByApp = closedByApp
        }
    }

    /// A side panel class whose app is a list of records, an extension for it, and how to call it.
    @MainActor
    static func sidePanelHarness() -> (
        call: (_ method: String, _ args: [Any], _ context: WKWebExtensionContext?) -> Result<Any?, ExtensionCompatError>,
        shown: () -> [PanelRecord], context: WKWebExtensionContext, other: WKWebExtensionContext, panels: ExtensionCompatSidePanel
    ) {
        let package = testExtension(["manifest_version": 3, "name": "Panel", "version": "1.0", "background": ["service_worker": "sw.js"],
                                     "permissions": ["sidePanel"], "side_panel": ["default_path": "panel.html"]])
        let context = WKWebExtensionContext(for: package), other = WKWebExtensionContext(for: package)
        let panels = ExtensionCompatSidePanel(defaults: UserDefaults(suiteName: "nook-side-panel-check-\(UUID().uuidString)")!)
        var records: [PanelRecord] = []
        panels.present = { url, _, tab, closed in
            let record = PanelRecord(url: url.absoluteString, tab: tab, documentId: "doc\(records.count + 1)", closedByApp: closed)
            records.append(record)
            // As the app's host does, a panel asked to close also reports that it ended.
            return ExtensionCompatSidePanel.Panel(documentId: record.documentId, focus: { record.focused += 1 },
                                                  close: { record.closed += 1; record.closedByApp() })
        }
        func call(_ method: String, _ args: [Any], from caller: WKWebExtensionContext?) -> Result<Any?, ExtensionCompatError> {
            var answers: [Result<Any?, ExtensionCompatError>] = []
            panels.call(method, args, from: caller ?? context) { answers.append($0) }
            precondition(answers.count == 1, "\(method) \(args): \(answers.count) answers")
            return answers[0]
        }
        return (call, { records }, context, other, panels)
    }

    /// The document ids `sidePanel.contexts` lists for `context`, sorted.
    @MainActor
    static func panelDocuments(_ reply: Result<Any?, ExtensionCompatError>) -> [String] {
        ((try? reply.get()) as? [[String: Any]] ?? []).compactMap { $0["documentId"] as? String }.sorted()
    }

    /// Each tab has a panel of its own: two tabs give two, opening one again brings it forward, another page replaces it.
    @MainActor
    static func sidePanelPerTab() {
        let (call, shown, _, _, _) = sidePanelHarness()
        _ = call("setOptions", [["tabId": 1, "path": "a.html", "enabled": true]], nil)
        _ = call("setOptions", [["tabId": 2, "path": "a.html", "enabled": true]], nil)
        _ = call("open", [["tabId": 1]], nil)
        _ = call("open", [["tabId": 2]], nil)
        precondition(shown().map(\.tab) == [1, 2], "\(shown().map(\.tab))")
        precondition(shown().allSatisfy { $0.url.hasSuffix("/a.html") && $0.closed == 0 })

        // Open already, at that page: brought forward, not opened twice.
        _ = call("open", [["tabId": 1]], nil)
        precondition(shown().count == 2 && shown()[0].focused == 1 && shown()[1].focused == 0)

        // Another page for the tab: its panel is closed and opened anew; the other tab's stays.
        _ = call("setOptions", [["tabId": 1, "path": "b.html"]], nil)
        _ = call("open", [["tabId": 1]], nil)
        precondition(shown().count == 3 && shown()[0].closed == 1 && shown()[1].closed == 0)
        precondition(shown()[2].tab == 1 && shown()[2].url.hasSuffix("/b.html"))

        // No tab, a window, or a tab without options of its own: the one extension-wide panel, as in Chrome.
        _ = call("open", [[String: Any]()], nil)
        precondition(shown().count == 4 && shown()[3].tab == nil && shown()[3].url.hasSuffix("/panel.html"))
        _ = call("open", [["windowId": 5]], nil)
        _ = call("open", [["tabId": 9]], nil)
        precondition(shown().count == 4 && shown()[3].focused == 2)
        precondition(panelDocuments(call("contexts", [], nil)) == ["doc2", "doc3", "doc4"])
    }

    /// sidePanelShownInAWindow: a window shows its selected tab's own panel before one for the whole window; of those,
    /// the one opened or focused last, wherever it is in the list, as an extension's panel another extension's hid comes
    /// back when it is opened again.
    static func sidePanelShownInAWindow() {
        typealias P = ExtensionCompatSidePanel
        let a = UUID(), b = UUID()
        precondition(P.shownPanel([(nil, 1), (nil, 2)], selected: a) == 1, "the one opened last")
        precondition(P.shownPanel([(nil, 3), (nil, 2)], selected: a) == 0, "the one focused since")
        // A tab's own panel on its tab, whatever was raised since; the window's one on another tab.
        precondition(P.shownPanel([(nil, 3), (a, 1), (nil, 2)], selected: a) == 1)
        precondition(P.shownPanel([(nil, 3), (a, 1), (nil, 2)], selected: b) == 0)
        // Two extensions' panels of one tab: the one opened last, and the older one once it is focused again.
        precondition(P.shownPanel([(a, 1), (a, 2)], selected: a) == 1)
        precondition(P.shownPanel([(a, 3), (a, 2)], selected: a) == 0, "the tab's one focused since")
        precondition(P.shownPanel([(a, 1)], selected: b) == nil && P.shownPanel([], selected: a) == nil)
    }

    /// sidePanelWindowLeavesItsSet: a window that runs another extension set now closes its panels for the whole window
    /// of other sets; its own set's stay, and so does a tab's, which goes with its tab.
    static func sidePanelWindowLeavesItsSet() {
        typealias P = ExtensionCompatSidePanel
        let a = UUID(), b = UUID(), tab = UUID()
        let panels: [(tab: UUID?, set: UUID)] = [(nil, a), (tab, a), (nil, b), (tab, b)]
        precondition(P.strayPanels(panels, windowSet: b) == [0], "\(P.strayPanels(panels, windowSet: b))")
        precondition(P.strayPanels(panels, windowSet: a) == [2], "\(P.strayPanels(panels, windowSet: a))")
        precondition(P.strayPanels([(tab, a)], windowSet: b).isEmpty && P.strayPanels([], windowSet: a).isEmpty)
    }

    /// sidePanelTabChangedSetInPlace: a tab's panel closes once its tab runs another set where it is (its profile went
    /// Separate, or back); one whose tab kept its set stays, whatever space the window shows; one for the whole window is
    /// left to `strayPanels`.
    static func sidePanelTabChangedSetInPlace() {
        typealias P = ExtensionCompatSidePanel
        let a = UUID(), b = UUID()
        precondition(P.panelsOfTabsInAnotherSet([(a, a), (b, b)]).isEmpty, "set unchanged")
        precondition(P.panelsOfTabsInAnotherSet([(a, a), (a, b), (b, a)]) == [1, 2], "\(P.panelsOfTabsInAnotherSet([(a, a), (a, b), (b, a)]))")
        precondition(P.panelsOfTabsInAnotherSet([(a, nil), (b, nil)]).isEmpty, "a panel for the whole window")
        precondition(P.panelsOfTabsInAnotherSet([]).isEmpty)
    }

    /// `getLayout` names the side the app docks panels on.
    @MainActor
    static func sidePanelLayoutSide() {
        let (call, _, _, _, panels) = sidePanelHarness()
        precondition((try? call("getLayout", [], nil).get()) as? [String: String] == ["side": "right"])
        panels.side = { "left" }
        precondition((try? call("getLayout", [], nil).get()) as? [String: String] == ["side": "left"])
    }

    /// `contexts` lists every open panel of the extension that asks, with its page and document, and no other's.
    @MainActor
    static func sidePanelContextsListsOpenPanels() {
        let (call, shown, _, other, _) = sidePanelHarness()
        precondition(panelDocuments(call("contexts", [], nil)).isEmpty)
        _ = call("setOptions", [["tabId": 3, "path": "sidepanel.html?tabId=3"]], nil)
        _ = call("open", [["tabId": 3]], nil)
        _ = call("open", [["windowId": 1]], nil)
        let listed = (try? call("contexts", [], nil).get()) as? [[String: Any]] ?? []
        precondition(panelDocuments(call("contexts", [], nil)) == ["doc1", "doc2"], "\(listed)")
        let urls = Set(listed.compactMap { $0["url"] as? String })
        precondition(urls == Set(shown().map(\.url)) && urls.contains { $0.hasSuffix("/sidepanel.html?tabId=3") }, "\(urls)")
        precondition(panelDocuments(call("contexts", [], other)).isEmpty)
    }

    /// `close({tabId})` closes that tab's panel and nothing else; `close({})` the extension-wide one.
    @MainActor
    static func sidePanelCloseOneTab() {
        let (call, shown, _, _, _) = sidePanelHarness()
        for tab in [1, 2] {
            _ = call("setOptions", [["tabId": tab, "path": "a.html"]], nil)
            _ = call("open", [["tabId": tab]], nil)
        }
        _ = call("open", [[String: Any]()], nil)
        precondition(panelDocuments(call("contexts", [], nil)) == ["doc1", "doc2", "doc3"])

        guard case .success = call("close", [["tabId": 1]], nil) else { preconditionFailure("close") }
        precondition(shown().map(\.closed) == [1, 0, 0], "\(shown().map(\.closed))")
        precondition(panelDocuments(call("contexts", [], nil)) == ["doc2", "doc3"])
        _ = call("close", [[String: Any]()], nil)
        precondition(shown().map(\.closed) == [1, 0, 1] && panelDocuments(call("contexts", [], nil)) == ["doc2"])
        // Closing what is not open is no error.
        guard case .success = call("close", [["tabId": 1]], nil) else { preconditionFailure("close again") }
        precondition(shown().map(\.closed) == [1, 0, 1])
    }

    /// Switching a tab's panel off closes that panel; switching the extension's off closes the extension-wide one.
    @MainActor
    static func sidePanelDisabledTabCloses() {
        let (call, shown, _, _, _) = sidePanelHarness()
        for tab in [1, 2] {
            _ = call("setOptions", [["tabId": tab, "path": "a.html"]], nil)
            _ = call("open", [["tabId": tab]], nil)
        }
        _ = call("open", [[String: Any]()], nil)
        _ = call("setOptions", [["tabId": 1, "enabled": false]], nil)
        precondition(shown().map(\.closed) == [1, 0, 0], "\(shown().map(\.closed))")
        guard case .failure = call("open", [["tabId": 1]], nil) else { preconditionFailure("a disabled tab's panel opened") }
        _ = call("setOptions", [["enabled": false]], nil)
        precondition(shown().map(\.closed) == [1, 0, 1], "\(shown().map(\.closed))")
        precondition(panelDocuments(call("contexts", [], nil)) == ["doc2"])
    }

    /// A panel the app ended (the page called `window.close()`, its tab or window closed) is forgotten: opening the
    /// tab's panel again opens a new one. A replaced panel ending late leaves its successor alone.
    @MainActor
    static func sidePanelClosedByPageForgetsIt() {
        let (call, shown, context, _, panels) = sidePanelHarness()
        _ = call("setOptions", [["tabId": 1, "path": "a.html"]], nil)
        _ = call("open", [["tabId": 1]], nil)
        shown()[0].closedByApp()
        precondition(panelDocuments(call("contexts", [], nil)).isEmpty)
        _ = call("open", [["tabId": 1]], nil)
        precondition(shown().count == 2 && shown()[0].focused == 0)

        _ = call("setOptions", [["tabId": 1, "path": "b.html"]], nil)
        _ = call("open", [["tabId": 1]], nil)
        shown()[1].closedByApp()
        precondition(panelDocuments(call("contexts", [], nil)) == ["doc3"])

        // The extension going closes every panel it has.
        _ = call("open", [[String: Any]()], nil)
        panels.contextUnloaded(context)
        precondition(shown()[2].closed == 1 && shown()[3].closed == 1)
        precondition(panelDocuments(call("contexts", [], nil)).isEmpty)
    }

    /// Chrome's split between its two same-document events.
    @MainActor
    static func webNavigation() {
        func event(_ old: String, _ new: String) -> String? {
            ExtensionCompatWebNavigation.event(from: URL(string: old)!, to: URL(string: new)!)
        }
        let history = "webNavigation.onHistoryStateUpdated", fragment = "webNavigation.onReferenceFragmentUpdated"
        precondition(event("https://a.test/x", "https://a.test/y") == history)
        precondition(event("https://a.test/x", "https://a.test/x?q=1") == history)
        precondition(event("https://a.test/x#one", "https://a.test/y#one") == history)
        precondition(event("https://a.test/x", "https://a.test/x#one") == fragment)
        precondition(event("https://a.test/x#one", "https://a.test/x#two") == fragment)
        precondition(event("https://a.test/x#one", "https://a.test/x") == fragment)
        // Nothing changed, nothing to report.
        precondition(event("https://a.test/x#one", "https://a.test/x#one") == nil)
    }

    /// `debugger`: the tab a probe names, one client per tab, events by enabled domain, dialogs, and
    /// sessions that end with every command answered when the tab closes or the extension goes.
    @MainActor
    static func debuggerSessions() {
        typealias Reply = Result<Any?, ExtensionCompatError>
        let package = testExtension(["manifest_version": 3, "name": "Debugger", "version": "1.0",
                                     "background": ["service_worker": "sw.js"], "permissions": ["debugger"]])
        let a = WKWebExtensionContext(for: package), b = WKWebExtensionContext(for: package)
        precondition(a.uniqueIdentifier != b.uniqueIdentifier)

        let debugger = ExtensionCompatDebugger(bridge: ExtensionCompatBridge())
        var events: [(event: String, args: [Any], context: String)] = []
        debugger.emit = { events.append(($0, $1, $2.uniqueIdentifier)) }
        var clock = Date()
        debugger.now = { clock }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let swapped = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        view.loadHTMLString("<p>page</p>", baseURL: nil)
        swapped.loadHTMLString("<p>swapped</p>", baseURL: nil)
        spin(10) { !view.isLoading && !swapped.isLoading }
        let tab = UUID(), other = UUID()
        let handle = tab.uuidString, otherHandle = other.uuidString
        // The app's side: the view each tab has now, the extensions it refuses, and who asked.
        var views = [tab: view, other: view]
        var refused: Set<String> = []
        var askedBy: [String] = []
        var driven: [UUID: [Bool]] = [:]
        var fronted = 0
        var prepared = 0
        debugger.page = { id, context in
            askedBy.append(context.uniqueIdentifier)
            guard !refused.contains(context.uniqueIdentifier), let webView = views[id] else { return nil }
            return DebuggerPage(webView: webView, bringToFront: { fronted += 1 }, prepareInput: { prepared += 1 })
        }
        debugger.setDriven = { driven[$0, default: []].append($1) }

        /// Starts a call; what it answered so far, and it must answer once.
        func send(_ method: String, _ args: [Any], from context: WKWebExtensionContext = a) -> () -> [Reply] {
            var answers: [Reply] = []
            debugger.call(method, args, from: context) { answers.append($0) }
            return { answers }
        }
        func call(_ method: String, _ args: [Any], from context: WKWebExtensionContext = a) -> Reply {
            let answers = send(method, args, from: context)
            spin(10) { !answers().isEmpty }
            precondition(answers().count == 1, "\(method) \(args): \(answers().count) answers")
            return answers()[0]
        }
        func failure(_ reply: Reply) -> String? {
            if case .failure(let error) = reply { return error.message }
            return nil
        }
        func command(_ itemHandle: String, _ method: String, _ params: [String: Any] = [:],
                     from context: WKWebExtensionContext = a) -> Reply {
            call("sendCommand", [itemHandle, method, params], from: context)
        }
        func object(_ value: Any?, _ key: String) -> [String: Any]? { (value as? [String: Any])?[key] as? [String: Any] }

        // probeResolves: the tab WebKit asked the extension about while its probe was open.
        func probe(_ seen: [(UUID, WKWebExtensionContext)], after wait: TimeInterval = 0) -> String? {
            let token = (try? call("beginProbe", []).get()) as? String ?? ""
            seen.forEach { debugger.sawTab($0.0, in: $0.1) }
            clock += wait
            return (try? call("endProbe", [token]).get()) as? String
        }
        precondition(probe([(other, b), (tab, a)]) == handle)
        // Another extension's hit is not this one's, and two tabs at once name neither.
        precondition(probe([]) == nil)
        precondition(probe([(other, b)]) == nil)
        precondition(probe([(tab, a), (other, a)]) == nil)
        // A token lasts 2 s, serves once, and only the extension that took it.
        precondition(probe([(tab, a)], after: 1.9) == handle)
        precondition(probe([(tab, a)], after: 2.1) == nil)
        let token = (try? call("beginProbe", []).get()) as? String ?? ""
        debugger.sawTab(tab, in: a)
        precondition((try? call("endProbe", [token], from: b).get()) as? String == nil)
        precondition((try? call("endProbe", [token]).get()) as? String == handle)
        precondition((try? call("endProbe", [token]).get()) as? String == nil)

        // attachThenCommand: commands reach DebuggerProtocol on the tab's web view.
        precondition(failure(call("attach", [handle, "2.0"])) == "Requested protocol version is not supported: 2.0.")
        precondition(failure(call("attach", [UUID().uuidString, "1.3"])) == "noTab")
        precondition(failure(call("attach", ["not a handle", "1.3"])) == "noTab")
        precondition(driven.isEmpty)
        precondition(failure(call("attach", [handle, "1.3"])) == nil && driven[tab] == [true])
        let evaluated = try? command(handle, "Runtime.evaluate", ["expression": "6 * 7", "returnByValue": true]).get()
        precondition(object(evaluated, "result")?["value"] as? Int == 42, "\(String(describing: evaluated))")
        // A CDP error reaches the extension as Chrome writes it in runtime.lastError.
        precondition(failure(command(handle, "Nope.nothing")) == #"{"code":-32601,"message":"'Nope.nothing' wasn't found"}"#)
        precondition(failure(command(handle, "Page.bringToFront")) == nil && fronted == 1)
        // Only the extension that attached drives the tab.
        precondition(failure(command(handle, "Runtime.evaluate", ["expression": "1"], from: b)) == "notAttached")
        precondition(failure(call("detach", [handle], from: b)) == "notAttached")
        precondition(failure(command(otherHandle, "Page.enable")) == "notAttached")

        // prepareInputBeforeInputCommands: the app readies the page once before each input command, and only then.
        precondition(failure(command(handle, "Input.insertText", ["text": ""])) == nil && prepared == 1)
        precondition(failure(command(handle, "Input.dispatchKeyEvent", ["type": "char", "text": ""])) == nil && prepared == 2)
        precondition(failure(command(handle, "Input.cancelDragging")) == nil && prepared == 3)
        for method in ["Page.getFrameTree", "Page.bringToFront", "Network.setBypassServiceWorker", "Nope.nothing"] { _ = command(handle, method) }
        precondition(failure(command(handle, "Runtime.evaluate", ["expression": "1"])) == nil && prepared == 3)
        precondition(fronted == 2)
        fronted = 1

        // secondAttachRejected: one client per tab, of any extension. The shim words Chrome's message.
        precondition(failure(call("attach", [handle, "1.3"])) == "alreadyAttached")
        precondition(failure(call("attach", [handle, "1.3"], from: b)) == "alreadyAttached")
        precondition(driven[tab] == [true])

        // pageResolvedPerCommand: each command runs on the view the tab has now, and fails while the app gives none.
        func text() -> String? {
            object(try? command(handle, "Runtime.evaluate", ["expression": "document.body.textContent"]).get(), "result")?["value"] as? String
        }
        precondition(text() == "page")
        views[tab] = swapped
        precondition(text() == "swapped")
        views[tab] = nil
        events = []
        let targetClosed = #"{"code":-32000,"message":"Target closed"}"#
        precondition(failure(command(handle, "Runtime.evaluate", ["expression": "1"])) == targetClosed)
        precondition(failure(command(handle, "Page.bringToFront")) == targetClosed && fronted == 1)
        // The session stays: the app ends it when the tab closes.
        precondition(events.isEmpty && driven[tab] == [true])
        views[tab] = view
        precondition(text() == "page")

        // evaluateTimeout: a script past its timeout is answered as Chrome answers one it terminated, and once only.
        let started = Date()
        let slowAnswers = send("sendCommand", [handle, "Runtime.evaluate", ["expression": "window.slow = new Promise(r => setTimeout(r, 3000))",
                                                                           "awaitPromise": true, "timeout": 100]])
        // A command that answers before its timeout stops the timer.
        let quickAnswers = send("sendCommand", [handle, "Runtime.evaluate", ["expression": "6 * 7", "timeout": 200]])
        spin(10) { !slowAnswers().isEmpty && !quickAnswers().isEmpty }
        precondition(Date().timeIntervalSince(started) < 2)
        let slow = try? slowAnswers()[0].get()
        precondition(object(slow, "result")?["subtype"] as? String == "error")
        precondition(object(object(slow, "exceptionDetails"), "exception")?["description"] as? String == "Execution was terminated")
        precondition(object(slow, "exceptionDetails")?["text"] as? String == "Uncaught")
        // Once the script has settled, its own answer is dropped, and the stopped timer never answered.
        let settled = try? command(handle, "Runtime.evaluate", ["expression": "window.slow.then(() => 'settled')", "awaitPromise": true]).get()
        precondition(object(settled, "result")?["value"] as? String == "settled")
        spin(0.3) { false }
        precondition(slowAnswers().count == 1 && quickAnswers().count == 1)
        precondition(object(try? quickAnswers()[0].get(), "result")?["value"] as? Int == 42)

        // eventsGatedByDomain: a domain's events flow once the client enabled it, and stop when it disables it.
        let console: [String: Any] = ["type": "log", "args": [["type": "string", "value": "hi"]]]
        events = []
        let asked = askedBy.count
        debugger.pageEvent(tab, method: "Runtime.consoleAPICalled", params: console)
        precondition(events.isEmpty && askedBy.count == asked, "the app was asked for the page of an event no client wants")
        precondition(failure(command(handle, "Runtime.enable")) == nil)
        debugger.pageEvent(tab, method: "Runtime.consoleAPICalled", params: console)
        debugger.pageEvent(tab, method: "Network.requestWillBeSent", params: ["requestId": "1"])
        debugger.pageEvent(other, method: "Runtime.consoleAPICalled", params: console)
        precondition(events.count == 1 && events[0].event == "debugger.onEvent" && events[0].context == a.uniqueIdentifier)
        precondition(events[0].args[0] as? String == handle && events[0].args[1] as? String == "Runtime.consoleAPICalled")
        precondition((events[0].args[2] as? [String: Any])?["type"] as? String == "log")
        precondition(failure(command(handle, "Network.enable")) == nil)
        debugger.pageEvent(tab, method: "Network.requestWillBeSent", params: ["requestId": "1"])
        precondition(failure(command(handle, "Network.disable")) == nil)
        debugger.pageEvent(tab, method: "Network.requestWillBeSent", params: ["requestId": "2"])
        precondition(events.count == 2 && (events[1].args[2] as? [String: Any])?["requestId"] as? String == "1")

        // eventsGatedByAccess: while the app refuses the extension the page, it hears nothing of it, and keeps its session.
        events = []
        debugger.pageEvent(tab, method: "Runtime.consoleAPICalled", params: console)
        precondition(events.count == 1 && events[0].event == "debugger.onEvent")
        refused = [a.uniqueIdentifier]
        debugger.pageEvent(tab, method: "Runtime.consoleAPICalled", params: console)
        // No event and no onDetach.
        precondition(events.count == 1)
        precondition(failure(command(handle, "Runtime.evaluate", ["expression": "1"])) == targetClosed)
        refused = []
        debugger.pageEvent(tab, method: "Runtime.consoleAPICalled", params: console)
        precondition(events.count == 2 && events[1].event == "debugger.onEvent" && events[1].args[0] as? String == handle)

        // dialogRoundTrip: a client with Page enabled answers the page's dialog.
        var answered: [(accept: Bool, text: String?)] = []
        func dialog(on itemID: UUID = tab) -> Bool {
            debugger.interceptDialog(itemID, type: "prompt", message: "Name?", defaultPrompt: "Bob", url: "https://a.test/",
                                     respond: { answered.append(($0, $1)) })
        }
        let noDialog = #"{"code":-32602,"message":"No dialog is showing"}"#
        let invalid = #"{"code":-32602,"message":"Invalid parameters"}"#
        precondition(!dialog() && !dialog(on: other) && answered.isEmpty)
        precondition(failure(command(handle, "Page.handleJavaScriptDialog", ["accept": true])) == noDialog)
        // The parameters are checked first, as in Chrome.
        precondition(failure(command(handle, "Page.handleJavaScriptDialog")) == invalid)
        precondition(failure(command(handle, "Page.enable")) == nil)
        events = []
        // dialogNotInterceptedWithoutAccess: the dialog of a page the extension may not see is the browser's to show.
        refused = [a.uniqueIdentifier]
        precondition(!dialog() && answered.isEmpty && events.isEmpty)
        refused = []
        precondition(dialog())
        let opening = events.last?.args[2] as? [String: Any]
        precondition(events.count == 1 && events[0].args[1] as? String == "Page.javascriptDialogOpening")
        precondition(opening?["url"] as? String == "https://a.test/" && opening?["message"] as? String == "Name?")
        precondition(opening?["type"] as? String == "prompt" && opening?["defaultPrompt"] as? String == "Bob")
        precondition(opening?["hasBrowserHandler"] as? Bool == true)
        // Without `accept` there is no answer, and the dialog waits for one.
        precondition(failure(command(handle, "Page.handleJavaScriptDialog", ["accept": "yes", "promptText": "Ada"])) == invalid)
        precondition(answered.isEmpty)
        precondition(failure(command(handle, "Page.handleJavaScriptDialog", ["accept": true, "promptText": "Ada"])) == nil)
        precondition(answered.count == 1 && answered[0].accept && answered[0].text == "Ada")
        let closed = events.last?.args[2] as? [String: Any]
        precondition(events.count == 2 && events[1].args[1] as? String == "Page.javascriptDialogClosed")
        precondition(closed?["result"] as? Bool == true && closed?["userInput"] as? String == "Ada")
        precondition(failure(command(handle, "Page.handleJavaScriptDialog", ["accept": true])) == noDialog)

        // commitAnnounced: a document the client may see is announced as Chrome announces it.
        events = []
        debugger.documentCommitted(tab, frame: ["id": "main", "url": "https://a.test/next"])
        let navigated = events.first?.args[2] as? [String: Any]
        precondition(events.count == 1 && events[0].args[1] as? String == "Page.frameNavigated", "\(events)")
        precondition(navigated?["type"] as? String == "Navigation" && object(navigated, "frame")?["url"] as? String == "https://a.test/next")
        precondition(debugger.isAttached(tab) && !debugger.isAttached(other))

        // navigationStartedForAccess: a navigation's destination is told only to a client that may drive it; one that may
        // not hears nothing of it, and the commit ends its session.
        events = []
        var destinations: [URL?] = []
        debugger.navigationStarted(tab, to: URL(string: "https://a.test/next?q=1"), loaderId: "L1") { url, _ in destinations.append(url); return true }
        let starting = events.first?.args[2] as? [String: Any]
        precondition(events.count == 1 && events[0].args[1] as? String == "Page.frameStartedNavigating", "\(events)")
        precondition(starting?["url"] as? String == "https://a.test/next?q=1" && starting?["loaderId"] as? String == "L1")
        precondition(starting?["frameId"] as? String == "main" && starting?["navigationType"] as? String == "differentDocument")
        events = []
        debugger.navigationStarted(tab, to: URL(string: "https://bank.test/?account=1"), loaderId: "L2") { url, _ in destinations.append(url); return false }
        precondition(events.isEmpty, "a destination the client may not drive was told: \(events)")
        precondition(destinations.map { $0?.host } == ["a.test", "bank.test"])

        // detachOnClose: the command in flight and the dialog waiting are answered, and the client told once.
        precondition(dialog())
        let inFlight = send("sendCommand", [handle, "Runtime.evaluate",
                                            ["expression": "new Promise(r => setTimeout(r, 300))", "awaitPromise": true]])
        spin(0.1) { false }
        events = []
        debugger.tabClosed(tab)
        debugger.tabClosed(tab)
        precondition(inFlight().count == 1 && failure(inFlight()[0]) == "Detached while handling command.")
        precondition(answered.count == 2 && !answered[1].accept && answered[1].text == nil)
        precondition(events.count == 1 && events[0].event == "debugger.onDetach" && events[0].context == a.uniqueIdentifier)
        precondition(events[0].args[0] as? String == handle && events[0].args[1] as? String == "target_closed")
        precondition(driven[tab] == [true, false])
        precondition(failure(command(handle, "Page.enable")) == "notAttached")
        // The page's own answer comes later and is dropped.
        spin(0.6) { false }
        precondition(inFlight().count == 1)
        // Detaching is no news to the extension that did it, as in Chrome; the tab is free again.
        precondition(failure(call("attach", [otherHandle, "1.3"])) == nil)
        precondition(failure(call("detach", [otherHandle])) == nil && driven[other] == [true, false] && events.count == 1)
        precondition(failure(call("detach", [otherHandle])) == "notAttached")

        // pageSeesCallerContext: the app gives the page as the calling extension may drive it.
        refused = [b.uniqueIdentifier]
        askedBy = []
        precondition(failure(call("attach", [handle, "1.3"], from: b)) == "noTab" && askedBy == [b.uniqueIdentifier])
        precondition(failure(call("attach", [handle, "1.3"])) == nil && askedBy.last == a.uniqueIdentifier)
        precondition(failure(command(handle, "Page.bringToFront")) == nil && askedBy.last == a.uniqueIdentifier)
        // A refused extension does not learn that another one is attached.
        precondition(failure(call("attach", [handle, "1.3"], from: b)) == "noTab")
        precondition(failure(call("detach", [handle])) == nil && driven[tab]?.suffix(2) == [true, false])
        refused = []

        // attachedListsOwnSessions: each extension is told of its own sessions only, and a detached one is gone.
        func attached(from context: WKWebExtensionContext = a) -> [String]? { (try? call("attached", [], from: context).get()) as? [String] }
        precondition(attached() == [] && attached(from: b) == [])
        precondition(failure(call("attach", [handle, "1.3"])) == nil)
        precondition(failure(call("attach", [otherHandle, "1.3"], from: b)) == nil)
        precondition(attached() == [handle] && attached(from: b) == [otherHandle])
        precondition(failure(call("detach", [handle])) == nil)
        precondition(attached() == [] && attached(from: b) == [otherHandle])
        precondition(failure(call("detach", [otherHandle], from: b)) == nil && attached(from: b) == [])

        // commitRefusedEndsSession: a document the client may not see ends the session at once, before a command still
        // running there can answer from it.
        precondition(failure(call("attach", [handle, "1.3"])) == nil)
        let running = send("sendCommand", [handle, "Runtime.evaluate",
                                           ["expression": "new Promise(r => setTimeout(r, 300))", "awaitPromise": true]])
        spin(0.1) { false }
        events = []
        refused = [a.uniqueIdentifier]
        debugger.documentCommitted(tab, frame: ["id": "main", "url": "https://elsewhere.test/"])
        precondition(!debugger.isAttached(tab) && running().count == 1 && failure(running()[0]) == "Detached while handling command.")
        precondition(events.count == 1 && events[0].event == "debugger.onDetach" && events[0].args[1] as? String == "target_closed")
        precondition(driven[tab]?.last == false)
        // A tab nobody debugs: nothing to tell.
        debugger.documentCommitted(other, frame: ["id": "main"])
        precondition(events.count == 1)
        refused = []
        spin(0.4) { false }
        precondition(running().count == 1)

        // contextUnloadDetaches: an extension that goes takes its sessions and probes along, and only its own.
        precondition(failure(call("attach", [handle, "1.3"])) == nil)
        precondition(failure(call("attach", [otherHandle, "1.3"], from: b)) == nil)
        let unloading = send("sendCommand", [handle, "Runtime.evaluate",
                                             ["expression": "new Promise(r => setTimeout(r, 300))", "awaitPromise": true]])
        let open = (try? call("beginProbe", []).get()) as? String ?? ""
        spin(0.1) { false }
        events = []
        debugger.contextUnloaded(a)
        precondition(unloading().count == 1 && failure(unloading()[0]) == "Detached while handling command.")
        precondition(driven[tab]?.last == false && driven[other]?.last == true)
        // Nothing is sent to an extension that is gone.
        precondition(events.isEmpty)
        debugger.sawTab(tab, in: a)
        precondition((try? call("endProbe", [open]).get()) as? String == nil)
        precondition(failure(command(otherHandle, "Page.enable", from: b)) == nil)
        precondition(failure(call("attach", [handle, "1.3"], from: b)) == nil)
        debugger.contextUnloaded(b)
        precondition(driven[tab]?.last == false && driven[other]?.last == false)
    }

    /// Which committed document a client may drive.
    @MainActor
    static func debuggerAccess() {
        typealias D = ExtensionCompatDebugger
        func url(_ text: String) -> URL { URL(string: text)! }
        let granted: Set = ["https://a.test/", "http://127.0.0.1:47911/page.html"]
        func drives(_ committed: String?, opener: Bool = false) -> Bool {
            D.mayDrive(committed.map(url), hasOpener: opener) { granted.contains($0.absoluteString) }
        }
        // blankPageWithoutOpenerAllowed: a blank page, or a view's initial empty document, of a tab no page opened, also
        // once a fragment was set in it.
        precondition(drives("about:blank") && drives(nil) && drives("about:blank#x"))
        // blankPageWithOpenerRefused: a page another page opened shares its opener's origin while it is blank.
        precondition(!drives("about:blank", opener: true) && !drives(nil, opener: true) && !drives("about:blank#x", opener: true))
        // Web pages the extension has host access to, whoever opened them; nothing else.
        precondition(drives("https://a.test/") && drives("https://a.test/", opener: true) && drives("http://127.0.0.1:47911/page.html"))
        for refused in ["https://b.test/", "about:blankx", "about:blank/x", "#about:blank", "about:srcdoc", "file:///etc/passwd", "nook://settings",
                        "webkit-extension://abc/page.html", "data:text/html,hi", "blob:https://a.test/1"] {
            precondition(!drives(refused), refused)
        }
    }

    /// inputKeepsFocusOfAnotherResponder: in the key window a driven page takes first responder only from
    /// the window, from nobody or from itself, unless the app's hook allows one other responder; elsewhere it takes it.
    @MainActor
    static func debuggerFocus() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let page = WKWebView(frame: .zero), other = WKWebView(frame: .zero), text = NSTextView(frame: .zero)
        var asked: [NSResponder] = []
        func takes(from responder: NSResponder?, key: Bool, allowing allowed: NSResponder? = nil) -> Bool {
            ExtensionCompatDebugger.pageMayTakeFirstResponder(page, from: responder, of: window, isKey: key) { responder, view in
                asked.append(responder)
                return responder === allowed && view === page
            }
        }
        // The person's field, or the other pane's page they type in, keeps the keyboard.
        precondition(!takes(from: text, key: true) && !takes(from: other, key: true))
        precondition(asked.count == 2 && asked[0] === text && asked[1] === other)
        precondition(takes(from: window, key: true) && takes(from: nil, key: true) && takes(from: page, key: true))
        // The hook may let the page take it from one responder it names.
        precondition(takes(from: other, key: true, allowing: other) && !takes(from: text, key: true, allowing: other))
        // A window that is not key gives it, without asking.
        asked = []
        precondition(takes(from: text, key: false) && takes(from: other, key: false) && asked.isEmpty)
    }

    /// Answers the page's alerts through the debugger, as the app's UI delegate does.
    @MainActor
    final class Alerts: NSObject, WKUIDelegate {
        var intercept: (String, @escaping () -> Void) -> Bool = { _, _ in false }
        var open = false
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            open = true
            let done = { [weak self] in self?.open = false; completionHandler() }
            if !intercept(message, done) { done() }
        }
    }

    /// A client's commands keep their order when it does not await them, as the extension's `type` sends its keys: input
    /// commands run one after another, anything else waits for the input before it only. A dialog, a session that ends
    /// and another tab's queue hold nothing back.
    @MainActor
    static func debuggerCommandOrder() {
        typealias Reply = Result<Any?, ExtensionCompatError>
        _ = NSApplication.shared
        let package = testExtension(["manifest_version": 3, "name": "Debugger", "version": "1.0",
                                     "background": ["service_worker": "sw.js"], "permissions": ["debugger"]])
        let a = WKWebExtensionContext(for: package)
        let debugger = ExtensionCompatDebugger(bridge: ExtensionCompatBridge())
        debugger.emit = { _, _, _ in }
        // Each page first responder of its own off-screen panel, as the app hosts a driven tab, so its keys type.
        var panels: [NSPanel] = []
        func page() -> WKWebView {
            let panel = NSPanel(contentRect: CGRect(x: -6000, y: -6000, width: 400, height: 300),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
            panel.contentView = web
            panel.orderBack(nil)
            web.loadHTMLString("""
                <input id=field><script>
                  window.log = [];
                  addEventListener('keydown', e => { log.push(e.key); const t = performance.now(); while (performance.now() - t < (window.busy || 0)); }, true);
                  window.ups = [];
                  addEventListener('keyup', e => ups.push(e.key), true);
                  addEventListener('mouseup', () => ups.push('mouse'), true);
                </script>
                """, baseURL: URL(string: "https://a.test/"))
            spin(10) { !web.isLoading }
            panel.makeFirstResponder(web)
            panels.append(panel)
            return web
        }
        let view = page(), second = page()
        let tab = UUID(), other = UUID()
        var views = [tab: view, other: second]
        debugger.page = { id, _ in views[id].map { DebuggerPage(webView: $0, bringToFront: {}, prepareInput: {}) } }
        let alerts = Alerts()
        view.uiDelegate = alerts
        alerts.intercept = { message, done in
            debugger.interceptDialog(tab, type: "alert", message: message, defaultPrompt: nil, url: "https://a.test/") { _, _ in done() }
        }

        /// Starts a command without awaiting it; what it answered so far.
        func send(_ itemID: UUID, _ method: String, _ params: [String: Any] = [:]) -> () -> [Reply] {
            var answers: [Reply] = []
            debugger.call("sendCommand", [itemID.uuidString, method, params], from: a) { answers.append($0) }
            return { answers }
        }
        func call(_ method: String, _ args: [Any]) -> Reply {
            var answers: [Reply] = []
            debugger.call(method, args, from: a) { answers.append($0) }
            spin(10) { !answers.isEmpty }
            return answers[0]
        }
        func value(_ answers: () -> [Reply]) -> Any? {
            spin(10) { !answers().isEmpty }
            return (((try? answers().first?.get()) as? [String: Any])?["result"] as? [String: Any])?["value"]
        }
        func evaluate(_ expression: String, in itemID: UUID = tab) -> Any? {
            value(send(itemID, "Runtime.evaluate", ["expression": expression, "returnByValue": true]))
        }
        func key(_ type: String, _ c: Character) -> [String: Any] {
            ["type": type, "key": String(c), "code": "Key" + c.uppercased(), "text": type == "keyUp" ? "" : String(c)]
        }
        func failure(_ reply: Reply?) -> String? {
            if case .failure(let error)? = reply { return error.message }
            return nil
        }
        /// What the page logged, read past the debugger.
        func logged(_ web: WKWebView) -> String {
            var text: String?
            web.evaluateJavaScript("log.join('')") { result, _ in text = result as? String ?? "?" }
            spin(5) { text != nil }
            return text ?? "?"
        }
        precondition(failure(call("attach", [tab.uuidString, "1.3"])) == nil && failure(call("attach", [other.uuidString, "1.3"])) == nil)

        // unawaitedInputKeepsOrder: a hundred key commands, one that throws among them, and inserted text, none awaited,
        // then an evaluation at once. A page slow to handle keys makes any overtaking show.
        _ = evaluate("field.value = ''; field.focus(); log.length = 0; window.busy = 3")
        let letters = Array(String(repeating: "abcdefghijklmnopqrstuvwxy", count: 2))
        var keys: [() -> [Reply]] = []
        for (i, c) in letters.enumerated() {
            keys.append(send(tab, "Input.dispatchKeyEvent", key("keyDown", c)))
            keys.append(send(tab, "Input.dispatchKeyEvent", key("keyUp", c)))
            if i == 20 { keys.append(send(tab, "Input.dispatchKeyEvent", ["type": "nope"])) }
        }
        let inserted = send(tab, "Input.insertText", ["text": "XYZ"])
        let read = evaluate("log.join('') + '|' + field.value") as? String
        let typed = String(letters)
        precondition(read == typed + "|" + typed + "XYZ", "the evaluation read \(read ?? "nil")")
        precondition(keys.allSatisfy { $0().count == 1 } && inserted().count == 1, "an input command was not answered before the evaluation")
        precondition(failure(keys[42]()[0]) == #"{"code":-32602,"message":"Invalid parameters"}"#, "\(keys[42]())")

        // otherCommandsDoNotQueue: two slow evaluations run side by side, and input does not wait for either.
        _ = evaluate("window.busy = 0")
        let started = Date()
        let slow = [1, 2].map { n in
            send(tab, "Runtime.evaluate", ["expression": "new Promise(r => setTimeout(() => r(\(n)), 400))", "awaitPromise": true, "returnByValue": true])
        }
        let quick = send(tab, "Input.insertText", ["text": "q"])
        spin(5) { !quick().isEmpty }
        precondition(slow.allSatisfy { $0().isEmpty }, "input waited for an evaluation")
        precondition(slow.map { value($0) as? Int } == [1, 2] && Date().timeIntervalSince(started) < 0.75,
                     "two evaluations ran one after the other: \(Date().timeIntervalSince(started)) s")

        // dialogCommandNeverWaits: while the page's alert waits for the client, input answers at once and goes nowhere,
        // and the dialog's answer waits for no queue.
        precondition(failure(call("sendCommand", [tab.uuidString, "Page.enable", [String: Any]()])) == nil)
        _ = evaluate("log.length = 0; ups.length = 0; setTimeout(() => alert('hi'), 0), 1")
        spin(5) { alerts.open }
        precondition(alerts.open, "the alert did not open")
        let blocked = Date()
        let during = (0..<5).map { _ in send(tab, "Input.dispatchKeyEvent", key("keyDown", "z")) }
        spin(5) { during.allSatisfy { !$0().isEmpty } }
        precondition(Date().timeIntervalSince(blocked) < 0.4, "input waited for a page its dialog blocks: \(Date().timeIntervalSince(blocked)) s")
        precondition(during.allSatisfy { failure($0().first) == nil })
        // A release still goes, unawaited, so the page is not left holding a key or a button down: it may have opened
        // the dialog from the press.
        let released = Date()
        let releases = [send(tab, "Input.dispatchKeyEvent", key("keyUp", "u")),
                        send(tab, "Input.dispatchMouseEvent", ["type": "mouseReleased", "x": 10, "y": 10, "button": "left", "clickCount": 1])]
        spin(5) { releases.allSatisfy { !$0().isEmpty } }
        precondition(Date().timeIntervalSince(released) < 0.3 && releases.allSatisfy { failure($0().first) == nil },
                     "a release waited for a page its dialog blocks: \(Date().timeIntervalSince(released)) s")
        let queuedBefore = (0..<3).map { _ in send(tab, "Input.dispatchKeyEvent", key("keyDown", "y")) }
        let closing = send(tab, "Page.handleJavaScriptDialog", ["accept": true])
        precondition(closing().count == 1 && failure(closing()[0]) == nil, "the dialog's answer waited")
        spin(5) { !alerts.open && queuedBefore.allSatisfy { !$0().isEmpty } }
        precondition(!logged(view).contains("z"), "a key sent while the dialog was open reached the page: \(logged(view))")
        var ups = ""
        spin(3) {
            view.evaluateJavaScript("ups.sort().join()") { result, _ in ups = result as? String ?? "" }
            return ups == "mouse,u"
        }
        precondition(ups == "mouse,u", "the releases sent while the dialog was open reached the page as \(ups)")

        // queuedInputAnsweredOnDetach: the session ending answers every queued command at once, and none of them runs.
        func queueThenEnd(_ end: () -> Void) {
            _ = evaluate("log.length = 0; window.busy = 100")
            let queued = (0..<10).map { _ in send(tab, "Input.dispatchKeyEvent", key("keyDown", "k")) }
            spin(0.15) { false }
            end()
            precondition(queued.allSatisfy { $0().count == 1 }, "a queued command was not answered when the session ended")
            precondition(queued.filter { failure($0()[0]) == "Detached while handling command." }.count >= 7, "\(queued.map { $0() })")
            spin(1.5) { false }
            let ran = logged(view).count
            precondition(ran <= 3, "\(ran) queued keys ran after the session ended")
            precondition(failure(call("attach", [tab.uuidString, "1.3"])) == nil)
        }
        queueThenEnd { precondition(failure(call("detach", [tab.uuidString])) == nil) }
        queueThenEnd { debugger.tabClosed(tab) }
        queueThenEnd { debugger.contextUnloaded(a) }

        // inputQueuePerTab: one tab's busy queue does not delay another tab's commands.
        precondition(failure(call("attach", [other.uuidString, "1.3"])) == nil)
        _ = evaluate("log.length = 0; window.busy = 200")
        let busy = (0..<4).map { _ in send(tab, "Input.dispatchKeyEvent", key("keyDown", "b")) }
        spin(0.05) { false }
        let elsewhere = Date()
        let there = send(other, "Input.insertText", ["text": "w"])
        spin(5) { !there().isEmpty }
        precondition(Date().timeIntervalSince(elsewhere) < 0.3 && busy.contains { $0().isEmpty },
                     "another tab's queue held this one back: \(Date().timeIntervalSince(elsewhere)) s")
        spin(5) { busy.allSatisfy { !$0().isEmpty } }
        _ = evaluate("window.busy = 0")
        debugger.contextUnloaded(a)
        views = [:]
        panels.forEach { $0.close() }
    }

    /// The CDP events a page's console lines and requests become.
    @MainActor
    static func debuggerCaptureEvents() {
        typealias D = ExtensionCompatDebugger
        let date = Date(timeIntervalSince1970: 1_000)
        func console(_ level: String, _ message: String, at location: String? = nil) -> (method: String, params: [String: Any])? {
            D.consoleEvent(level: level, message: message, location: location, date: date)
        }
        let log = console("log", "hello")
        let arg = (log?.params["args"] as? [[String: Any]])?.first
        precondition(log?.method == "Runtime.consoleAPICalled" && log?.params["type"] as? String == "log", "\(String(describing: log))")
        precondition(arg?["type"] as? String == "string" && arg?["value"] as? String == "hello")
        precondition(log?.params["executionContextId"] as? Int == 1 && log?.params["timestamp"] as? Double == 1_000_000)
        precondition(console("warn", "w")?.params["type"] as? String == "warning")
        for level in ["info", "error", "debug"] { precondition(console(level, "x")?.params["type"] as? String == level) }
        // Chrome reports a resource that failed to load elsewhere; Nook's own lines are not the page's.
        precondition(console("loadError", "img x") == nil && console("input", "1 + 1") == nil && console("result", "2") == nil)

        let thrown = console("uncaught", "Error: boom", at: "http://127.0.0.1:47911/page.html:12")
        let details = thrown?.params["exceptionDetails"] as? [String: Any]
        precondition(thrown?.method == "Runtime.exceptionThrown" && thrown?.params["timestamp"] as? Double == 1_000_000)
        precondition(details?["text"] as? String == "Uncaught" && details?["url"] as? String == "http://127.0.0.1:47911/page.html")
        precondition(details?["lineNumber"] as? Int == 11 && details?["columnNumber"] as? Int == 0, "\(String(describing: details))")
        precondition((details?["exception"] as? [String: Any])?["description"] as? String == "Error: boom")
        let rejected = console("unhandledRejection", "nope")?.params["exceptionDetails"] as? [String: Any]
        precondition(rejected?["text"] as? String == "Uncaught (in promise)" && rejected?["lineNumber"] as? Int == 0)

        func request(started: Bool, state: String, status: Int? = nil, type: String? = nil, error: String? = nil) -> [(method: String, params: [String: Any])] {
            D.requestEvents(id: "f1", kind: "fetch", method: "POST", url: "http://127.0.0.1:47911/ping", started: started, state: state,
                            status: status, contentType: type, error: error, timestamp: 5)
        }
        let sent = request(started: true, state: "pending")
        precondition(sent.map(\.method) == ["Network.requestWillBeSent"])
        precondition(sent[0].params["requestId"] as? String == "f1" && sent[0].params["type"] as? String == "Fetch")
        precondition((sent[0].params["request"] as? [String: Any])?["url"] as? String == "http://127.0.0.1:47911/ping")
        precondition((sent[0].params["request"] as? [String: Any])?["method"] as? String == "POST" && sent[0].params["timestamp"] as? Double == 5)
        let received = request(started: false, state: "done", status: 201, type: "application/json; charset=utf-8")
        let response = received.first?.params["response"] as? [String: Any]
        precondition(received.map(\.method) == ["Network.responseReceived"] && received[0].params["requestId"] as? String == "f1")
        precondition(response?["status"] as? Int == 201 && response?["mimeType"] as? String == "application/json")
        precondition(response?["url"] as? String == "http://127.0.0.1:47911/ping")
        // A Resource Timing row is reported done at once: both events.
        precondition(request(started: true, state: "done", status: 200).map(\.method) == ["Network.requestWillBeSent", "Network.responseReceived"])
        let failed = request(started: false, state: "failed", error: "TypeError: Load failed")
        precondition(failed.map(\.method) == ["Network.loadingFailed"] && failed[0].params["errorText"] as? String == "TypeError: Load failed")
        precondition(D.requestEvents(id: "r1", kind: "img", method: "GET", url: "https://a.test/x.png", started: true, state: "pending",
                                     status: nil, contentType: nil, error: nil, timestamp: 0)[0].params["type"] as? String == "Image")
    }

    /// `tabGroups`: the groups Nook keeps for each extension, their members, and the events that tell the extension.
    @MainActor
    static func tabGroups() {
        typealias Reply = Result<Any?, ExtensionCompatError>
        let package = testExtension(["manifest_version": 3, "name": "Groups", "version": "1.0",
                                     "background": ["service_worker": "sw.js"], "permissions": ["tabGroups"]])
        let a = WKWebExtensionContext(for: package), b = WKWebExtensionContext(for: package)
        let groups = ExtensionCompatTabGroups(bridge: ExtensionCompatBridge())
        precondition(groups.name == "tabGroups" && groups.permission == "tabGroups")
        var events: [(event: String, args: [Any], context: String)] = []
        groups.emit = { events.append(($0, $1, $2.uniqueIdentifier)) }

        func call(_ method: String, _ args: [Any], from context: WKWebExtensionContext = a) -> Reply {
            var answers: [Reply] = []
            groups.call(method, args, from: context) { answers.append($0) }
            precondition(answers.count == 1, "\(method) \(args): \(answers.count) answers")
            return answers[0]
        }
        func value(_ method: String, _ args: [Any], from context: WKWebExtensionContext = a) -> Any? {
            try? call(method, args, from: context).get()
        }
        func failure(_ reply: Reply) -> String? {
            if case .failure(let error) = reply { return error.message }
            return nil
        }
        func group(_ id: Int, from context: WKWebExtensionContext = a) -> [String: Any]? {
            value("get", [id], from: context) as? [String: Any]
        }
        func ids(_ found: Any?) -> [Int]? { (found as? [[String: Any]])?.compactMap { $0["id"] as? Int } }
        func names() -> [String] { events.map(\.event) }
        func took() -> [(event: String, args: [Any], context: String)] { defer { events = [] }; return events }

        // groupCreateAndGet: a new group has Chrome's defaults and the window the shim names; ids start at 1.
        precondition(value("group", [["tabIds": [7], "windowId": 1]]) as? Int == 1)
        let first = group(1)
        precondition(first?["id"] as? Int == 1 && first?["title"] as? String == "" && first?["color"] as? String == "grey")
        precondition(first?["collapsed"] as? Bool == false && first?["windowId"] as? Int == 1)
        let created = took()
        precondition(created.map(\.event) == ["tabGroups.onCreated", "tabGroups.memberChanged"], "\(created.map(\.event))")
        precondition((created[0].args.first as? [String: Any])?["id"] as? Int == 1 && created[0].context == a.uniqueIdentifier)
        precondition(created[1].args as? [Int] == [7, 1])
        precondition(value("groupsOf", [[7, 8, 7]]) as? [Int] == [1, -1, 1])
        precondition(value("members", [1]) as? [Int] == [7])

        // groupIntoExistingMovesTab: a tab leaves the group it was in, and a group left empty goes.
        precondition(value("group", [["tabIds": [8], "windowId": 1]]) as? Int == 2)
        _ = took()
        precondition(value("group", [["tabIds": [7, 8], "groupId": 2, "windowId": 5]]) as? Int == 2)
        let moved = took()
        // Tab 8 was in group 2 already: nothing to tell of it.
        precondition(moved.map(\.event) == ["tabGroups.memberChanged", "tabGroups.onRemoved"], "\(moved.map(\.event))")
        precondition(moved[0].args as? [Int] == [7, 2] && (moved[1].args.first as? [String: Any])?["id"] as? Int == 1)
        precondition(group(1) == nil && value("members", [2]) as? [Int] == [7, 8])
        // An existing group keeps its window.
        precondition(group(2)?["windowId"] as? Int == 1)

        // unknownGroupRejected: with Chrome's words, and nothing changes.
        precondition(failure(call("group", [["tabIds": [9], "groupId": 99, "windowId": 1]])) == "No group with id: 99.")
        precondition(failure(call("get", [1])) == "No group with id: 1.")
        precondition(failure(call("update", [99, ["title": "x"]])) == "No group with id: 99.")
        precondition(failure(call("move", [99, ["index": 0]])) == "No group with id: 99.")
        precondition(failure(call("group", [["tabIds": [], "windowId": 1]])) != nil)
        precondition(events.isEmpty && value("groupsOf", [[9]]) as? [Int] == [-1] && value("members", [99]) as? [Int] == [])

        // ungroupRemovesEmptyGroup: each tab leaves; a tab in no group is no news.
        precondition(failure(call("ungroup", [[8]])) == nil)
        precondition(names() == ["tabGroups.memberChanged"] && took()[0].args as? [Int] == [8, -1])
        precondition(group(2) != nil)
        precondition(failure(call("ungroup", [[7, 42]])) == nil)
        let ungrouped = took()
        precondition(ungrouped.map(\.event) == ["tabGroups.memberChanged", "tabGroups.onRemoved"])
        precondition(ungrouped[0].args as? [Int] == [7, -1] && group(2) == nil && value("groupsOf", [[7, 8]]) as? [Int] == [-1, -1])

        // updateFiresOnceWhenChanged: ids are never reused, and an update that changes nothing tells nothing.
        precondition(value("group", [["tabIds": [10, 11], "windowId": 1]]) as? Int == 3)
        _ = took()
        let renamed = value("update", [3, ["title": "Claude", "color": "orange", "collapsed": false]]) as? [String: Any]
        precondition(renamed?["title"] as? String == "Claude" && renamed?["color"] as? String == "orange" && renamed?["id"] as? Int == 3)
        let updated = took()
        precondition(updated.map(\.event) == ["tabGroups.onUpdated"] && (updated[0].args.first as? [String: Any])?["title"] as? String == "Claude")
        precondition(value("update", [3, ["title": "Claude", "color": "orange"]]) as? [String: Any] != nil)
        precondition(value("update", [3, [String: Any]()]) as? [String: Any] != nil && events.isEmpty)
        // move answers the group as it is, and says it moved.
        precondition((value("move", [3, ["index": 0]]) as? [String: Any])?["title"] as? String == "Claude")
        precondition(names() == ["tabGroups.onMoved"] && group(3)?["windowId"] as? Int == 1)
        _ = took()

        // queryFilters: every key given must match.
        precondition(value("group", [["tabIds": [12], "windowId": 2]]) as? Int == 4)
        precondition(value("update", [4, ["collapsed": true]]) != nil)
        _ = took()
        precondition(ids(value("query", [[String: Any]()])) == [3, 4])
        precondition(ids(value("query", [["windowId": 1]])) == [3])
        precondition(ids(value("query", [["title": "Claude"]])) == [3])
        // The title as a pattern, as Chrome matches it: `*` any run, `?` one character, a backslash for a plain one.
        precondition(ids(value("query", [["title": "Cl*"]])) == [3])
        precondition(ids(value("query", [["title": "Cl?ude"]])) == [3] && ids(value("query", [["title": "*"]])) == [3, 4])
        precondition(ids(value("query", [["title": "cl*"]])) == [] && ids(value("query", [["title": "Cl\\*"]])) == [])
        precondition(ids(value("query", [["title": ""]])) == [4] && ids(value("query", [["title": 3]])) == [])
        // A lone backslash at the end is a plain one: no group here ends with one.
        precondition(ids(value("query", [["title": "C:\\"]])) == [])
        func matches(_ title: String, _ pattern: String) -> Bool { ExtensionCompatTabGroups.title(title, matches: pattern) }
        precondition(matches("Claude", "Cl*") && matches("Claude", "C?aude") && !matches("Claude", "C?ude"))
        precondition(matches("Claude", "*") && matches("", "*") && matches("", "") && !matches("Claude", ""))
        precondition(matches("5*", "5\\*") && !matches("55", "5\\*") && matches("a?b", "a\\?b") && !matches("axb", "a\\?b"))
        precondition(matches("C:\\", "C:\\") && !matches("C:", "C:\\") && !matches("C:x", "C:\\") && matches("a\\b", "a\\\\b"))
        precondition(matches("[a](b).c", "[a](b).c") && !matches("xa", "[a]") && !matches("abc", "a.c") && !matches("ab", "(ab)"))
        precondition(matches("Team \u{1F680}", "Team ?") && !matches("claude", "Cl*") && matches("abcbc", "*bc") && !matches("ab", "a*c"))
        // Many stars against a long title that does not match: the last-star backtracking keeps it prompt.
        let long = String(repeating: "a", count: 2_000), started = Date()
        precondition(!matches(long, "*a*a*a*a*b") && matches(long + "b", "*a*a*a*a*b"))
        precondition(Date().timeIntervalSince(started) < 0.1, "\(Date().timeIntervalSince(started)) s for two long titles")
        precondition(ids(value("query", [["collapsed": true]])) == [4])
        precondition(ids(value("query", [["color": "orange", "windowId": 2]])) == [])
        precondition(ids(value("query", [["color": "grey", "collapsed": true, "windowId": 2]])) == [4])

        // tabClosedLeavesGroup: a closed tab is no update, but the group it empties goes.
        precondition(failure(call("tabClosed", [12])) == nil)
        let closed = took()
        precondition(closed.map(\.event) == ["tabGroups.onRemoved"] && (closed[0].args.first as? [String: Any])?["id"] as? Int == 4)
        precondition(failure(call("tabClosed", [10])) == nil && events.isEmpty && value("members", [3]) as? [Int] == [11])
        precondition(failure(call("tabClosed", [10])) == nil && failure(call("tabClosed", [99])) == nil && events.isEmpty)

        // statePerExtension: another extension sees none of these groups, and its own are its own.
        precondition(ids(value("query", [[String: Any]()], from: b)) == [] && group(3, from: b) == nil)
        precondition(value("groupsOf", [[11]], from: b) as? [Int] == [-1])
        precondition(value("group", [["tabIds": [11], "windowId": 1]], from: b) as? Int == 5)
        precondition(took().allSatisfy { $0.context == b.uniqueIdentifier })
        precondition(value("groupsOf", [[11]]) as? [Int] == [3] && value("groupsOf", [[11]], from: b) as? [Int] == [5])
        precondition(failure(call("update", [5, ["title": "theirs"]])) == "No group with id: 5.")
        precondition(failure(call("ungroup", [[11]], from: b)) == nil && group(3)?["title"] as? String == "Claude")
        _ = took()

        // membershipsListsOwnTabs: an extension's grouped tabs by id, its own only; a tab that leaves is gone from it.
        precondition(value("group", [["tabIds": [30, 31], "windowId": 1]], from: b) as? Int == 6)
        precondition(value("memberships", []) as? [String: Int] == ["11": 3])
        precondition(value("memberships", [], from: b) as? [String: Int] == ["30": 6, "31": 6])
        precondition(failure(call("ungroup", [[30]], from: b)) == nil)
        precondition(value("memberships", [], from: b) as? [String: Int] == ["31": 6])
        _ = took()

        // unloadForgets: an extension that goes takes its groups along, silently, and only its own.
        precondition(value("group", [["tabIds": [20], "windowId": 1]], from: b) as? Int == 7)
        _ = took()
        groups.contextUnloaded(a)
        precondition(events.isEmpty)
        precondition(ids(value("query", [[String: Any]()])) == [] && value("groupsOf", [[11]]) as? [Int] == [-1])
        precondition(value("memberships", []) as? [String: Int] == [:])
        precondition(ids(value("query", [[String: Any]()], from: b)) == [6, 7])
        precondition(value("group", [["tabIds": [11], "windowId": 1]]) as? Int == 8)
        groups.contextUnloaded(b)
        precondition(ids(value("query", [[String: Any]()], from: b)) == [])
    }

    // MARK: - WebSocket

    /// A WebSocket server on 127.0.0.1 that records what it saw. It echoes each message. `close <code> <reason>` makes it
    /// send `last` 50 times, then close with that code. It answers the last protocol a client asks for.
    final class SocketServer {
        final class Seen: @unchecked Sendable {
            var origin: String?
            var userAgent: String?
            var cookie: String?
            var protocols: [String] = []
            var connections = 0
            /// The close frames clients sent, as `code reason`.
            var closes: [String] = []
            var binary: [Int] = []
        }
        let seen = Seen()
        let listener: NWListener
        var port: UInt16 { listener.port!.rawValue }

        @MainActor
        init() {
            let ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            ws.maximumMessageSize = 64 << 20
            let seen = seen
            ws.setClientRequestHandler(.main) { protocols, headers in
                seen.origin = headers.first { $0.name.lowercased() == "origin" }?.value
                seen.userAgent = headers.first { $0.name.lowercased() == "user-agent" }?.value
                seen.cookie = headers.first { $0.name.lowercased() == "cookie" }?.value
                // Network splits the header at commas and keeps the spaces.
                seen.protocols = protocols.map { $0.trimmingCharacters(in: .whitespaces) }
                return NWProtocolWebSocket.Response(status: .accept, subprotocol: seen.protocols.last)
            }
            let parameters = NWParameters.tcp
            parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try! NWListener(using: parameters)
            listener.newConnectionHandler = { connection in
                seen.connections += 1
                connection.start(queue: .main)
                Self.serve(connection, seen)
            }
            listener.start(queue: .main)
            ExtensionCompatBridgeCheck.spin(5) { self.listener.state == .ready }
            precondition(listener.state == .ready, "no local WebSocket server")
        }

        static func serve(_ connection: NWConnection, _ seen: Seen) {
            connection.receiveMessage { data, context, _, error in
                guard error == nil, let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                else { return }
                let body = data ?? Data()
                switch meta.opcode {
                case .close:
                    seen.closes.append("\(code(meta.closeCode)) \(String(decoding: body, as: UTF8.self))")
                    return
                case .text where String(decoding: body, as: UTF8.self).hasPrefix("close "):
                    let words = String(decoding: body, as: UTF8.self).split(separator: " ", maxSplits: 2).map(String.init)
                    for _ in 0 ..< 50 { send(connection, .text, Data("last".utf8)) }
                    let close = NWProtocolWebSocket.Metadata(opcode: .close)
                    let number = UInt16(words[1])!
                    close.closeCode = number >= 4000 ? .privateCode(number) : number >= 3000 ? .applicationCode(number)
                        : .protocolCode(NWProtocolWebSocket.CloseCode.Defined(rawValue: number)!)
                    connection.send(content: Data((words.count > 2 ? words[2] : "").utf8),
                                    contentContext: .init(identifier: "close", metadata: [close]), isComplete: true, completion: .contentProcessed { _ in })
                case .binary:
                    seen.binary.append(body.count)
                    send(connection, .binary, body)
                default:
                    send(connection, meta.opcode, body)
                }
                serve(connection, seen)
            }
        }

        static func send(_ connection: NWConnection, _ opcode: NWProtocolWebSocket.Opcode, _ data: Data) {
            connection.send(content: data, contentContext: .init(identifier: "message", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)]),
                            isComplete: true, completion: .contentProcessed { _ in })
        }

        static func code(_ code: NWProtocolWebSocket.CloseCode) -> Int {
            switch code {
            case .protocolCode(let defined): return Int(defined.rawValue)
            case .applicationCode(let value), .privateCode(let value): return Int(value)
            @unknown default: return -1
            }
        }
    }

    /// The worker's end of one socket's port: what Nook posted, and whether Nook ended the port.
    @MainActor
    final class SocketPort {
        var posted: [[String: Any]] = []
        var ended = false
        var socket: ExtensionCompatWebSocket.Socket!
        var opened: String? { posted.lazy.compactMap { ($0["opened"] as? [String: Any])?["protocol"] as? String }.first }
        /// `code reason clean`, once Nook said the socket closed.
        var closed: String? {
            posted.lazy.compactMap { $0["closed"] as? [String: Any] }.first.map {
                "\(($0["code"] as? Int) ?? -1) \(($0["reason"] as? String) ?? "?") \(($0["wasClean"] as? Bool).map { $0 ? "clean" : "unclean" } ?? "?")"
            }
        }
        /// The messages that came in, `text …` or `data <base64>`, in order.
        var messages: [String] {
            posted.compactMap { m in (m["text"] as? String).map { "text " + $0 } ?? (m["data"] as? String).map { "data " + $0 } }
        }
        var sent: [Int] { posted.compactMap { $0["sent"] as? Int } }
    }

    /// Opens a socket the way the bridge does for a port whose first message is `{socket: {url, protocols}}`.
    @MainActor
    static func openSocket(_ sockets: ExtensionCompatWebSocket, _ url: String, protocols: [String] = [],
                           context: WKWebExtensionContext) -> SocketPort {
        let port = SocketPort()
        port.socket = sockets.open(["url": url, "protocols": protocols], for: context,
                                   post: { [weak port] in port?.posted.append($0) },
                                   end: { [weak port] last in
                                       if let last { port?.posted.append(last) }
                                       port?.ended = true
                                   })
        return port
    }

    @MainActor
    static func socketHarness(id: String = "abcdefghijklmnopabcdefghijklmnop") -> (SocketServer, ExtensionCompatWebSocket, WKWebExtensionContext) {
        let context = WKWebExtensionContext(for: testExtension(["manifest_version": 3, "name": "Socket", "version": "1.0",
                                                                "background": ["service_worker": "sw.js"]]))
        context.uniqueIdentifier = id
        return (SocketServer(), ExtensionCompatWebSocket(), context)
    }

    /// Text and binary go out and come back in order, each counted as it leaves. Nothing of the address but its
    /// origin reaches the log: its path names an account in the Claude extension, and its query may hold a token.
    @MainActor
    static func socketEchoesTextAndBinary() {
        let (server, sockets, context) = socketHarness()
        var lines: [String] = []
        sockets.log = { lines.append($0) }
        let port = openSocket(sockets, "ws://127.0.0.1:\(server.port)/chrome/account-secret?token=query-secret", context: context)
        spin(5) { port.opened != nil }
        precondition(port.opened == "" && port.closed == nil, "\(port.posted)")
        let bytes = Data([0, 1, 2, 255, 128])
        port.socket.receive(["text": "héllo"])
        port.socket.receive(["data": bytes.base64EncodedString()])
        port.socket.receive(["text": "again"])
        spin(5) { port.messages.count == 3 && port.sent.count == 3 }
        precondition(port.messages == ["text héllo", "data " + bytes.base64EncodedString(), "text again"], "\(port.messages)")
        // Bytes, as the shim counted them into bufferedAmount: "héllo" is six in UTF-8.
        precondition(port.sent == [6, 5, 5], "\(port.sent)")
        precondition(server.seen.binary == [5])
        port.socket.receive(["close": ["code": 1000]])
        spin(5) { port.ended }
        precondition(port.closed == "1000  clean" && port.ended, "\(port.posted)")
        precondition(!lines.isEmpty && lines.allSatisfy { !$0.contains("secret") && !$0.contains("chrome/") && !$0.contains("héllo") }, "\(lines)")
    }

    /// Close codes cross unchanged both ways, the 3000–4999 range included, and a reason with them. A message the
    /// server sent before its close frame arrives before `closed`.
    @MainActor
    static func socketCarriesCloseCodes() {
        let (server, sockets, context) = socketHarness()
        let url = "ws://127.0.0.1:\(server.port)/"

        let normal = openSocket(sockets, url, context: context)
        spin(5) { normal.opened != nil }
        normal.socket.receive(["close": ["code": 1000, "reason": "done"]])
        spin(5) { normal.ended }
        precondition(server.seen.closes == ["1000 done"], "\(server.seen.closes)")
        precondition(normal.closed == "1000 done clean", "\(normal.posted)")

        let fromServer = openSocket(sockets, url, context: context)
        spin(5) { fromServer.opened != nil }
        fromServer.socket.receive(["text": "close 4001 server bye"])
        spin(5) { fromServer.ended }
        precondition(fromServer.messages == Array(repeating: "text last", count: 50) && fromServer.closed == "4001 server bye clean",
                     "\(fromServer.messages.count) \(fromServer.closed ?? "open")")
        precondition(fromServer.posted.last?["closed"] != nil)

        let fromClient = openSocket(sockets, url, context: context)
        spin(5) { fromClient.opened != nil }
        fromClient.socket.receive(["close": ["code": 3999, "reason": "client bye"]])
        spin(5) { fromClient.ended }
        precondition(server.seen.closes.last == "3999 client bye", "\(server.seen.closes)")
        precondition(fromClient.closed == "3999 client bye clean", "\(fromClient.posted)")
    }

    /// The handshake carries the extension's origin, the browser's user agent and the protocols asked for, and no cookie.
    /// The origin is the Chrome one only for an extension whose Chrome id a store proved; any other sends its own
    /// WebKit origin, as WebKit would.
    @MainActor
    static func socketSendsOriginAndProtocol() {
        let (server, sockets, context) = socketHarness(id: "fcoeoabgfenejglbffodgkkbkcdhcgfn")
        sockets.userAgent = "Mozilla/5.0 NookCheck"
        var asked: [String] = []
        sockets.chromeIDVerified = { asked.append($0.uniqueIdentifier); return true }
        let port = openSocket(sockets, "ws://127.0.0.1:\(server.port)/", protocols: ["chat", "superchat"], context: context)
        spin(5) { port.opened != nil }
        precondition(server.seen.origin == "chrome-extension://fcoeoabgfenejglbffodgkkbkcdhcgfn", "\(server.seen.origin ?? "none")")
        precondition(asked == ["fcoeoabgfenejglbffodgkkbkcdhcgfn"])
        precondition(server.seen.userAgent == "Mozilla/5.0 NookCheck", "\(server.seen.userAgent ?? "none")")
        precondition(server.seen.protocols == ["chat", "superchat"] && server.seen.cookie == nil, "\(server.seen.protocols)")
        precondition(port.opened == "superchat", "\(port.posted)")
        port.socket.receive(["close": [String: Any]()])
        spin(5) { port.ended }

        // A Chrome-format id no store proved (a sideload can copy a store build's key) is only a claim.
        sockets.chromeIDVerified = { _ in false }
        let claimed = openSocket(sockets, "ws://127.0.0.1:\(server.port)/", context: context)
        spin(5) { claimed.opened != nil }
        let own = context.baseURL
        precondition(own.scheme == "webkit-extension" && server.seen.origin == "webkit-extension://\(own.host ?? "?")",
                     "\(server.seen.origin ?? "none") \(own)")
        claimed.socket.receive(["close": [String: Any]()])
        spin(5) { claimed.ended }
    }

    /// A port that goes (the worker stopped) closes its connection with 1001 and posts nothing more; so does the
    /// extension unloading, which ends the port too.
    @MainActor
    static func socketPortGoneClosesConnection() {
        let (server, sockets, context) = socketHarness()
        let url = "ws://127.0.0.1:\(server.port)/"
        let port = openSocket(sockets, url, context: context)
        spin(5) { port.opened != nil }
        let before = port.posted.count
        port.socket.portGone()
        spin(5) { !server.seen.closes.isEmpty }
        precondition(server.seen.closes == ["1001 "], "\(server.seen.closes)")
        spin(0.5) { false }
        precondition(port.posted.count == before && !port.ended, "\(port.posted)")
        // The worker sends after its port went: nothing happens.
        port.socket.receive(["text": "late"])

        let connecting = openSocket(sockets, url, context: context), open = openSocket(sockets, url, context: context)
        spin(5) { open.opened != nil }
        sockets.contextUnloaded(context)
        precondition(open.ended && connecting.ended && open.closed == nil && connecting.closed == nil, "\(open.posted)")
        spin(5) { server.seen.closes.count >= 2 }
        precondition(server.seen.closes.dropFirst().allSatisfy { $0 == "1001 " }, "\(server.seen.closes)")
    }

    /// A connection that fails ends as a dropped one does, and so does an address Nook refuses and a close before the
    /// socket opened.
    @MainActor
    static func socketRefusedConnection() {
        let (server, sockets, context) = socketHarness()
        // Nothing listens on port 1.
        let refused = openSocket(sockets, "ws://127.0.0.1:1/", context: context)
        spin(10) { refused.ended }
        precondition(refused.closed == "1006  unclean" && refused.ended, "\(refused.posted)")
        // ws: reaches this machine only; a request without an address or with another scheme is refused at once.
        for request: Any in [["url": "ws://192.0.2.1/"], ["url": "https://127.0.0.1/"], ["url": "nonsense"], ["protocols": []], "x"] {
            let port = SocketPort()
            port.socket = sockets.open(request, for: context, post: { [weak port] in port?.posted.append($0) },
                                       end: { [weak port] last in
                                           if let last { port?.posted.append(last) }
                                           port?.ended = true
                                       })
            precondition(port.ended && port.closed == "1006  unclean", "\(request) \(port.posted)")
        }
        let early = openSocket(sockets, "ws://127.0.0.1:\(server.port)/", context: context)
        early.socket.receive(["close": ["code": 1000]])
        spin(5) { early.ended }
        precondition(early.closed == "1006  unclean" && early.opened == nil, "\(early.posted)")
    }

    /// A handshake answered with a redirect fails as a browser's does, and the target hears nothing: otherwise a server the
    /// policy allows could move the socket, and the worker's next message, anywhere.
    @MainActor
    static func socketRefusesRedirect() {
        let (target, sockets, context) = socketHarness()
        for status in ["302 Found", "307 Temporary Redirect"] {
            let to = target.port
            let (mover, at) = localServer { _ in
                "HTTP/1.1 \(status)\r\nLocation: ws://127.0.0.1:\(to)/elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            let port = openSocket(sockets, "ws://127.0.0.1:\(at)/", context: context)
            spin(10) { port.ended || port.opened != nil }
            spin(0.5) { false }
            precondition(port.opened == nil && port.closed == "1006  unclean" && target.seen.connections == 0,
                         "\(status): \(port.posted), target saw \(target.seen.connections)")
            mover.cancel()
        }
    }

    /// 8 MB each way, well under the 64 MB a message may hold.
    @MainActor
    static func socketLargeMessage() {
        let (server, sockets, context) = socketHarness()
        let port = openSocket(sockets, "ws://127.0.0.1:\(server.port)/", context: context)
        spin(5) { port.opened != nil }
        let big = Data((0 ..< 8 << 20).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        port.socket.receive(["data": big.base64EncodedString()])
        spin(20) { !port.messages.isEmpty }
        precondition(server.seen.binary == [8 << 20], "\(server.seen.binary)")
        precondition(port.messages.first.flatMap { Data(base64Encoded: String($0.dropFirst(5))) } == big)
        precondition(port.sent == [8 << 20])
        port.socket.receive(["close": ["code": 1000]])
        spin(5) { port.ended }
    }

    /// A message larger than Nook takes in is not sent either: the connection closes with 1009, as a server closes it for
    /// one too large. With the last socket gone the URLSession goes too, and the next socket gets a new one.
    @MainActor
    static func socketTooLargeAndSessionGone() {
        let (server, sockets, context) = socketHarness()
        sockets.maximumMessageSize = 1024
        let port = openSocket(sockets, "ws://127.0.0.1:\(server.port)/", context: context)
        spin(5) { port.opened != nil }
        precondition(sockets.session != nil)
        port.socket.receive(["data": Data(count: 1024).base64EncodedString()])
        spin(5) { port.sent.count == 1 }
        port.socket.receive(["data": Data(count: 1025).base64EncodedString()])
        spin(5) { port.ended }
        precondition(port.closed == "1009  clean" && port.sent == [1024], "\(port.posted)")
        precondition(server.seen.binary == [1024], "\(server.seen.binary)")
        precondition(sockets.session == nil, "the URLSession outlived the last socket")
        let again = openSocket(sockets, "ws://127.0.0.1:\(server.port)/", context: context)
        spin(5) { again.opened != nil }
        precondition(again.opened != nil && sockets.session != nil)
        sockets.contextUnloaded(context)
        precondition(sockets.session == nil)
    }

    /// A callback of a task of the session the last socket ended, coming after the next socket's new session made a task
    /// of the same id (an id is unique only within its session), reaches no socket: the new one opens as it would.
    @MainActor
    static func socketLateCallbackOfAnEndedSession() {
        let (server, sockets, context) = socketHarness()
        let url = "ws://127.0.0.1:\(server.port)/"
        let first = openSocket(sockets, url, context: context)
        spin(5) { first.opened != nil }
        let ended = sockets.session!, delegate = ended.delegate as! URLSessionWebSocketDelegate
        var tasks: [URLSessionTask] = []
        Task { tasks = await ended.allTasks }
        spin(5) { !tasks.isEmpty }
        let late = tasks[0] as! URLSessionWebSocketTask
        first.socket.receive(["close": ["code": 1000]])
        spin(5) { first.ended }
        precondition(sockets.session == nil, "the first session was not ended")
        let second = openSocket(sockets, url, context: context)
        delegate.urlSession?(ended, webSocketTask: late, didOpenWithProtocol: "late")
        spin(5) { second.opened != nil }
        let next = sockets.session!
        Task { tasks = await next.allTasks }
        spin(5) { tasks.first !== late }
        precondition(tasks.first?.taskIdentifier == late.taskIdentifier, "ids \(late.taskIdentifier) and \(tasks.first?.taskIdentifier ?? -1)")
        precondition(second.opened == "" && second.posted.count == 1, "the new socket heard the old task: \(second.posted)")
        sockets.contextUnloaded(context)
    }

    /// 64 open sockets per extension: the next one fails as a dropped connection does, and one that closes makes room.
    @MainActor
    static func socketLimit() {
        let (server, sockets, context) = socketHarness()
        let url = "ws://127.0.0.1:\(server.port)/"
        let open = (0 ..< 64).map { _ in openSocket(sockets, url, context: context) }
        spin(10) { open.allSatisfy { $0.opened != nil } }
        precondition(open.allSatisfy { $0.opened != nil && !$0.ended })
        let extra = openSocket(sockets, url, context: context)
        precondition(extra.ended && extra.closed == "1006  unclean", "\(extra.posted)")
        // Another extension has its own 64.
        let (_, _, other) = socketHarness(id: "bcdefghijklmnopabcdefghijklmnopa")
        let theirs = openSocket(sockets, url, context: other)
        spin(5) { theirs.opened != nil }
        precondition(theirs.opened != nil)
        open[0].socket.receive(["close": ["code": 1000]])
        spin(5) { open[0].ended }
        let again = openSocket(sockets, url, context: context)
        spin(5) { again.opened != nil }
        precondition(again.opened != nil && !again.ended)
        sockets.contextUnloaded(context)
        sockets.contextUnloaded(other)
    }

    // MARK: - chrome.downloads

    /// A downloads class that saves into a temporary folder of its own, an extension for it, and what it told.
    @MainActor
    final class DownloadsHarness {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-downloads-check-\(UUID().uuidString)", isDirectory: true)
        let api: ExtensionCompatDownloads
        let context: WKWebExtensionContext
        /// Each answer and each event, in the order they came.
        var log: [String] = []
        var events: [(event: String, args: [Any], context: String)] = []
        var saved: [(file: URL, size: Int64, source: String?)] = []

        init() {
            api = ExtensionCompatDownloads(bridge: ExtensionCompatBridge())
            context = WKWebExtensionContext(for: ExtensionCompatBridgeCheck.testExtension([
                "manifest_version": 3, "name": "Downloads", "version": "1.0", "background": ["service_worker": "sw.js"],
                "permissions": ["downloads"]]))
            api.folder = { [folder] in folder }
            api.emit = { [unowned self] event, args, context in
                self.events.append((event, args, context.uniqueIdentifier))
                self.log.append(event)
            }
            api.saved = { [unowned self] file, source, size, _ in self.saved.append((file, size, source?.absoluteString)) }
        }

        /// The one answer to a call, waited for while Nook reads or fetches.
        func call(_ method: String, _ args: [Any], from caller: WKWebExtensionContext? = nil) -> Result<Any?, ExtensionCompatError> {
            var answers: [Result<Any?, ExtensionCompatError>] = []
            api.call(method, args, from: caller ?? context) { answers.append($0); self.log.append("answer") }
            ExtensionCompatBridgeCheck.spin(20) { !answers.isEmpty }
            precondition(answers.count == 1, "\(method) \(args.count): \(answers.count) answers")
            return answers[0]
        }
        func value(_ method: String, _ args: [Any], from caller: WKWebExtensionContext? = nil) -> Any? {
            try? call(method, args, from: caller).get()
        }
        func failure(_ reply: Result<Any?, ExtensionCompatError>) -> String? {
            if case .failure(let error) = reply { return error.message }
            return nil
        }
        func download(_ options: [String: Any]) -> Int? { value("download", [options]) as? Int }
        func item(_ id: Int) -> [String: Any]? { (value("search", [["id": id]]) as? [[String: Any]])?.first }
        func file(_ path: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(path)) }
        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    /// downloadWritesUniqueFile: the bytes the shim read land under the name asked for; the same name again is made unique
    /// and leaves the first file as it was; `saveAs` shows no panel and saves the same way. Each is listed with Nook's own.
    @MainActor
    static func downloadWritesUniqueFile() {
        let h = DownloadsHarness()
        defer { h.remove() }
        precondition(h.api.name == "downloads" && h.api.permission == "downloads")
        let one = Data("GIF89a one".utf8), two = Data("GIF89a two".utf8), three = Data("GIF89a three".utf8)
        func asked(_ data: Data, saveAs: Bool = false) -> [String: Any] {
            ["url": "blob:webkit-extension://abc/5f0c", "filename": "recording-1.gif", "saveAs": saveAs,
             "data": data.base64EncodedString(), "mime": "image/gif"]
        }
        let first = h.download(asked(one)), second = h.download(asked(two)), third = h.download(asked(three, saveAs: true))
        precondition(first != nil && second != nil && third != nil && Set([first, second, third]).count == 3, "\([first, second, third])")
        precondition(h.file("recording-1.gif") == one && h.file("recording-1 (1).gif") == two && h.file("recording-1 (2).gif") == three)
        precondition(h.saved.map(\.file.lastPathComponent) == ["recording-1.gif", "recording-1 (1).gif", "recording-1 (2).gif"], "\(h.saved)")
        precondition(h.saved.map(\.size) == [Int64(one.count), Int64(two.count), Int64(three.count)])
        // Without a name it is called download.
        precondition(h.download(["url": "blob:webkit-extension://abc/6a1d", "data": one.base64EncodedString()]) != nil && h.file("download") == one)
    }

    /// filenameCannotEscapeFolder: a name may make folders inside the Downloads folder and never leads out of it. A step up,
    /// an absolute path, a name left empty and a link in the folder that points out are Chrome's `Invalid filename`; each
    /// part loses what would hide or disguise it.
    @MainActor
    static func filenameCannotEscapeFolder() {
        let h = DownloadsHarness()
        defer { h.remove() }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("nook-downloads-outside-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try! FileManager.default.createDirectory(at: h.folder, withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: h.folder.appendingPathComponent("out"), withDestinationURL: outside)
        let gif = Data("GIF89a".utf8)
        func saving(_ name: String) -> Result<Any?, ExtensionCompatError> {
            h.call("download", [["url": "blob:webkit-extension://abc/1", "filename": name, "data": gif.base64EncodedString()]])
        }
        for bad in ["../evil.gif", "a/../../evil.gif", "..", "/etc/evil.gif", "/", "", "./..", "a\\..\\..\\evil.gif", "...", "./",
                    "out/evil.gif", "out/deeper/evil.gif"] {
            let reply = saving(bad)
            precondition(h.failure(reply) == "Invalid filename", "\(bad): \(reply)")
        }
        precondition((try? FileManager.default.contentsOfDirectory(atPath: outside.path)) == [])
        precondition(!FileManager.default.fileExists(atPath: h.folder.deletingLastPathComponent().appendingPathComponent("evil.gif").path))
        precondition(h.events.isEmpty && h.saved.isEmpty)
        // Folders are made inside the folder, and what would hide or disguise a part goes.
        for (asked, landed) in [("exports/2026/a.gif", "exports/2026/a.gif"), ("./b.gif", "b.gif"), ("a//c.gif", "a/c.gif"),
                                ("win\\d.gif", "win/d.gif"), (".hidden.gif", "hidden.gif"), ("x/.y/e.gif", "x/y/e.gif"),
                                ("f\u{202E}fig.app", "ffig.app"), ("line\nbreak.gif", "linebreak.gif")] {
            let reply = saving(asked)
            precondition(h.failure(reply) == nil && h.file(landed) == gif, "\(asked) -> \(landed): \(reply)")
        }
    }

    /// searchById: an item is the file as Chrome describes it; `{}` lists the extension's downloads, oldest first; another
    /// extension sees none of them; a file removed since reads as gone; an extension that unloads takes its list along.
    @MainActor
    static func searchById() {
        let h = DownloadsHarness()
        defer { h.remove() }
        let gif = Data("GIF89a search".utf8), started = Date()
        guard let a = h.download(["url": "blob:webkit-extension://abc/a", "filename": "a.gif", "data": gif.base64EncodedString(), "mime": "image/gif"]),
              let b = h.download(["url": "data:image/gif;base64," + gif.base64EncodedString(), "filename": "b.gif"])
        else { preconditionFailure("no download") }
        let item = h.item(b)
        precondition(item?["id"] as? Int == b && item?["url"] as? String == "data:image/gif;base64," + gif.base64EncodedString(), "\(item ?? [:])")
        precondition(item?["filename"] as? String == h.folder.appendingPathComponent("b.gif").path, "\(item?["filename"] ?? "none")")
        precondition(item?["state"] as? String == "complete" && item?["mime"] as? String == "image/gif" && item?["exists"] as? Bool == true)
        precondition(item?["bytesReceived"] as? Int64 == Int64(gif.count) && item?["totalBytes"] as? Int64 == Int64(gif.count))
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let start = (item?["startTime"] as? String).flatMap { try? iso.parse($0) }, end = (item?["endTime"] as? String).flatMap { try? iso.parse($0) }
        precondition(start.map { $0 >= started.addingTimeInterval(-1) } == true && end.flatMap { e in start.map { e >= $0 } } == true, "\(item ?? [:])")

        func ids(_ query: [String: Any], from caller: WKWebExtensionContext? = nil) -> [Int]? {
            (h.value("search", [query], from: caller) as? [[String: Any]])?.compactMap { $0["id"] as? Int }
        }
        precondition(ids([:]) == [a, b] && ids(["id": a]) == [a] && ids(["id": 999]) == [])
        precondition(ids(["state": "complete", "filename": h.folder.appendingPathComponent("a.gif").path]) == [a])
        let other = WKWebExtensionContext(for: testExtension([
            "manifest_version": 3, "name": "Other", "version": "1.0", "background": ["service_worker": "sw.js"], "permissions": ["downloads"]]))
        precondition(ids([:], from: other) == [] && ids(["id": a], from: other) == [])
        try! FileManager.default.removeItem(at: h.folder.appendingPathComponent("a.gif"))
        precondition(h.item(a)?["exists"] as? Bool == false && h.item(a)?["state"] as? String == "complete")
        h.api.contextUnloaded(h.context)
        precondition(ids([:]) == [])
    }

    /// onChangedCompletes: a file written at once is `complete` when `download` answers, so `search` right after says so,
    /// and onChanged follows the answer. A file that cannot be written is `interrupted`, told the same way.
    @MainActor
    static func onChangedCompletes() {
        let h = DownloadsHarness()
        defer { h.remove() }
        let gif = Data("GIF89a".utf8).base64EncodedString()
        guard let id = h.download(["url": "blob:webkit-extension://abc/x", "filename": "x.gif", "data": gif]) else { preconditionFailure("no download") }
        precondition(h.log == ["answer", "downloads.onChanged"], "\(h.log)")
        let change = h.events.first?.args.first as? [String: Any]
        precondition(h.events.count == 1 && h.events[0].context == h.context.uniqueIdentifier && change?["id"] as? Int == id)
        precondition(change?["state"] as? [String: String] == ["previous": "in_progress", "current": "complete"], "\(change ?? [:])")
        precondition(h.item(id)?["state"] as? String == "complete")

        let locked = h.folder.appendingPathComponent("locked")
        try! FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        h.events = []
        h.log = []
        guard let stuck = h.download(["url": "blob:webkit-extension://abc/y", "filename": "locked/y.gif", "data": gif]) else {
            preconditionFailure("an unwritable file is no refusal")
        }
        precondition(h.log == ["answer", "downloads.onChanged"], "\(h.log)")
        precondition((h.events.first?.args.first as? [String: Any])?["state"] as? [String: String] == ["previous": "in_progress", "current": "interrupted"])
        precondition(h.item(stuck)?["state"] as? String == "interrupted" && h.saved.count == 1)
    }

    /// downloadRefusesOtherURLs: Chrome's `Invalid URL` for a kind Nook does not handle and for bytes that are no base64.
    /// Nothing is written and nothing is told. Every other function of the namespace is the shim's.
    @MainActor
    static func downloadRefusesOtherURLs() {
        let h = DownloadsHarness()
        defer { h.remove() }
        for bad in ["", "nonsense", "file:///etc/passwd", "javascript:alert(1)", "webkit-extension://abc/x.gif", "ftp://example.com/x.gif", "about:blank"] {
            precondition(h.failure(h.call("download", [["url": bad, "filename": "x.gif"]])) == "Invalid URL", bad)
        }
        precondition(h.failure(h.call("download", [["url": "blob:webkit-extension://abc/1", "data": "not base64!"]])) == "Invalid URL")
        precondition(h.failure(h.call("download", [[String: Any]()])) == "Invalid URL")
        // Nook does not fetch into the Downloads folder for an extension. Bytes sent with such a URL change nothing.
        for web in ["https://example.com/x.gif", "http://127.0.0.1:47911/x.gif", "HTTPS://bank.example/x", " \t\nhttps://x"] {
            precondition(h.failure(h.call("download", [["url": web, "data": "R0lGODlh"]])) == "downloads.download is not available for http(s) addresses", web)
        }
        precondition(h.failure(h.call("pause", [1])) == "downloads.pause is not available")
        precondition(h.events.isEmpty && h.saved.isEmpty && (try? FileManager.default.contentsOfDirectory(atPath: h.folder.path)) ?? [] == [])
    }

    /// downloadNeedsPermission: an extension whose manifest does not ask for `downloads` is refused, as in Chrome.
    @MainActor
    static func downloadNeedsPermission() {
        let bridge = ExtensionCompatBridge()
        let api = ExtensionCompatDownloads(bridge: bridge)
        // Never the person's Downloads folder, even if the gate failed.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nook-downloads-gate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        api.folder = { folder }
        bridge.register(api)
        precondition(bridge.gatedPermissions.contains("downloads"))
        let without = WKWebExtensionContext(for: testExtension([
            "manifest_version": 3, "name": "Plain", "version": "1.0", "background": ["service_worker": "sw.js"], "permissions": ["storage"]]))
        var answer: Any?
        bridge.handle(["api": "downloads", "method": "download", "args": [["url": "data:,x", "data": "eA=="]]], from: without) { value, _ in answer = value }
        precondition((answer as? [String: Any])?["error"] as? String == "The 'downloads' permission is required to use downloads.download")
        precondition(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// blobReadWhereItWasMade: a `blob:` URL another context made comes without bytes, and Nook reads it in the
    /// extension's pages it hosts, in their order, from the Blob the shim keeps in the page that made it: no fetch, which a
    /// CSP like Claude 1.0.109's forbids. This is the real caller's sequence: `download` answers a number once the bytes
    /// are in, `search` right after says `complete`, and onChanged follows the answer. A URL no page made, or one revoked
    /// since, is Chrome's `Invalid URL`.
    @MainActor
    static func blobReadWhereItWasMade() {
        let h = DownloadsHarness()
        defer { h.remove() }
        func evaluate(_ view: WKWebView, _ script: String) -> Any? {
            var answer: Any?, done = false
            view.evaluateJavaScript(script) { value, _ in answer = value; done = true }
            spin(10) { done }
            return answer
        }
        // A page of the extension is served at the context's base URL; any other is loaded as a string at a web address.
        WKWebExtension.MatchPattern.registerCustomURLScheme("nook-check")
        h.context.baseURL = URL(string: "nook-check://extension/")!
        func page(_ address: String, _ script: String) -> WKWebView {
            // Claude 1.0.109's connect-src, which names neither blob: nor data:.
            let html = "<meta http-equiv=\"Content-Security-Policy\" content=\"script-src 'self' 'unsafe-inline'; connect-src 'self'\">" +
                       "<script>\(script); window.ready = true</script>"
            let url = URL(string: address)!, configuration = WKWebViewConfiguration()
            if url.scheme == "nook-check" { configuration.setURLSchemeHandler(OnePage(html), forURLScheme: "nook-check") }
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
            if url.scheme == "nook-check" { view.load(URLRequest(url: url)) } else { view.loadHTMLString(html, baseURL: url) }
            let end = Date() + 10
            while evaluate(view, "window.ready === true") as? Bool != true && Date() < end { RunLoop.main.run(until: Date() + 0.05) }
            return view
        }
        // The offscreen document, a page of the extension, encodes the GIF and makes the URL. As the shim keeps it: the Blob
        // under its URL, in __nookCompat.blobs.
        let maker = page("nook-check://extension/offscreen.html", "const blob = new Blob(['GIF89a made'], { type: 'image/gif' }); " +
                         "window.made = URL.createObjectURL(blob); window.__nookCompat = []; __nookCompat.blobs = Object.create(null); __nookCompat.blobs[made] = blob")
        guard let made = evaluate(maker, "made") as? String, made.hasPrefix("blob:") else { preconditionFailure("no blob URL") }
        // A side panel that moved to a web page holds other bytes under the same URL, and comes first: it is not asked.
        let other = page("https://other.test/", "window.__nookCompat = []; __nookCompat.blobs = Object.create(null); " +
                         "__nookCompat.blobs['\(made)'] = new Blob(['GIF89a spoof'], { type: 'image/gif' })")
        precondition(other.url?.host == "other.test" && maker.url?.host == h.context.baseURL.host, "\(String(describing: maker.url))")
        // The CSP holds: the page itself cannot fetch its own blob.
        var fetched: String?
        maker.callAsyncJavaScript("try { await fetch(made); return 'read' } catch (e) { return 'refused' }", arguments: [:], in: nil, in: .page) {
            fetched = (try? $0.get()) as? String ?? "no answer"
        }
        spin(10) { fetched != nil }
        precondition(fetched == "refused", fetched ?? "no answer")
        h.api.pages = { [unowned h] context in context === h.context ? [other, maker] : [] }

        let reply = h.call("download", [["url": made, "filename": "recording-1764240000000.gif", "saveAs": false]])
        guard case .success(let value) = reply, let id = value as? Int else { preconditionFailure("\(reply)") }
        precondition(h.log == ["answer", "downloads.onChanged"], "\(h.log)")
        precondition(h.item(id)?["state"] as? String == "complete" && h.item(id)?["mime"] as? String == "image/gif")
        precondition(h.file("recording-1764240000000.gif") == Data("GIF89a made".utf8))

        h.log = []
        precondition(h.failure(h.call("download", [["url": made.dropLast(36) + "00000000-0000-0000-0000-000000000000", "filename": "gone.gif"]])) == "Invalid URL")
        _ = evaluate(maker, "delete __nookCompat.blobs[made]; URL.revokeObjectURL(made)")
        precondition(h.failure(h.call("download", [["url": made, "filename": "again.gif"]])) == "Invalid URL")
        h.api.pages = { _ in [] }
        precondition(h.failure(h.call("download", [["url": made, "filename": "none.gif"]])) == "Invalid URL")
        precondition(h.log == ["answer", "answer", "answer"] && h.file("gone.gif") == nil && h.file("again.gif") == nil, "\(h.log)")
    }

    /// dataURLDecodedByNook: a `data:` URL comes as it is, since no context of an extension whose CSP forbids data: can fetch
    /// one (measured), and Nook decodes it with no page to ask: base64 or percent-encoded, its type from the header. A
    /// malformed one is `Invalid URL`. Nook's list keeps only the header, not the bytes again.
    @MainActor
    static func dataURLDecodedByNook() {
        let h = DownloadsHarness()
        defer { h.remove() }
        guard let gif = h.download(["url": "data:image/gif;base64,R0lGODlh", "filename": "data.gif"]),
              let text = h.download(["url": "data:,hello%20world", "filename": "data.txt"]) else { preconditionFailure("no download") }
        precondition(h.file("data.gif") == Data("GIF89a".utf8) && h.item(gif)?["mime"] as? String == "image/gif")
        precondition(h.file("data.txt") == Data("hello world".utf8) && h.item(text)?["mime"] as? String == "")
        precondition(h.item(gif)?["url"] as? String == "data:image/gif;base64,R0lGODlh" && h.item(gif)?["state"] as? String == "complete")
        precondition(h.saved.map(\.source) == ["data:image/gif;base64,", "data:,"], "\(h.saved.map(\.source))")
        precondition(h.failure(h.call("download", [["url": "data:;base64,@@@", "filename": "bad.txt"]])) == "Invalid URL")
        // White space around the address is no part of it.
        guard let padded = h.download(["url": "\n data:,ok \t\r\u{0C}", "filename": "padded.txt"]) else { preconditionFailure("no download") }
        precondition(h.file("padded.txt") == Data("ok".utf8) && h.item(padded)?["url"] as? String == "data:,ok")
        // Bytes sent with a data: URL are not taken: the URL is the file.
        precondition(h.download(["url": "data:,real", "data": Data("spoof".utf8).base64EncodedString(), "filename": "real.txt"]) != nil)
        precondition(h.file("real.txt") == Data("real".utf8))
        // An item keeps a data: URL whole up to 1024 characters, and only its header beyond.
        let edge = "data:text/plain," + String(repeating: "a", count: 1024 - 16), long = edge + "a"
        guard let whole = h.download(["url": edge, "filename": "edge.txt"]), let cut = h.download(["url": long, "filename": "long.txt"]) else {
            preconditionFailure("no download")
        }
        precondition(edge.count == 1024 && h.item(whole)?["url"] as? String == edge && h.item(cut)?["url"] as? String == "data:text/plain,")
        precondition(h.file("long.txt")?.count == 1009)
        precondition(h.failure(h.call("download", [["url": "data:nonsense", "filename": "bad.txt"]])) == "Invalid URL" && h.file("bad.txt") == nil)
    }

    /// Serves one page, so that a check has a page at an address of its own scheme.
    final class OnePage: NSObject, WKURLSchemeHandler {
        let html: String
        init(_ html: String) { self.html = html }
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            task.didReceive(URLResponse(url: task.request.url!, mimeType: "text/html", expectedContentLength: -1, textEncodingName: "utf-8"))
            task.didReceive(Data(html.utf8))
            task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    /// largeDownload: a GIF of tens of megabytes crosses as base64 and lands whole.
    @MainActor
    static func largeDownload() {
        let h = DownloadsHarness()
        defer { h.remove() }
        var big = Data(repeating: 0x2A, count: 30 << 20)
        big[0] = 0x47
        big[big.count - 1] = 0x3B
        guard let id = h.download(["url": "blob:webkit-extension://abc/big", "filename": "big.gif", "data": big.base64EncodedString(), "mime": "image/gif"])
        else { preconditionFailure("no download") }
        precondition(h.item(id)?["bytesReceived"] as? Int64 == Int64(big.count) && h.file("big.gif") == big)
    }

    // MARK: - The cookies of an extension's own sites

    /// siteCookieHostsFromManifest: the https hosts of `externally_connectable.matches`, each once; nothing for a pattern
    /// without a real host, and nothing from a malformed one.
    @MainActor
    static func siteCookieHostsFromManifest() {
        typealias S = ExtensionCompatSiteCookies
        func hosts(_ matches: [Any]) -> [String] {
            S.hosts(inManifest: ["externally_connectable": ["matches": matches]]).map { $0.host + ($0.subdomains ? " and below" : "") }
        }
        precondition(hosts(["https://claude.ai/*", "https://*.claude.ai/*"]) == ["claude.ai and below"], "\(hosts(["https://claude.ai/*", "https://*.claude.ai/*"]))")
        precondition(hosts(["https://claude.ai/*"]) == ["claude.ai"])
        precondition(hosts(["<all_urls>", "*://*/*", "https://*/*", "https://*.com/*", "http://example.com/*", "*://example.com/*"]).isEmpty)
        // A path or a port narrows nothing: a cookie belongs to a host.
        precondition(hosts(["https://example.com/app/*", "https://example.org:8443/*"]) == ["example.com", "example.org"])
        precondition(hosts(["https//claude.ai/*", "https://claude.ai", "https://cla ude.ai/*", "https://claude.ai:x/*", "", "https://.ai/*", 42]).isEmpty)
        precondition(S.hosts(inManifest: [:]).isEmpty && S.hosts(inManifest: ["externally_connectable": ["ids": ["*"]]]).isEmpty)
        let claude = S.hosts(inManifest: ["externally_connectable": ["matches": ["https://*.claude.ai/*"]]])
        precondition(S.covers("claude.ai", claude) && S.covers(".claude.ai", claude) && S.covers("a.b.Claude.ai", claude))
        precondition(!S.covers("notclaude.ai", claude) && !S.covers("claude.ai.example.com", claude) && !S.covers("ai", claude))
        precondition(!S.covers("a.claude.ai", [("claude.ai", false)]) && S.covers(".claude.ai", [("claude.ai", false)]))
    }

    /// A cookie for a test store.
    static func siteCookie(_ name: String, _ value: String, domain: String = ".claude.ai", httpOnly: Bool = false,
                           expires: Date? = nil, sameSite: HTTPCookieStringPolicy? = nil) -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: "/", .secure: "TRUE"]
        if httpOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let expires { properties[.expires] = expires }
        if let sameSite { properties[.sameSitePolicy] = sameSite.rawValue }
        return HTTPCookie(properties: properties)!
    }

    /// The cookies of a store.
    @MainActor
    static func siteCookieList(in store: WKWebsiteDataStore) -> [HTTPCookie] {
        var all: [HTTPCookie]?
        store.httpCookieStore.getAllCookies { all = $0 }
        spin(10) { all != nil }
        return all ?? []
    }

    /// The cookies of a store, by name.
    @MainActor
    static func siteCookies(in store: WKWebsiteDataStore) -> [String: HTTPCookie] {
        Dictionary(siteCookieList(in: store).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Whether a cookie read from a store carries a SameSite attribute: one set without it reads back as "none" (measured).
    static func hasSameSite(_ cookie: HTTPCookie?) -> Bool {
        cookie?.sameSitePolicy == .sameSiteLax || cookie?.sameSitePolicy == .sameSiteStrict
    }

    /// The attributes in which two cookies differ, SameSite left out.
    static func attributesDiffering(_ a: HTTPCookie?, _ b: HTTPCookie?) -> [String] {
        func attributes(_ cookie: HTTPCookie?) -> [String: String] {
            var found: [String: String] = [:]
            for (key, value) in cookie?.properties ?? [:] where key != .sameSitePolicy { found[key.rawValue] = "\(value)" }
            return found
        }
        let x = attributes(a), y = attributes(b)
        return Set(x.keys).union(y.keys).filter { x[$0] != y[$0] }.sorted()
    }

    @MainActor
    static func setSiteCookie(_ cookie: HTTPCookie, in store: WKWebsiteDataStore) {
        var done = false
        store.httpCookieStore.setCookie(cookie) { done = true }
        spin(10) { done }
    }

    @MainActor
    static func deleteSiteCookie(_ name: String, in store: WKWebsiteDataStore) {
        guard let cookie = siteCookies(in: store)[name] else { return }
        var done = false
        store.httpCookieStore.delete(cookie) { done = true }
        spin(10) { done }
    }

    /// The names and values of a store's cookies once they read `expected`, or as they are after 10 s.
    @MainActor
    static func siteCookieValues(in store: WKWebsiteDataStore, becoming expected: [String: String]) -> [String: String] {
        var now: [String: String] = [:]
        let end = Date() + 10
        repeat {
            now = siteCookies(in: store).mapValues(\.value)
            if now == expected { break }
            spin(0.2) { false }
        } while Date() < end
        return now
    }

    @MainActor
    static func siteMirror(into target: WKWebsiteDataStore, defaults: UserDefaults) -> ExtensionCompatSiteCookies.Mirror {
        let mirror = ExtensionCompatSiteCookies.Mirror(into: target.httpCookieStore, defaults: defaults, key: "mirror", log: { _ in })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        return mirror
    }

    /// siteCookiesMirror: copied with their attributes, then followed while held, as while a panel is open: a change is set,
    /// a cookie that went is deleted. A cookie of another site is never copied, one the extension's pages set is left alone
    /// until the source changes it, a new source replaces everything of the sites, and a relaunch with no source yet takes
    /// out what the last launch wrote.
    @MainActor
    static func siteCookiesMirror() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-check-\(UUID().uuidString)")!
        let later = Date() + 3600
        setSiteCookie(siteCookie("session", "s1", httpOnly: true), in: source)
        setSiteCookie(siteCookie("active", "a1", domain: "claude.ai", expires: later), in: source)
        setSiteCookie(siteCookie("tracker", "t1", domain: ".example.com"), in: source)
        setSiteCookie(siteCookie("lookalike", "l1", domain: "notclaude.ai"), in: source)
        let mirror = siteMirror(into: target, defaults: defaults)
        mirror.hold(source, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "s1", "active": "a1"])
        precondition(values == ["session": "s1", "active": "a1"], "copy: \(values)")
        let copied = siteCookies(in: target)
        precondition(copied["session"]?.isHTTPOnly == true && copied["session"]?.isSessionOnly == true, "HttpOnly and session cookies keep both")
        precondition(copied["active"]?.isSessionOnly == false && copied["active"]?.domain == "claude.ai", "a host cookie stays one")

        // Followed: a change and a deletion in the source.
        setSiteCookie(siteCookie("active", "a2", domain: "claude.ai", expires: later), in: source)
        values = siteCookieValues(in: target, becoming: ["session": "s1", "active": "a2"])
        precondition(values == ["session": "s1", "active": "a2"], "change: \(values)")
        deleteSiteCookie("session", in: source)
        values = siteCookieValues(in: target, becoming: ["active": "a2"])
        precondition(values == ["active": "a2"], "delete: \(values)")

        // The extension's own pages set cookies here: those stay while the source leaves them alone, even when the
        // source deletes a cookie the extension has changed since it was copied.
        setSiteCookie(siteCookie("own", "o1"), in: target)
        setSiteCookie(siteCookie("active", "mine", domain: "claude.ai", expires: later), in: target)
        setSiteCookie(siteCookie("fresh", "f1"), in: source)
        values = siteCookieValues(in: target, becoming: ["own": "o1", "active": "mine", "fresh": "f1"])
        precondition(values == ["own": "o1", "active": "mine", "fresh": "f1"], "own cookies: \(values)")
        deleteSiteCookie("active", in: source)
        spin(2) { false }
        values = siteCookieValues(in: target, becoming: ["own": "o1", "active": "mine", "fresh": "f1"])
        precondition(values == ["own": "o1", "active": "mine", "fresh": "f1"], "a changed cookie is not the mirror's: \(values)")
        // The source changes that cookie: its value wins.
        setSiteCookie(siteCookie("active", "a3", domain: "claude.ai", expires: later), in: source)
        values = siteCookieValues(in: target, becoming: ["own": "o1", "active": "a3", "fresh": "f1"])
        precondition(values == ["own": "o1", "active": "a3", "fresh": "f1"], "the source's change: \(values)")

        // Another profile comes in front: the copy starts clean, the extension's own cookies included, with the second's.
        let second = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s2", httpOnly: true), in: second)
        mirror.release()
        mirror.follow(second, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "s2"])
        precondition(values == ["session": "s2"], "switched: \(values)")

        // Host access taken away: nothing of the site stays but the extension's own.
        setSiteCookie(siteCookie("own", "o2"), in: target)
        mirror.hasAccess = { _ in false }
        mirror.sync()
        values = siteCookieValues(in: target, becoming: ["own": "o2"])
        precondition(values == ["own": "o2"], "no access: \(values)")
        mirror.hasAccess = { _ in true }
        mirror.sync()
        values = siteCookieValues(in: target, becoming: ["own": "o2", "session": "s2"])
        precondition(values == ["own": "o2", "session": "s2"], "access again: \(values)")

        // A relaunch whose first pass has no source yet: the mirror of the new launch knows what the last one wrote, and
        // leaves the extension's own.
        let relaunched = siteMirror(into: target, defaults: defaults)
        relaunched.sync()
        values = siteCookieValues(in: target, becoming: ["own": "o2"])
        precondition(values == ["own": "o2"], "relaunched: \(values)")
        spin(1) { false }
        precondition(defaults.stringArray(forKey: "mirror") == nil, "nothing left to remember")
        relaunched.follow(WKWebsiteDataStore.nonPersistent(), isPrivate: false)
        values = siteCookieValues(in: target, becoming: [:])
        precondition(values.isEmpty, "a new source after the relaunch: \(values)")
    }

    /// siteCookiesNeverFromPrivate: a private store is never read, and moving to one takes out what was mirrored.
    @MainActor
    static func siteCookiesNeverFromPrivate() {
        let regular = WKWebsiteDataStore.nonPersistent(), privateStore = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "regular"), in: regular)
        setSiteCookie(siteCookie("session", "private"), in: privateStore)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-private-\(UUID().uuidString)")!)
        var passes = 0
        mirror.passed = { passes += 1 }
        mirror.follow(privateStore, isPrivate: true)
        spin(2) { false }
        precondition(siteCookies(in: target).isEmpty, "a private store was read")
        mirror.follow(regular, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "regular"])
        precondition(values == ["session": "regular"], "regular: \(values)")
        mirror.follow(privateStore, isPrivate: true)
        values = siteCookieValues(in: target, becoming: [:])
        precondition(values.isEmpty, "private: \(values)")
        setSiteCookie(siteCookie("later", "private"), in: privateStore)
        spin(1) { false }
        precondition(siteCookies(in: target).isEmpty && passes >= 2, "a private store was followed")
    }

    /// siteCookiesHeldWhileAPanelIsOpen: held, as while a panel of the extension is open, the mirror keeps the source the
    /// first hold gave it, whatever profile comes in front and whatever a second hold names; released, it follows again.
    @MainActor
    static func siteCookiesHeldWhileAPanelIsOpen() {
        let first = WKWebsiteDataStore.nonPersistent(), second = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "first"), in: first)
        setSiteCookie(siteCookie("session", "second"), in: second)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-held-\(UUID().uuidString)")!)
        mirror.follow(second, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "second"])
        precondition(values == ["session": "second"], "front: \(values)")
        // A panel opens in a window of the first profile, then the second comes in front and a panel opens there too.
        mirror.hold(first, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "first"])
        precondition(values == ["session": "first"], "held: \(values)")
        mirror.follow(second, isPrivate: false)
        mirror.hold(second, isPrivate: false)
        spin(1) { false }
        values = siteCookieValues(in: target, becoming: ["session": "first"])
        precondition(values == ["session": "first"], "moved while held: \(values)")
        // No panel left: the front profile's session again.
        mirror.release()
        mirror.follow(second, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "second"])
        precondition(values == ["session": "second"], "released: \(values)")
        mirror.follow(nil, isPrivate: false)
        values = siteCookieValues(in: target, becoming: [:])
        precondition(values.isEmpty, "stopped: \(values)")
    }

    /// siteCookiesFollowedOnlyWhileHeld: with no panel open the source is read when the mirror moves to it, and its later
    /// changes are not; a hold, as a panel opens, reads it at once and follows it, a busy page making at most about one
    /// pass a second; released, the mirror stops following.
    @MainActor
    static func siteCookiesFollowedOnlyWhileHeld() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1"), in: source)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-once-\(UUID().uuidString)")!)
        var passes = 0
        mirror.passed = { passes += 1 }
        mirror.follow(source, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "s1"])
        precondition(values == ["session": "s1"], "read: \(values)")
        // No panel: a change in the source is not read.
        spin(1.5) { false }
        let quiet = passes
        setSiteCookie(siteCookie("session", "s2"), in: source)
        spin(2) { false }
        precondition(passes == quiet && siteCookies(in: target)["session"]?.value == "s1", "followed with no panel: \(passes - quiet) passes")
        // A panel opens: read at once, then followed.
        let opened = Date()
        mirror.hold(source, isPrivate: false)
        values = siteCookieValues(in: target, becoming: ["session": "s2"])
        let took = Date().timeIntervalSince(opened)
        precondition(values == ["session": "s2"] && took < 0.9, "held: \(values) after \(took) s")
        // A busy page: a change every 100 ms for 3 s.
        let busy = passes
        for i in 0..<30 {
            setSiteCookie(siteCookie("session", "b\(i)"), in: source)
            spin(0.1) { false }
        }
        values = siteCookieValues(in: target, becoming: ["session": "b29"])
        precondition(values == ["session": "b29"], "followed while held: \(values)")
        precondition(passes - busy <= 5, "\(passes - busy) passes for 30 changes in 3 s")
        // The panel closes: the front profile is the same one, read no more.
        mirror.release()
        mirror.follow(source, isPrivate: false)
        spin(1.5) { false }
        let closed = passes
        setSiteCookie(siteCookie("session", "s3"), in: source)
        spin(2) { false }
        precondition(passes == closed && siteCookies(in: target)["session"]?.value == "b29", "followed after the panel closed")
    }

    /// siteCookiesCurrentBeforeAPanelLoads: a panel's page loads once `whenCurrent` answers, and by then the copy is what
    /// the hold asked for: empty for a private window, though it held a profile's session just before; that profile's
    /// session for a window of it. With nothing waiting it answers at once; a pass that does not end in time answers
    /// false, and only once.
    @MainActor
    static func siteCookiesCurrentBeforeAPanelLoads() {
        let regular = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "regular"), in: regular)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-ready-\(UUID().uuidString)")!)
        mirror.follow(regular, isPrivate: false)
        let values = siteCookieValues(in: target, becoming: ["session": "regular"])
        precondition(values == ["session": "regular"], "front: \(values)")
        var answers: [Bool] = []
        mirror.whenCurrent(within: .seconds(5)) { answers.append($0) }
        precondition(answers == [true], "nothing waiting: \(answers)")
        // What a page that loads when `whenCurrent` answers reads first.
        func atAnswer() -> [String]? {
            var seen: [String]?
            mirror.whenCurrent(within: .seconds(5)) { current in
                answers.append(current)
                target.httpCookieStore.getAllCookies { seen = $0.map(\.value) }
            }
            spin(10) { seen != nil }
            return seen
        }
        mirror.hold(nil, isPrivate: true)
        var seen = atAnswer()
        precondition(answers == [true, true] && seen == [], "a private window's page would load with \(seen?.count ?? -1) cookies")
        mirror.release()
        mirror.hold(regular, isPrivate: false)
        seen = atAnswer()
        precondition(answers == [true, true, true] && seen == ["regular"], "a profile's page would load with \(seen ?? [])")
        // A pass that waits its second: not current within 100 ms, and the pass that ends later answers nothing more.
        mirror.sync()
        mirror.whenCurrent(within: .milliseconds(100)) { answers.append($0) }
        spin(2) { false }
        precondition(answers == [true, true, true, false], "late: \(answers)")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
    }

    /// siteCookiesTellWhetherHeldOnAStore: `isHeldOnStore`, which refuses a private window's panel, is true only while a
    /// hold keeps the copy on a store: not while the mirror merely follows one, not while a private window's hold keeps
    /// it on nothing, and not once released. A second hold changes nothing.
    @MainActor
    static func siteCookiesTellWhetherHeldOnAStore() {
        let store = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-holds-\(UUID().uuidString)")!)
        mirror.follow(store, isPrivate: false)
        precondition(!mirror.isHeldOnStore, "following, before a hold")
        mirror.hold(store, isPrivate: false)
        mirror.hold(nil, isPrivate: true)
        precondition(mirror.isHeldOnStore, "held on a store, then a private window's hold")
        mirror.release()
        precondition(!mirror.isHeldOnStore, "released")
        mirror.hold(store, isPrivate: true)
        precondition(!mirror.isHeldOnStore, "held for a private window")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesHoldCutsAWaitingPass: a hold reads its store at once even while a pass already waits its second: the
    /// hold's pass is asked for now, and the waiting one stops waiting.
    @MainActor
    static func siteCookiesHoldCutsAWaitingPass() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1"), in: source)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-cut-\(UUID().uuidString)")!)
        mirror.sync()
        let opened = Date()
        mirror.hold(source, isPrivate: false)
        let values = siteCookieValues(in: target, becoming: ["session": "s1"])
        let took = Date().timeIntervalSince(opened)
        precondition(values == ["session": "s1"] && took < 0.9, "held while a pass waited: \(values) after \(took) s")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesStartCleanOnAMove: when the source changes, nothing of the sites stays in the copy but the new source's
    /// cookies: not one the site re-set here with another value, not one the mirror never wrote. Another site's cookie in
    /// the copy stays. A pass that was waiting its second when the move came is the one that cleans; two moves in a row
    /// clean for the last; a move away and back before any pass ran is no change, and the value the site set stays. Within
    /// one source the rule is as before: a cookie gone from the source stays when it was changed here.
    @MainActor
    static func siteCookiesStartCleanOnAMove() {
        let a = WKWebsiteDataStore.nonPersistent(), b = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "a"), in: a)
        setSiteCookie(siteCookie("keep", "a"), in: a)
        setSiteCookie(siteCookie("token", "b"), in: b)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-clean-\(UUID().uuidString)")!)
        // The copy once every pass asked for so far has ended.
        func settled() -> [String: String] {
            var done = false
            mirror.whenCurrent(within: .seconds(10)) { _ in done = true }
            spin(10) { done }
            return siteCookies(in: target).mapValues(\.value)
        }
        // A's session copied, then the site re-sets one of its cookies here with another value and sets one of its own.
        func dirtyA() {
            mirror.follow(a, isPrivate: false)
            let values = settled()
            precondition(values == ["elsewhere": "x", "session": "a", "keep": "a"], "A: \(values)")
            setSiteCookie(siteCookie("session", "mine", expires: Date() + 7200), in: target)
            setSiteCookie(siteCookie("framed", "f"), in: target)
        }
        dirtyA()
        mirror.hold(nil, isPrivate: true)
        var values = settled()
        precondition(values == ["elsewhere": "x"], "a private window's hold left \(values.count - 1) cookies of the sites")
        mirror.release()
        dirtyA()
        mirror.sync()
        mirror.follow(b, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "token": "b"], "A to B left \(values.keys.sorted())")
        // Away and back before any pass: the copy never left A, so what the site set here stays.
        dirtyA()
        mirror.follow(b, isPrivate: false)
        mirror.follow(a, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "session": "mine", "keep": "a", "framed": "f"], "away and back: \(values)")
        // Two moves in a row: clean for the last.
        mirror.follow(b, isPrivate: false)
        mirror.follow(nil, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x"], "two moves: \(values.keys.sorted())")
        // Within B: a cookie gone from B stays when it was changed here, one the mirror wrote and nobody changed goes.
        setSiteCookie(siteCookie("extra", "b"), in: b)
        mirror.follow(b, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "token": "b", "extra": "b"], "B: \(values.keys.sorted())")
        setSiteCookie(siteCookie("token", "mine", expires: Date() + 7200), in: target)
        deleteSiteCookie("token", in: b)
        deleteSiteCookie("extra", in: b)
        mirror.sync()
        values = settled()
        precondition(values == ["elsewhere": "x", "token": "mine"], "within B: \(values.keys.sorted())")
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesHoldDuringARunningPass: a hold that comes while a pass of the old source runs (here from inside that
    /// pass, as it asks `hasAccess`) is answered by `whenCurrent` only once the pass that reads the new source has ended:
    /// a private window's page then finds none of the old source's cookies, though the running pass still wrote them.
    @MainActor
    static func siteCookiesHoldDuringARunningPass() {
        let regular = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "regular"), in: regular)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-running-\(UUID().uuidString)")!)
        var held = false, seen: [String]?
        mirror.hasAccess = { [weak mirror] _ in
            guard let mirror, !held else { return true }
            held = true
            mirror.hold(nil, isPrivate: true)
            mirror.whenCurrent(within: .seconds(5)) { _ in target.httpCookieStore.getAllCookies { seen = $0.map(\.name) } }
            return true
        }
        mirror.follow(regular, isPrivate: false)
        spin(10) { seen != nil }
        precondition(held && seen == [], "a private window's page would load with \(seen?.count ?? -1) cookies")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesPrivateHoldStartsEmpty: a hold for a window that reads nothing starts from an empty copy even when the
    /// mirror did not move: in a fresh mirror whose copy still holds a cookie a site set there, and when a private panel
    /// closes and another opens in one turn after the first one's site set a cookie. Only the hold's pass cleans: a later
    /// pass with no source leaves what the private panel's site set since.
    @MainActor
    static func siteCookiesPrivateHoldStartsEmpty() {
        let a = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "a"), in: a)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        setSiteCookie(siteCookie("framed", "earlier"), in: target)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-empty-\(UUID().uuidString)")!)
        func settled() -> [String: String] {
            var current: Bool?
            mirror.whenCurrent(within: .seconds(10)) { current = $0 }
            spin(10) { current != nil }
            precondition(current == true, "the copy was not current within 10 s")
            return siteCookies(in: target).mapValues(\.value)
        }
        // A fresh mirror: nothing moves, the copy still holds what a site set before.
        mirror.hold(nil, isPrivate: true)
        var values = settled()
        precondition(values == ["elsewhere": "x"], "a fresh private hold left \(values.keys.sorted())")
        // The private panel's site sets a cookie; a pass with no source that is no hold's leaves it.
        setSiteCookie(siteCookie("framed", "private"), in: target)
        mirror.sync()
        values = settled()
        precondition(values == ["elsewhere": "x", "framed": "private"], "a pass while privately held left \(values.keys.sorted())")
        // That panel closes and another private one opens in the same turn: the close's move to A is undone before a pass.
        mirror.release()
        mirror.follow(a, isPrivate: false)
        mirror.hold(nil, isPrivate: true)
        values = settled()
        precondition(values == ["elsewhere": "x"], "a private panel reopened in one turn found \(values.keys.sorted())")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    // MARK: - A frame the app hosts for a panel

    /// hostedFrameBoxRefusesWhatIsNoRectangle: a box from the panel's page reaches AppKit only as a finite rectangle of a
    /// sane size. A NaN frame traps AppKit (measured), so a wrong type, a missing field, a non-finite or
    /// negative number, an absurd size or place, or an unknown state is refused; a box partly outside keeps its size.
    @MainActor
    static func hostedFrameBoxRefusesWhatIsNoRectangle() {
        typealias P = ExtensionCompatSidePanel
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 700)
        func box(_ fields: [String: Any], flipped: Bool = true, scale: CGFloat = 1) -> (state: String, frame: CGRect)? {
            P.hostedFrameBox(fields, in: bounds, scale: scale, flipped: flipped)
        }
        let good: [String: Any] = ["state": "shown", "x": 0, "y": 40, "width": 400, "height": 660]
        precondition(box(good)?.frame == CGRect(x: 0, y: 40, width: 400, height: 660) && box(good)?.state == "shown")
        // Not flipped: from the bottom. Scaled by the page zoom.
        precondition(box(good, flipped: false)?.frame == CGRect(x: 0, y: 0, width: 400, height: 660))
        precondition(box(["state": "hidden", "x": 10, "y": 20, "width": 100, "height": 50], scale: 2)?.frame == CGRect(x: 20, y: 40, width: 200, height: 100))
        let nonFinite: [(String, Double)] = [("x", .nan), ("y", .infinity), ("width", -.infinity), ("height", .nan), ("width", -1), ("height", -0.5)]
        for (key, bad) in nonFinite {
            var fields = good
            fields[key] = bad
            precondition(box(fields) == nil, "\(key) = \(bad) was taken")
        }
        for (key, bad) in [("x", "10"), ("y", true), ("width", [1]), ("state", "visible"), ("state", 1)] as [(String, Any)] {
            var fields = good
            fields[key] = bad
            precondition(box(fields) == nil, "\(key) of the wrong kind was taken")
        }
        for key in ["state", "x", "y", "width", "height"] {
            var fields = good
            fields[key] = nil
            precondition(box(fields) == nil, "missing \(key) was taken")
        }
        // Absurd: a coordinate or a size beyond 32,768 points once scaled, or a product that overflows.
        precondition(box(["state": "shown", "x": -1e300, "y": 0, "width": 10, "height": 10]) == nil)
        precondition(box(["state": "shown", "x": 0, "y": 0, "width": 32_769, "height": 10]) == nil)
        precondition(box(["state": "shown", "x": 0, "y": 0, "width": 20_000, "height": 10], scale: 2) == nil)
        precondition(box(["state": "shown", "x": 0, "y": 0, "width": 1e308, "height": 10], scale: 10) == nil)
        precondition(box(["state": "shown", "x": 32_768, "y": -32_768, "width": 10, "height": 10])?.frame.minX == 32_768)
        precondition(box(["state": "shown", "x": 32_769, "y": 0, "width": 10, "height": 10]) == nil)
        // At most four times the panel view's own width and height.
        precondition(box(["state": "shown", "x": 0, "y": 0, "width": 1_600, "height": 2_800])?.frame.size == CGSize(width: 1_600, height: 2_800))
        precondition(box(["state": "shown", "x": 0, "y": 0, "width": 1_601, "height": 10]) == nil)
        precondition(box(["state": "shown", "x": 0, "y": 0, "width": 10, "height": 2_801]) == nil)
        // Partly or wholly outside the view: the size asked for; the panel's container clips it.
        precondition(box(["state": "shown", "x": 200, "y": -350, "width": 400, "height": 700])?.frame == CGRect(x: 200, y: -350, width: 400, height: 700))
        precondition(box(["state": "shown", "x": 5000, "y": 5000, "width": 10, "height": 10])?.frame == CGRect(x: 5000, y: 5000, width: 10, height: 10))
        precondition(P.hostedFrameBox(good, in: bounds, scale: .nan, flipped: true) == nil)
        // Gone needs no box.
        precondition(box(["state": "gone"])?.state == "gone")
    }

    /// siteCookiesHoldReleasedBeforeItsPass: a private window's hold released before its pass ran asks for no clean start:
    /// back on the store the copy last read, what the site changed or added in the copy stays.
    @MainActor
    static func siteCookiesHoldReleasedBeforeItsPass() {
        let a = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "a"), in: a)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        let mirror = siteMirror(into: target, defaults: UserDefaults(suiteName: "nook-site-cookies-released-\(UUID().uuidString)")!)
        func settled() -> [String: String] {
            var current: Bool?
            mirror.whenCurrent(within: .seconds(10)) { current = $0 }
            spin(10) { current != nil }
            precondition(current == true, "the copy was not current within 10 s")
            return siteCookies(in: target).mapValues(\.value)
        }
        mirror.follow(a, isPrivate: false)
        var values = settled()
        precondition(values == ["elsewhere": "x", "session": "a"], "A: \(values)")
        setSiteCookie(siteCookie("session", "mine"), in: target)
        setSiteCookie(siteCookie("framed", "f"), in: target)
        // A private window's panel opens and closes, and A is in front again, all before the hold's pass starts.
        mirror.hold(nil, isPrivate: true)
        mirror.release()
        mirror.follow(a, isPrivate: false)
        values = settled()
        precondition(values == ["elsewhere": "x", "session": "mine", "framed": "f"], "a released hold cleaned: \(values)")
        mirror.follow(nil, isPrivate: false)
        spin(1) { false }
    }

    /// siteCookiesPrivateHoldDuringARunningPass: a private window's hold that comes while a pass runs, with no move (the
    /// mirror read no store before either), still empties the copy: the running pass decided before the hold, so the next
    /// one cleans, and `whenCurrent` answers after it. Here the hold comes as the running pass logs what it took out.
    @MainActor
    static func siteCookiesPrivateHoldDuringARunningPass() {
        let target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-running-private-\(UUID().uuidString)")!
        // What a last launch wrote and is still in the copy: the first pass, with no source, takes it out and logs that.
        setSiteCookie(siteCookie("old", "o"), in: target)
        defaults.set(["old\t.claude.ai\t/"], forKey: "mirror")
        setSiteCookie(siteCookie("framed", "f"), in: target)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        var hook: (() -> Void)?
        let mirror = ExtensionCompatSiteCookies.Mirror(into: target.httpCookieStore, defaults: defaults, key: "mirror", log: { _ in hook?() })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        var seen: [String]?
        hook = { [weak mirror] in
            hook = nil
            mirror?.hold(nil, isPrivate: true)
            mirror?.whenCurrent(within: .seconds(5)) { _ in target.httpCookieStore.getAllCookies { seen = $0.map(\.name) } }
        }
        mirror.sync(after: .zero)
        spin(10) { seen != nil }
        precondition(hook == nil && seen == ["elsewhere"], "a private window's page would load with \(seen ?? [])")
        mirror.release()
        spin(1) { false }
    }

    /// siteCookiesForgottenWithoutAMirror: an extension with no mirror this launch, whose mirror of the last launch left
    /// copies: exactly those leave the store before a panel loads, another site's cookie and one the extension's pages
    /// set stay, and nothing is remembered after. With nothing remembered there is no deletion to wait for.
    @MainActor
    static func siteCookiesForgottenWithoutAMirror() {
        typealias M = ExtensionCompatSiteCookies.Mirror
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-forgotten-\(UUID().uuidString)")!
        precondition(M.forgetCopies(in: target.httpCookieStore, defaults: defaults, key: "mirror", others: { [] }) == nil, "nothing remembered")
        setSiteCookie(siteCookie("session", "s1", httpOnly: true), in: source)
        setSiteCookie(siteCookie("active", "a1", domain: "claude.ai"), in: source)
        do {
            // The last launch: its mirror copied the two and remembers them.
            let earlier = siteMirror(into: target, defaults: defaults)
            earlier.follow(source, isPrivate: false)
            let values = siteCookieValues(in: target, becoming: ["session": "s1", "active": "a1"])
            precondition(values == ["session": "s1", "active": "a1"], "the earlier copy: \(values)")
            spin(2) { defaults.stringArray(forKey: "mirror")?.count == 2 }
        }
        setSiteCookie(siteCookie("own", "o1"), in: target)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com"), in: target)
        guard let forgetting = M.forgetCopies(in: target.httpCookieStore, defaults: defaults, key: "mirror", others: { [] }) else {
            preconditionFailure("the copies of the last launch are remembered")
        }
        var done = false
        Task { await forgetting.value; done = true }
        spin(10) { done }
        let values = siteCookies(in: target).mapValues(\.value)
        precondition(done && values == ["own": "o1", "elsewhere": "x"], "a panel would load with \(values)")
        precondition(defaults.stringArray(forKey: "mirror") == nil, "still remembered")
    }

    /// siteCookiesForgettingLeavesAnotherExtensionsCopy: two extensions of one set copy into its one store; the first has no
    /// mirror this launch and its last launch's copies go. The second's copy under the same key is back after its next
    /// pass, also when its mirror became one of the set's only after the forget began, and a cookie its site changed in
    /// the copy under another key stays as changed.
    @MainActor
    static func siteCookiesForgettingLeavesAnotherExtensionsCopy() {
        typealias M = ExtensionCompatSiteCookies.Mirror
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let defaults = UserDefaults(suiteName: "nook-site-cookies-shared-\(UUID().uuidString)")!
        setSiteCookie(siteCookie("session", "s1"), in: source)
        setSiteCookie(siteCookie("prefs", "p1", domain: ".example.com"), in: source)
        do {
            // The first extension's mirror of the last launch; its site is claude.ai only.
            let earlier = M(into: target.httpCookieStore, defaults: defaults, key: "first", log: { _ in })
            earlier.hosts = [("claude.ai", true)]
            earlier.hasAccess = { _ in true }
            earlier.follow(source, isPrivate: false)
            spin(5) { defaults.stringArray(forKey: "first")?.count == 1 }
        }
        let second = M(into: target.httpCookieStore, defaults: defaults, key: "second", log: { _ in })
        second.hosts = [("claude.ai", true), ("example.com", true)]
        second.hasAccess = { _ in true }
        second.follow(source, isPrivate: false)
        var values = siteCookieValues(in: target, becoming: ["session": "s1", "prefs": "p1"])
        precondition(values == ["session": "s1", "prefs": "p1"], "the second's copy: \(values)")
        setSiteCookie(siteCookie("prefs", "changed", domain: ".example.com"), in: target)
        // The second joins the set's mirrors only after the forget began, as one made while it runs does.
        var mirrors: [M] = []
        guard let forgetting = M.forgetCopies(in: target.httpCookieStore, defaults: defaults, key: "first", others: { mirrors }) else {
            preconditionFailure("the first's copies of the last launch are remembered")
        }
        mirrors.append(second)
        var done = false
        Task { await forgetting.value; done = true }
        spin(10) { done }
        precondition(siteCookies(in: target)["session"] == nil, "the first's copy was not deleted")
        values = siteCookieValues(in: target, becoming: ["session": "s1", "prefs": "changed"])
        precondition(values == ["session": "s1", "prefs": "changed"], "after the first's copies went: \(values)")
    }

    /// siteCookiesRecopyDuringARunningPass: another extension's forget took a copy out of the shared store, and has it
    /// recopied while a pass runs that a panel waits for. The panel is answered only after a pass that started after the
    /// recopy, asked for at once: at its answer the copy is back.
    @MainActor
    static func siteCookiesRecopyDuringARunningPass() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1"), in: source)
        setSiteCookie(siteCookie("other", "o1"), in: source)
        var hook: (() -> Void)?
        let mirror = ExtensionCompatSiteCookies.Mirror(
            into: target.httpCookieStore, defaults: UserDefaults(suiteName: "nook-site-cookies-recopy-\(UUID().uuidString)")!,
            key: "mirror", log: { _ in hook?() })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        mirror.follow(source, isPrivate: false)
        let values = siteCookieValues(in: target, becoming: ["session": "s1", "other": "o1"])
        precondition(values == ["session": "s1", "other": "o1"], "the copy: \(values)")
        guard let copied = siteCookies(in: target)["session"] else { preconditionFailure("no copy of session") }
        // Another extension's forget took `session` out of the store; the mirror still has it as seen. The next pass copies
        // a change of `other`, and as it ends a panel waits and the forget has `session` recopied.
        deleteSiteCookie("session", in: target)
        precondition(siteCookies(in: target)["session"] == nil, "the copy was not taken out")
        setSiteCookie(siteCookie("other", "o2"), in: source)
        var seen: [String: String]?
        var recopied = Date()
        var answeredAfter: TimeInterval = -1
        hook = { [weak mirror] in
            hook = nil
            mirror?.whenCurrent(within: .seconds(5)) { _ in
                answeredAfter = Date().timeIntervalSince(recopied)
                target.httpCookieStore.getAllCookies { seen = Dictionary($0.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a }) }
            }
            recopied = Date()
            mirror?.recopy([copied])
        }
        mirror.sync(after: .zero)
        spin(10) { seen != nil }
        precondition(hook == nil && seen == ["session": "s1", "other": "o2"], "a panel would load with \(seen ?? [:])")
        precondition(answeredAfter >= 0 && answeredAfter < 0.8, "the pass after the recopy waited \(answeredAfter) s")
    }

    /// A mirror of the sites of claude.ai that counts the passes that wrote, and waits for the copy to be current.
    @MainActor
    static func countingSiteMirror(into target: WKWebsiteDataStore, _ wrote: @escaping () -> Void)
        -> (mirror: ExtensionCompatSiteCookies.Mirror, settled: () -> Void) {
        let mirror = ExtensionCompatSiteCookies.Mirror(
            into: target.httpCookieStore, defaults: UserDefaults(suiteName: "nook-site-cookies-samesite-\(UUID().uuidString)")!,
            key: "mirror", log: { _ in wrote() })
        mirror.hosts = [("claude.ai", true)]
        mirror.hasAccess = { _ in true }
        return (mirror, { [weak mirror] in
            var current: Bool?
            mirror?.whenCurrent(within: .seconds(10)) { current = $0 }
            spin(10) { current != nil }
            precondition(current == true, "the copy was not current within 10 s")
        })
    }

    /// siteCookiesCopiesCarryNoSameSite: the site is framed in an extension page, which WebKit takes for another site, so a
    /// copy carries no SameSite attribute, and in every other one it is the source's cookie: HttpOnly, Secure, the expiry,
    /// a host-only domain and a session cookie's lack of an expiry stay. The source keeps its attribute; a pass with
    /// nothing changed writes nothing; a copy nobody changed goes when its cookie leaves the source.
    @MainActor
    static func siteCookiesCopiesCarryNoSameSite() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("lax", "l1", httpOnly: true, expires: Date() + 3600, sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("strict", "s1", domain: "claude.ai", httpOnly: true, sameSite: .sameSiteStrict), in: source)
        var wrote = 0
        let (mirror, settled) = countingSiteMirror(into: target) { wrote += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        let original = siteCookies(in: source), copied = siteCookieList(in: target)
        precondition(copied.map(\.name).sorted() == ["lax", "strict"], "copy: \(copied.map(\.name).sorted())")
        for copy in copied {
            precondition(hasSameSite(original[copy.name]), "\(copy.name): the source lost its attribute")
            precondition(!hasSameSite(copy), "\(copy.name): the copy carries SameSite \(copy.sameSitePolicy?.rawValue ?? "")")
            let differing = attributesDiffering(copy, original[copy.name])
            precondition(differing.isEmpty, "\(copy.name): the copy differs in \(differing)")
        }
        precondition(copied.first { $0.name == "strict" }?.isSessionOnly == true, "a session cookie stays one")
        // Nothing changed: once every pass due has run, another one writes nothing.
        spin(0.3) { false }
        settled()
        let quiet = wrote
        mirror.sync(after: .zero)
        settled()
        precondition(wrote == quiet, "\(wrote - quiet) passes wrote with nothing changed")
        // Their cookies leave the source: the copies, which nobody changed, go too.
        deleteSiteCookie("lax", in: source)
        deleteSiteCookie("strict", in: source)
        spin(0.3) { false }
        settled()
        let left = siteCookies(in: target).keys.sorted()
        precondition(left.isEmpty, "copies nobody changed stayed: \(left)")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesSetInTheCopyLoseSameSite: while a panel holds a profile's session, a cookie of the sites that the site
    /// sets in the copy with a SameSite attribute, a new one or one over a copy, is rewritten without it after the wait,
    /// everything else as the site set it, and a panel waiting by then is answered after that. Another site's cookie is
    /// left as it is. Nothing is adopted: the site's cookie over a copy stays the extension's own when its cookie leaves the
    /// source. The rewrite leads to no other one. Held on nothing, or not held, a cookie set in the copy keeps its attribute.
    @MainActor
    static func siteCookiesSetInTheCopyLoseSameSite() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, expires: Date() + 3600, sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("elsewhere", "x", domain: ".example.com", sameSite: .sameSiteLax), in: target)
        var wrote = 0
        let (mirror, settled) = countingSiteMirror(into: target) { wrote += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        let copied = siteCookies(in: target).mapValues(\.value)
        precondition(copied == ["session": "s1", "elsewhere": "x"], "copy: \(copied)")
        // The framed site sets a cookie of its own and refreshes the session, both SameSite=Lax, straight into the copy.
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        setSiteCookie(siteCookie("session", "mine", httpOnly: true, expires: Date() + 7200, sameSite: .sameSiteLax), in: target)
        let asSet = siteCookies(in: target)
        precondition(hasSameSite(asSet["framed"]) && hasSameSite(asSet["session"]), "set without the attribute")
        // A panel that waits once the store has told of the change is answered after the rewrite.
        spin(0.3) { false }
        var atAnswer: [HTTPCookie]?
        mirror.whenCurrent(within: .seconds(5)) { _ in target.httpCookieStore.getAllCookies { atAnswer = $0 } }
        spin(10) { atAnswer != nil }
        let names = (atAnswer ?? []).map(\.name).sorted()
        precondition(names == ["elsewhere", "framed", "session"], "at the answer: \(names)")
        for cookie in atAnswer ?? [] where cookie.name != "elsewhere" {
            precondition(!hasSameSite(cookie), "\(cookie.name) kept its SameSite")
            let differing = attributesDiffering(cookie, asSet[cookie.name])
            precondition(differing.isEmpty, "\(cookie.name) differs from what the site set in \(differing)")
        }
        precondition(hasSameSite(atAnswer?.first { $0.name == "elsewhere" }), "another site's cookie was rewritten")
        // The rewrite's own writes lead to no other one.
        let rewrote = wrote
        spin(0.3) { false }
        settled()
        precondition(wrote == rewrote, "the rewrite led to \(wrote - rewrote) more")
        // The session leaves the source: the site's session in the copy is the extension's own and stays, so does its cookie.
        deleteSiteCookie("session", in: source)
        spin(0.3) { false }
        settled()
        let values = siteCookies(in: target).mapValues(\.value)
        precondition(values == ["elsewhere": "x", "framed": "f1", "session": "mine"], "the site's cookies were taken for copies: \(values)")
        // Held on nothing, then not held: a cookie set in the copy keeps its attribute, a pass asked for included.
        mirror.release()
        mirror.hold(nil, isPrivate: true)
        settled()
        func keepsItsAttribute(_ name: String) -> Bool {
            setSiteCookie(siteCookie(name, "v", sameSite: .sameSiteLax), in: target)
            spin(0.3) { false }
            mirror.sync(after: .zero)
            settled()
            return hasSameSite(siteCookies(in: target)[name])
        }
        precondition(keepsItsAttribute("private"), "rewritten while held on nothing")
        mirror.release()
        mirror.follow(source, isPrivate: false)
        settled()
        precondition(keepsItsAttribute("unheld"), "rewritten with no panel open")
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesCopySentAgainWithSameSiteIsStillACopy: the site sends a copy again as it is but for SameSite=Lax, and the
    /// source loses that cookie before the next pass: it is still the mirror's copy, and goes.
    @MainActor
    static func siteCookiesCopySentAgainWithSameSiteIsStillACopy() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        let expires = Date() + 3600
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, expires: expires, sameSite: .sameSiteLax), in: source)
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.hold(source, isPrivate: false)
        settled()
        precondition(siteCookies(in: target)["session"]?.value == "s1", "no copy")
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, expires: expires, sameSite: .sameSiteLax), in: target)
        deleteSiteCookie("session", in: source)
        spin(0.3) { false }
        settled()
        precondition(siteCookies(in: target)["session"] == nil, "a copy sent again with SameSite was taken for the site's own")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesCopyNotWatchedOnceReleased: released, the mirror no longer watches the copy: a cookie the site sets
    /// there with SameSite asks for no pass and keeps the attribute.
    @MainActor
    static func siteCookiesCopyNotWatchedOnceReleased() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", sameSite: .sameSiteLax), in: source)
        var passes = 0
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.passed = { passes += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        mirror.release()
        spin(0.3) { false }
        settled()
        let before = passes
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        spin(1.3) { false }
        precondition(passes == before, "released, a change in the copy asked for \(passes - before) passes")
        precondition(hasSameSite(siteCookies(in: target)["framed"]), "rewritten once released")
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesStoppedWatchesNothing: a mirror stopped, as when its extension unloads or before it is dropped, while a
    /// panel held it, watches neither store any more: once the pass the stop asks for has run, changes in the source and
    /// in the copy ask for nothing.
    @MainActor
    static func siteCookiesStoppedWatchesNothing() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", sameSite: .sameSiteLax), in: source)
        var passes = 0
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.passed = { passes += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        mirror.stop()
        spin(0.3) { false }
        settled()
        precondition(siteCookies(in: target).isEmpty, "the copy stayed: \(siteCookies(in: target).keys.sorted())")
        let before = passes
        setSiteCookie(siteCookie("session", "s2", sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        spin(1.3) { false }
        precondition(passes == before, "stopped, changes asked for \(passes - before) passes")
    }

    /// siteCookiesTwoMirrorsShareTheCopy: two extensions whose sites overlap, both held on one profile's store, copy into
    /// one store. A cookie the site sets there with SameSite on a host only one of them has is rewritten by that one, one
    /// on the host they share by either, and then nothing more runs. A change in the source reaches the copy, and the
    /// site's own cookie over the copies then stays as the site set it: neither mirror writes over it, nor runs on.
    @MainActor
    static func siteCookiesTwoMirrorsShareTheCopy() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", httpOnly: true, sameSite: .sameSiteLax), in: source)
        var passes = 0
        let (first, firstSettled) = countingSiteMirror(into: target) {}
        let (second, secondSettled) = countingSiteMirror(into: target) {}
        first.hosts = [("claude.ai", true), ("first.example", true)]
        second.hosts = [("claude.ai", true), ("second.example", true)]
        first.passed = { passes += 1 }
        second.passed = { passes += 1 }
        func settled() {
            spin(0.3) { false }
            firstSettled()
            secondSettled()
        }
        first.hold(source, isPrivate: false)
        second.hold(source, isPrivate: false)
        settled()
        precondition(siteCookies(in: target).mapValues(\.value) == ["session": "s1"], "copy: \(siteCookies(in: target).keys.sorted())")
        setSiteCookie(siteCookie("framedFirst", "f1", domain: ".first.example", sameSite: .sameSiteLax), in: target)
        setSiteCookie(siteCookie("framedSecond", "f2", domain: ".second.example", sameSite: .sameSiteLax), in: target)
        setSiteCookie(siteCookie("framed", "f", sameSite: .sameSiteLax), in: target)
        settled()
        var values = siteCookies(in: target)
        for name in ["framedFirst", "framedSecond", "framed"] {
            precondition(values[name] != nil && !hasSameSite(values[name]), "\(name) kept its SameSite or went")
        }
        var quiet = passes
        spin(1.3) { false }
        precondition(passes == quiet, "the rewrites led to \(passes - quiet) more passes")
        setSiteCookie(siteCookie("session", "s2", httpOnly: true, sameSite: .sameSiteLax), in: source)
        settled()
        precondition(siteCookies(in: target)["session"]?.value == "s2", "the source's change did not arrive")
        setSiteCookie(siteCookie("session", "mine", httpOnly: true, sameSite: .sameSiteLax), in: target)
        settled()
        quiet = passes
        spin(1.3) { false }
        values = siteCookies(in: target)
        precondition(values["session"]?.value == "mine" && !hasSameSite(values["session"]), "the site's session: \(values["session"]?.value ?? "gone")")
        precondition(passes == quiet, "\(passes - quiet) more passes")
        first.release()
        second.release()
        first.follow(nil, isPrivate: false)
        second.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesWithoutSameSiteCopiedAsTheyAre: a source cookie with neither Lax nor Strict, as one set without the
    /// attribute or with SameSite=None, is copied equal to the source's in every property the store gives, its SameSite
    /// as read back included, and is not written again by a later pass.
    @MainActor
    static func siteCookiesWithoutSameSiteCopiedAsTheyAre() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("plain", "p1", httpOnly: true, expires: Date() + 3600), in: source)
        setSiteCookie(siteCookie("none", "n1", sameSite: HTTPCookieStringPolicy(rawValue: "none")), in: source)
        let (mirror, settled) = countingSiteMirror(into: target) {}
        mirror.hold(source, isPrivate: false)
        settled()
        let original = siteCookies(in: source), copied = siteCookies(in: target)
        precondition(copied.keys.sorted() == ["none", "plain"], "copy: \(copied.keys.sorted())")
        for name in ["plain", "none"] {
            let differing = attributesDiffering(copied[name], original[name])
            precondition(differing.isEmpty && copied[name]?.sameSitePolicy == original[name]?.sameSitePolicy,
                         "\(name): the copy differs in \(differing), SameSite \(copied[name]?.sameSitePolicy?.rawValue ?? "nil")")
        }
        let changes = CookieChanges()
        target.httpCookieStore.add(changes)
        spin(0.3) { false }
        settled()
        changes.count = 0
        mirror.sync(after: .zero)
        settled()
        spin(0.3) { false }
        precondition(changes.count == 0, "a later pass wrote in the copy \(changes.count) times")
        target.httpCookieStore.remove(changes)
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesSetInTheCopyRewrittenAtOnce: while held, a cookie the site sets in the copy with SameSite is without it
    /// well inside half a second, which leads to no other write; a change in the source still waits its second.
    @MainActor
    static func siteCookiesSetInTheCopyRewrittenAtOnce() {
        let source = WKWebsiteDataStore.nonPersistent(), target = WKWebsiteDataStore.nonPersistent()
        setSiteCookie(siteCookie("session", "s1", sameSite: .sameSiteLax), in: source)
        var wrote = 0
        let (mirror, settled) = countingSiteMirror(into: target) { wrote += 1 }
        mirror.hold(source, isPrivate: false)
        settled()
        spin(0.3) { false }
        settled()
        // How long until the copy reads as `done` says, polled.
        func secondsUntil(_ done: ([String: HTTPCookie]) -> Bool) -> TimeInterval? {
            let start = Date()
            while Date().timeIntervalSince(start) < 3 {
                if done(siteCookies(in: target)) { return Date().timeIntervalSince(start) }
                spin(0.02) { false }
            }
            return nil
        }
        setSiteCookie(siteCookie("framed", "f1", sameSite: .sameSiteLax), in: target)
        let rewritten = secondsUntil { $0["framed"] != nil && !hasSameSite($0["framed"]) }
        precondition((rewritten ?? 9) < 0.5, "rewritten after \(rewritten ?? -1) s")
        let rewrote = wrote
        spin(0.3) { false }
        settled()
        precondition(wrote == rewrote, "the rewrite led to \(wrote - rewrote) more")
        setSiteCookie(siteCookie("session", "s2", sameSite: .sameSiteLax), in: source)
        let copied = secondsUntil { $0["session"]?.value == "s2" }
        precondition((copied ?? 0) >= 0.8, "the source's change arrived after \(copied ?? -1) s")
        // The site's cookie does not wait with a change in the source that waits its second.
        spin(0.3) { false }
        settled()
        setSiteCookie(siteCookie("session", "s3", sameSite: .sameSiteLax), in: source)
        setSiteCookie(siteCookie("framed", "f2", sameSite: .sameSiteLax), in: target)
        let along = secondsUntil { $0["framed"]?.value == "f2" && !hasSameSite($0["framed"]) }
        precondition((along ?? 9) < 0.5, "rewritten after \(along ?? -1) s with a change in the source waiting")
        mirror.release()
        mirror.follow(nil, isPrivate: false)
        spin(0.5) { false }
    }

    /// siteCookiesWaitIsBounded: what a panel waits for answers once: true when it ends in time, false at the limit when it
    /// does not, and nothing more when it ends after that.
    @MainActor
    static func siteCookiesWaitIsBounded() {
        var answers: [Bool] = []
        ExtensionCompatSiteCookies.whenDone(Task {}, within: .seconds(5)) { answers.append($0) }
        spin(2) { !answers.isEmpty }
        precondition(answers == [true], "ended in time: \(answers)")
        answers = []
        ExtensionCompatSiteCookies.whenDone(Task { try? await Task.sleep(for: .seconds(1.5)) }, within: .seconds(0.3)) { answers.append($0) }
        spin(3) { false }
        precondition(answers == [false], "past the limit: \(answers)")
    }

    /// hostedFrameQueueIsBounded: before the wrapper page is ready, at most 16 messages wait for the hosted frame, and at
    /// most the limit of one message in UTF-16 units together; one past either is dropped.
    static func hostedFrameQueueIsBounded() {
        typealias P = ExtensionCompatSidePanel
        precondition(P.hostedFrameMayQueue(10, behind: 0, of: 0, limit: 100))
        precondition(P.hostedFrameMayQueue(10, behind: 15, of: 90, limit: 100), "the 16th, to the limit")
        precondition(!P.hostedFrameMayQueue(0, behind: 16, of: 0, limit: 100), "a 17th")
        precondition(!P.hostedFrameMayQueue(11, behind: 1, of: 90, limit: 100), "past the limit together")
        precondition(P.hostedFrameMayQueue(100, behind: 0, of: 0, limit: 100) && !P.hostedFrameMayQueue(101, behind: 0, of: 0, limit: 100))
        // A panel that posts in a loop before the wrapper loads: what waits stays bounded.
        var waiting = 0, units = 0
        for _ in 0..<1000 where P.hostedFrameMayQueue(7, behind: waiting, of: units, limit: 100) {
            waiting += 1
            units += 7
        }
        precondition(waiting == 14 && units == 98, "\(waiting) messages, \(units) units")
    }

    /// hostedFrameQueryEncodesPlus: the wrapper page reads its query with URLSearchParams, where a bare `+` is a space; each
    /// value comes back as given, `+`, `&`, `=` and `#` included, and an attribute of another kind or too long is left out,
    /// but for `sandbox`: one the wrapper cannot pass on gives no query, so the frame is not hosted rather than unsandboxed.
    @MainActor
    static func hostedFrameQueryEncodesPlus() {
        typealias P = ExtensionCompatSidePanel
        let address = URL(string: "https://claude.ai/cic/new?q=a+b&x=1#top")!
        guard let query = P.hostedFrameQuery(address, attributes: [
            "allow": "clipboard-read; microphone", "name": "a+b=c&d", "sandbox": "allow-scripts allow-same-origin",
            "referrerpolicy": String(repeating: "x", count: 5000),
        ]) else { preconditionFailure("no query") }
        precondition(!query.contains("+"), query)
        // As URLSearchParams reads it: '+' is a space, then percent-decoding.
        var read: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }
            read[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        precondition(read == ["src": address.absoluteString, "allow": "clipboard-read; microphone", "name": "a+b=c&d",
                              "sandbox": "allow-scripts allow-same-origin"], "\(read)")
        precondition(P.hostedFrameQuery(address, attributes: ["sandbox": 42]) == nil, "a sandbox of another kind was dropped")
        precondition(P.hostedFrameQuery(address, attributes: ["sandbox": "allow-scripts" + String(repeating: " ", count: 4100)]) == nil,
                     "a sandbox too long was dropped")
        precondition(P.hostedFrameQuery(address, attributes: ["sandbox": String(repeating: "x", count: 4096)]) != nil)
        precondition(P.hostedFrameQuery(address, attributes: ["allow": 42, "name": String(repeating: "x", count: 4097)]) != nil)
    }

    /// hostedFrameOriginIsOneOfTheSites: a message from the framed page is passed on only with an origin that page can
    /// have, an https origin of one of the extension's sites (their hosts come from https patterns only), with no path,
    /// query, fragment or user.
    static func hostedFrameOriginIsOneOfTheSites() {
        let hosts: [(host: String, subdomains: Bool)] = [("claude.ai", false), ("example.com", true)]
        for origin in ["https://claude.ai", "HTTPS://claude.ai", "https://a.example.com", "https://claude.ai:443"] {
            precondition(ExtensionCompatSiteCookies.isSiteOrigin(origin, hosts), origin)
        }
        for origin in ["http://claude.ai", "http://a.example.com", "https://evil.ai", "https://claude.ai.evil.com", "https://claude.ai/x",
                       "https://claude.ai?q", "https://claude.ai#x", "https://u@claude.ai", "https://u:p@claude.ai", "webkit-extension://claude.ai",
                       "https://claude.ai:8443", "https://a.example.com:444",
                       "chrome-extension://abc", "null", ""] {
            precondition(!ExtensionCompatSiteCookies.isSiteOrigin(origin, hosts), origin)
        }
    }
}

/// A view whose first responder changes the keyboard gate judges, counting how often it took the keyboard.
@MainActor
private final class GateView: NSView, KeyboardHolder {
    weak var gate: ExtensionCompatKeyboard?
    var became = 0
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        guard gate?.mayBecomeFirstResponder(self) ?? true else { return false }
        became += 1
        return true
    }
}

/// Counts the changes a cookie store tells of.
@MainActor
private final class CookieChanges: NSObject, WKHTTPCookieStoreObserver {
    var count = 0
    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        MainActor.assumeIsolated { count += 1 }
    }
}
