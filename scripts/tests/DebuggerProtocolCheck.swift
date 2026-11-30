// Licensed under GPL-3.0. See LICENSE.
//
//  DebuggerProtocolCheck.swift
//  Nook
//
//  chrome.debugger's CDP commands on real web views: where clicks, wheels and keys land, what a
//  screenshot and Runtime.evaluate return, and that driving a background page never takes the
//  person's key window, first responder or typing. Also measures the input routing recorded at
//  the top of DebuggerProtocol.swift. By default it activates nothing and opens no menu, and skips
//  the cases that need the person's window truly key or a native menu; with NOOK_CHECKS_KEYBOARD=1
//  in the environment it runs them too, activating itself for a few seconds, which takes this
//  Mac's keyboard meanwhile. Compiles the shipped source:
//
//    swiftc Nook/Managers/ExtensionManager/DebuggerProtocol.swift scripts/tests/DebuggerProtocolCheck.swift \
//           -o /tmp/debugger-protocol-check && /tmp/debugger-protocol-check
//

import AppKit
import WebKit

/// The person's window; counts the keys AppKit hands it.
final class PersonWindow: NSWindow {
    var keys = 0
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown { keys += 1 }
        super.sendEvent(event)
    }
}

/// Keeps the key-downs it is handed, and handles none.
final class KeyCatcher: WKWebView {
    var keyDowns: [NSEvent] = []
    override func keyDown(with event: NSEvent) { keyDowns.append(event) }
}

/// Hosts the driven page off screen, as decided in DebuggerProtocol.swift; must never become key.
final class DrivenPanel: NSPanel {
    var keyRequests = 0
    override func makeKey() { keyRequests += 1; super.makeKey() }
    override func becomeKey() { keyRequests += 1; super.becomeKey() }
}

/// Holds the page's alert open until told: the page then runs no script.
final class DialogHolder: NSObject, WKUIDelegate {
    var held: (() -> Void)?
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        held = completionHandler
    }
}

final class MenuProbe: NSObject {
    var fired = 0
    @objc func fire(_ sender: Any?) { fired += 1 }
}

@MainActor
final class Loaded: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Never>?

    func navigate(_ start: () -> Void) async {
        await withCheckedContinuation { continuation = $0; start() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }
}

@main
struct DebuggerProtocolCheck {
    static let fixture = """
        <!doctype html>
        <style>
          body { margin: 0; height: 3000px; background: #fff }
          #target { position: absolute; left: 40px; top: 500px; width: 120px; height: 60px; background: #c00; border: 0 }
          #mark { position: absolute; left: 300px; top: 450px; width: 200px; height: 100px; background: #00c }
          #field { position: absolute; left: 40px; top: 600px; width: 200px; height: 24px }
          #quiet { position: absolute; left: 300px; top: 600px; width: 100px; height: 40px; background: #0c0 }
        </style>
        <button id=target>target</button>
        <div id=mark></div>
        <div id=quiet oncontextmenu="event.preventDefault()"></div>
        <form onsubmit="event.preventDefault(); log.push(['submit'])"><input id=field></form>
        <script>
          window.log = [];
          for (const type of ['click', 'mousedown', 'mouseup', 'mousemove', 'contextmenu', 'keydown', 'input', 'wheel'])
            addEventListener(type, e => log.push([type, e.target.id, e.isTrusted, e.clientX, e.clientY, e.key]), true);
        </script>
        """

    @MainActor static func main() {
        // Launched by the frontmost app, an accessory process that orders a window in soon after launch is
        // activated by macOS, even with orderBack; a prohibited one is never activated.
        NSApplication.shared.setActivationPolicy(takesKeyboard ? .accessory : .prohibited)
        Task { @MainActor in
            await run()
            print("DebuggerProtocolCheck passed" + (skipped.isEmpty ? "" : "; without NOOK_CHECKS_KEYBOARD=1 it skipped "
                                                    + "\(skipped.count) cases that need a key window or a native menu: " + skipped.joined(separator: ", ")))
            exit(0)
        }
        NSApp.run()
    }

    /// NOOK_CHECKS_KEYBOARD=1: the cases that need the person's window truly key, or open a native menu, run too.
    static let takesKeyboard = ProcessInfo.processInfo.environment["NOOK_CHECKS_KEYBOARD"] == "1"
    @MainActor static var skipped: [String] = []

    /// A case that activates this program or opens a native menu, which takes this Mac's keyboard: run on request only.
    @MainActor static func withKeyboard(_ name: String, _ body: () async -> Void) async {
        guard takesKeyboard else { return skipped.append(name) }
        await body()
    }

    @MainActor static func run() async {
        // The person: a window whose text view has the focus, key when the keyboard cases run, and a menu item on Cmd-J.
        let probe = MenuProbe()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu!.addItem(withTitle: "Probe", action: #selector(MenuProbe.fire(_:)), keyEquivalent: "j").target = probe
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu!.addItem(appItem)
        let person = PersonWindow(contentRect: NSRect(x: -7000, y: -7000, width: 800, height: 600),
                                  styleMask: [.titled], backing: .buffered, defer: false)
        person.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 500, width: 800, height: 100))
        person.contentView!.addSubview(text)
        person.makeFirstResponder(text)
        if takesKeyboard {
            person.makeKeyAndOrderFront(nil)
            let deadline = Date() + 5
            while !person.isKeyWindow && Date() < deadline {
                NSApp.activate(ignoringOtherApps: true)
                await pause(0.2)
            }
            precondition(person.isKeyWindow, "could not make the person's window key, so focus is not measured")
        } else {
            person.orderBack(nil)
        }

        // The driven page, hosted as DebuggerProtocol.swift's decision says: first responder of
        // its own off-screen panel that cannot become key.
        let panel = DrivenPanel(contentRect: NSRect(x: -6000, y: -6000, width: 800, height: 600),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let web = WKWebView(frame: panel.contentView!.bounds)
        panel.contentView!.addSubview(web)
        panel.orderBack(nil)
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await loaded.navigate { web.loadHTMLString(fixture, baseURL: URL(string: "https://example.test/")) }
        panel.makeFirstResponder(web)

        // The other hosting measured: hidden in the person's key window, like AgentPageHostView.
        let host = NSView(frame: person.contentView!.bounds.offsetBy(dx: -20_000, dy: 0))
        host.alphaValue = 0
        host.clipsToBounds = true
        person.contentView!.addSubview(host, positioned: .below, relativeTo: nil)
        let hidden = WKWebView(frame: host.bounds)
        host.addSubview(hidden)
        let hiddenLoaded = Loaded()
        hidden.navigationDelegate = hiddenLoaded
        await hiddenLoaded.navigate { hidden.loadHTMLString(fixture, baseURL: URL(string: "https://example.test/")) }

        await routing(panel: web, hidden: hidden, person: person, text: text)
        await clickLandsAtCSSPoint(web)
        await withKeyboard("contextMenuPressesReachPage") { await contextMenuPressesReachPage(web) }
        await preventedRightPressAnswers(web)
        await withKeyboard("personsMenuStaysOpen") { await personsMenuStaysOpen(web, text: text) }
        await typesIntoFocusedInput(web)
        await insertTextFillsValue(web)
        await keysThenTextKeepOrder(web)
        await clickThenEvaluateSeesIt(web)
        await wheelThenEvaluateSeesIt(web)
        await inputAnswersWhenPageIsBusy(web)
        await rightPressAnswersWhenPageIsHeld()
        await editingCommandsRun(web)
        await boundKeyRunsOnce(web)
        await unknownCommandIsIgnored(web)
        await cancelledKeydownSkipsCommands(web)
        await screenshotNotBlank(web)
        await evaluateReturnsByValue(web)
        await replModeThroughBlocks(web)
        await unknownMethod(web)
        await withKeyboard("backgroundTabKeepsUserFocus") {
            await backgroundTabKeepsUserFocus(web, person: person, text: text, panel: panel, probe: probe)
        }
        await sentKeysAreKnown()
        await frameTreeFollowsDocument(web, loaded: loaded)
    }

    /// The input routing DebuggerProtocol.swift's header records. A failure here means WebKit
    /// changed and that decision must be measured again.
    @MainActor static func routing(panel: WKWebView, hidden: WKWebView, person: NSWindow, text: NSTextView) async {
        for (name, view) in [("panel", panel), ("person's window", hidden)] {
            await js("scrollTo(0, 400); document.activeElement.blur(); field.value = ''; log.length = 0", view)
            // (a) A native click lands, trusted, on the element at the point, first responder or not.
            await click(100, 130, view)
            await expect("log.some(e => e[0] == 'click' && e[1] == 'target' && e[2])", view, "(a) \(name): no trusted click")
            // (c) insertText reaches the focused field without first responder.
            await js("field.focus()", view)
            if view === hidden {
                precondition(person.firstResponder === hidden,
                             "page focus no longer takes the person's first responder: the hidden host may be usable")
                person.makeFirstResponder(text)
            }
            _ = await cdp("Input.insertText", ["text": "xyz"], view)
            await expect("field.value == 'xyz'", view, "(c) \(name): insertText did not fill the field")
            // (b) Keys arrive, trusted, everywhere, but only type into a first responder.
            await press("a", code: "KeyA", text: "a", view)
            await expect("log.some(e => e[0] == 'keydown' && e[5] == 'a' && e[2])", view, "(b) \(name): no trusted keydown")
            await pause(0.3)
            let typed = await js("return field.value", view) as? String
            precondition(typed == (view === panel ? "xyza" : "xyz"), "(b) \(name): keys typed \(typed ?? "nil")")
        }
        precondition(person.firstResponder === text && text.string.isEmpty, "the person's typing was touched")
    }

    @MainActor static func clickLandsAtCSSPoint(_ web: WKWebView) async {
        web.pageZoom = 1.25
        // Page zoom alone, then with pinch magnification and a mini window's top inset.
        for (magnification, inset) in [(1.0, 0.0), (1.3, 0.0), (1.0, 60.0), (1.3, 60.0)] {
            let setup = "magnification \(magnification), inset \(inset)"
            web.magnification = magnification
            if #available(macOS 26, *) { web.obscuredContentInsets = NSEdgeInsets(top: inset, left: 0, bottom: 0, right: 0) }
            await js("document.activeElement.blur(); scrollTo(0, 400); log.length = 0", web)
            await expect("scrollY == 400", web, "scroll at \(setup)")
            let hit = await js("return document.elementFromPoint(100, 130).id", web) as? String
            precondition(hit == "target", "elementFromPoint(100, 130) is \(hit ?? "nil") at \(setup)")
            await click(100, 130, web)
            await expect("log.some(e => e[0] == 'mousemove' && e[2] && Math.abs(e[3] - 100) <= 1 && Math.abs(e[4] - 130) <= 1)",
                         web, "no trusted mousemove at (100, 130) at \(setup)")
            await expect("log.some(e => e[0] == 'click' && e[1] == 'target' && e[2] && Math.abs(e[3] - 100) <= 1 && Math.abs(e[4] - 130) <= 1)",
                         web, "the click did not land on #target at (100, 130) at \(setup)")
        }
        // WebKit drops a wheel sent right after the page's own scrollTo (measured: 8 of 8 at once, 0 of 8 after 0.3 s).
        await pause(0.3)
        _ = await cdp("Input.dispatchMouseEvent", ["type": "mouseWheel", "x": 100, "y": 130, "deltaX": 0, "deltaY": 200], web)
        // WebKit scrolls first, so the wheel event targets what is under the point afterwards.
        await expect("log.some(e => e[0] == 'wheel' && e[2]) && Math.abs(scrollY - 600) <= 2", web,
                     "the wheel did not scroll 200 CSS px at magnification 1.3, inset 60")
        web.magnification = 1
        if #available(macOS 26, *) { web.obscuredContentInsets = NSEdgeInsets() }
        await js("scrollTo(0, 400); log.length = 0", web)
        await expect("scrollY == 400", web, "scroll back")

        // Without clickCount, which CDP defaults to 0, a press and release are no click.
        for type in ["mousePressed", "mouseReleased"] {
            _ = await cdp("Input.dispatchMouseEvent", ["type": type, "x": 100, "y": 130, "button": "left"], web)
        }
        await expect("log.some(e => e[0] == 'mouseup' && e[1] == 'target')", web, "no mouseup")
        await pause(0.2)
        let clicked = await js("return log.some(e => e[0] == 'click')", web) as? Bool
        precondition(clicked == false, "a press counted 0 clicked")
    }

    /// A right press and a Control-click reach the page; the menu WebKit then opens must not stay up.
    @MainActor static func contextMenuPressesReachPage(_ web: WKWebView) async {
        await js("document.activeElement.blur(); scrollTo(0, 400); log.length = 0", web)
        await expect("scrollY == 400", web, "scroll")
        await click(100, 130, button: "right", web)
        await expect("log.some(e => e[0] == 'contextmenu' && e[1] == 'target' && e[2])", web, "no trusted contextmenu")
        await js("log.length = 0", web)
        await click(100, 130, modifiers: 2, web)
        await expect("log.some(e => e[0] == 'contextmenu' && e[1] == 'target' && e[2])", web, "no contextmenu on Control-click")
    }

    /// The menu guard is off as soon as the page has handled a right press itself: the press returns at once, with a
    /// trusted contextmenu on the element. The page prevents its menu, so none opens.
    @MainActor static func preventedRightPressAnswers(_ web: WKWebView) async {
        await js("log.length = 0", web)
        let pressed = Date()
        await click(350, 220, button: "right", web)
        let took = Date().timeIntervalSince(pressed)
        precondition(took < 0.4, "a right press the page prevented held the guard \(took) s")
        await expect("log.some(e => e[0] == 'contextmenu' && e[1] == 'quiet' && e[2])", web, "no contextmenu on #quiet")
    }

    /// After such a press, a menu the app opens 100 ms later stays open.
    @MainActor static func personsMenuStaysOpen(_ web: WKWebView, text: NSTextView) async {
        await preventedRightPressAnswers(web)
        await pause(0.1)
        let menu = NSMenu()
        menu.addItem(withTitle: "Person's menu", action: nil, keyEquivalent: "")
        menu.perform(#selector(NSMenu.cancelTracking), with: nil, afterDelay: 0.4, inModes: [.eventTracking])
        let opened = Date()
        menu.popUp(positioning: nil, at: .zero, in: text)
        let open = Date().timeIntervalSince(opened)
        precondition(open >= 0.35, "the person's menu closed after \(open) s")
    }

    @MainActor static func typesIntoFocusedInput(_ web: WKWebView) async {
        await js("field.value = ''; log.length = 0", web)
        await click(60, 212, web)
        await expect("document.activeElement == field", web, "a click did not focus the field")
        await press("a", code: "KeyA", text: "a", web)
        await press("b", code: "KeyB", text: "b", web)
        await press("Backspace", code: "Backspace", web)
        await expect("field.value == 'a'", web, "a, b, Backspace did not leave 'a'")
        await press("Enter", code: "Enter", text: "\r", web)
        await expect("log.some(e => e[0] == 'submit')", web, "Enter did not submit the form")
        await expect("log.filter(e => e[0] == 'keydown').every(e => e[2])", web, "a keydown was not trusted")
    }

    @MainActor static func insertTextFillsValue(_ web: WKWebView) async {
        await js("field.value = ''; field.focus()", web)
        _ = await cdp("Input.insertText", ["text": "héllo 👋"], web)
        await expect("field.value == 'héllo 👋'", web, "insertText")
    }

    /// The page's value read back once a command has answered, of `Runtime.evaluate`.
    @MainActor static func evaluated(_ expression: String, _ view: WKWebView) async -> Any? {
        ((await cdp("Runtime.evaluate", ["expression": expression, "returnByValue": true], view))["result"] as? [String: Any])?["value"]
    }

    /// A page slow to handle keys still gets them before what the client sends next: WebKit queues key events
    /// until the page has handled the one before, and sends inserted text and evaluations at once.
    @MainActor static func keysThenTextKeepOrder(_ web: WKWebView) async {
        await js("window.slow = () => { const t = performance.now(); while (performance.now() - t < 30); }; addEventListener('keydown', slow, true)", web)
        var held: [String] = []
        for _ in 1...20 {
            await js("field.value = ''; field.focus()", web)
            await press("a", code: "KeyA", text: "a", web)
            await press("b", code: "KeyB", text: "b", web)
            await press("Backspace", code: "Backspace", web)
            _ = await cdp("Input.insertText", ["text": "XYZ"], web)
            held.append(await evaluated("field.value", web) as? String ?? "nil")
        }
        await js("removeEventListener('keydown', slow, true)", web)
        precondition(held.allSatisfy { $0 == "aXYZ" }, "a, b, Backspace, insertText out of order; the field held \(held)")
    }

    /// A click a slow page handles has landed by the time the client evaluates right after it.
    @MainActor static func clickThenEvaluateSeesIt(_ web: WKWebView) async {
        await js("""
            document.activeElement.blur(); scrollTo(0, 400); window.clicks = 0; window.count = () => clicks++;
            window.slow = () => { const t = performance.now(); while (performance.now() - t < 30); };
            addEventListener('mousedown', slow, true); target.addEventListener('click', count)
            """, web)
        await expect("scrollY == 400", web, "scroll")
        var counted: [Int] = []
        for _ in 1...20 {
            await click(100, 130, web)
            counted.append(await evaluated("clicks", web) as? Int ?? -1)
        }
        await js("removeEventListener('mousedown', slow, true); target.removeEventListener('click', count)", web)
        precondition(counted == Array(1...20), "a click did not land before the next command; the counter read \(counted)")
    }

    /// A wheel has reached the page's listener by the time the client evaluates right after it. Whether its scroll has
    /// landed is printed, not asserted: WebKit routes wheels apart from keys and mouse buttons. Measured 2026-11-27, 20
    /// of 20 rounds: with a non-passive listener the scroll lands after the answer; with a passive one, before.
    @MainActor static func wheelThenEvaluateSeesIt(_ web: WKWebView) async {
        await js("""
            document.activeElement.blur(); window.wheels = 0;
            window.slow = () => { wheels++; const t = performance.now(); while (performance.now() - t < 30); };
            addEventListener('wheel', slow, {capture: true, passive: false})
            """, web)
        var seen: [[Int]] = []
        for _ in 1...20 {
            await js("scrollTo(0, 400)", web)
            // WebKit drops a wheel sent right after the page's own scrollTo (see clickLandsAtCSSPoint).
            await pause(0.3)
            _ = await cdp("Input.dispatchMouseEvent", ["type": "mouseWheel", "x": 100, "y": 130, "deltaX": 0, "deltaY": 100], web)
            seen.append((await evaluated("[Math.round(scrollY), wheels]", web) as? [Int]) ?? [])
        }
        await js("removeEventListener('wheel', slow, {capture: true})", web)
        let scrolled = seen.filter { $0.count == 2 && abs($0[0] - 500) <= 2 }.count
        let heard = seen.enumerated().filter { $1.count == 2 && $1[1] == $0 + 1 }.count
        print("wheel, then Runtime.evaluate at once, non-passive listener taking 30 ms: scrolled in \(scrolled) of 20 rounds, listener had run in \(heard) of 20")
        precondition(heard == 20, "a wheel had not reached the page before the next command; [scrollY, wheels] read \(seen)")
    }

    /// A page that cannot handle a key for 2 s holds its command at most 500 ms, and the next one still works.
    @MainActor static func inputAnswersWhenPageIsBusy(_ web: WKWebView) async {
        await js("""
            document.activeElement.blur(); window.busyKeys = 0;
            window.busy = () => { busyKeys++; const t = performance.now(); while (performance.now() - t < 2000); };
            addEventListener('keydown', busy, true)
            """, web)
        let sent = Date()
        _ = await cdp("Input.dispatchKeyEvent", ["type": "rawKeyDown", "key": "Escape", "code": "Escape"], web)
        let took = Date().timeIntervalSince(sent)
        precondition(took < 1, "a key-down to a busy page answered after \(took) s")
        // Queued behind the busy key-down, the key-up runs out the bound too.
        let upSent = Date()
        _ = await cdp("Input.dispatchKeyEvent", ["type": "keyUp", "key": "Escape", "code": "Escape"], web)
        let upTook = Date().timeIntervalSince(upSent)
        precondition(upTook < 1, "the key-up after a busy key-down answered after \(upTook) s")
        let keys = await evaluated("removeEventListener('keydown', busy, true), busyKeys", web) as? Int
        precondition(keys == 1, "after a busy key-down the page counted \(keys ?? -1) keys")

        // A key with editing commands to a busy page answers within the same bound and carries out none of them: the page
        // could not say in time whether it cancelled the key. The next command still works.
        await field("busy", web)
        await js("busyKeys = 0; addEventListener('keydown', busy, true)", web)
        let commandSent = Date()
        _ = await cdp("Input.dispatchKeyEvent", ["type": "keyDown", "key": "a", "code": "KeyA", "text": "a", "modifiers": 4,
                                                 "commands": ["selectAll"]], web)
        let commandTook = Date().timeIntervalSince(commandSent)
        precondition(commandTook < 1, "a key with commands to a busy page answered after \(commandTook) s")
        _ = await cdp("Input.dispatchKeyEvent", ["type": "keyUp", "key": "a", "code": "KeyA", "modifiers": 4], web)
        let busyCount = await evaluated("removeEventListener('keydown', busy, true), busyKeys", web) as? Int
        try? await Task.sleep(for: .milliseconds(300))
        let state = await fieldState(web)
        precondition(busyCount == 1 && state == "busy|4-4", "a busy page's key carried out its commands: \(state), \(busyCount ?? -1) keys")
    }

    /// The field holding `value`, focused, its caret at `caret` (the end by default), and the page's log empty.
    @MainActor static func field(_ value: String, select range: (Int, Int)? = nil, _ web: WKWebView) async {
        let (start, end) = range ?? (value.count, value.count)
        await js("document.activeElement.blur(); field.value = '\(value)'; field.focus(); field.setSelectionRange(\(start), \(end)); log.length = 0", web)
    }

    /// The field's value and selection, as `value|start-end`.
    @MainActor static func fieldState(_ web: WKWebView) async -> String {
        await js("return field.value + '|' + field.selectionStart + '-' + field.selectionEnd", web) as? String ?? "nil"
    }

    /// A client's `commands` are carried out when its key has no binding of its own (AppKit reads it as
    /// `noop:`, as for the Cmd-letter shortcuts), once the page has handled the key-down. copy, cut and paste stay out of
    /// these checks: they would touch the person's clipboard.
    @MainActor static func editingCommandsRun(_ web: WKWebView) async {
        await field("hello world", web)
        await press("a", code: "KeyA", text: "a", modifiers: 4, web)
        var state = await fieldState(web)
        precondition(state == "hello world|11-11", "Cmd+A without commands changed the field: \(state)")
        await press("a", code: "KeyA", text: "a", modifiers: 4, commands: ["selectAll"], web)
        state = await fieldState(web)
        precondition(state == "hello world|0-11", "Cmd+A with selectAll selected \(state)")
        // A shifted shortcut sent without text: its code and modifiers name it, whatever case its key reads in.
        await field("hello world", web)
        await press("A", code: "KeyA", modifiers: 12, commands: ["selectAll"], web)
        state = await fieldState(web)
        precondition(state == "hello world|0-11", "Shift+Cmd+A without text, with selectAll, selected \(state)")
        await press("Backspace", code: "Backspace", web)
        state = await fieldState(web)
        precondition(state == "|0-0", "selectAll, then Backspace, left \(state)")
        await field("hello world", select: (0, 6), web)
        await press("d", code: "KeyD", text: "d", modifiers: 4, commands: ["delete"], web)
        state = await fieldState(web)
        precondition(state == "world|0-0", "delete with a selection left \(state)")
    }

    /// A key bound to a command of its own runs it once: WebKit does, and Nook adds nothing to it.
    @MainActor static func boundKeyRunsOnce(_ web: WKWebView) async {
        await field("one two three", web)
        await press("Backspace", code: "Backspace", modifiers: 1, commands: ["deleteWordBackward"], web)
        var state = await fieldState(web)
        precondition(state == "one two |8-8", "alt+Backspace with deleteWordBackward left \(state)")
        await field("one two three", web)
        await press("ArrowLeft", code: "ArrowLeft", modifiers: 8, commands: ["moveLeftAndModifySelection"], web)
        state = await fieldState(web)
        precondition(state == "one two three|12-13", "shift+ArrowLeft with moveLeftAndModifySelection selected \(state)")
        // A name on the table, sent with a bound key, adds nothing to the key's own command (Ctrl+A: to the line's start).
        await field("hello world", web)
        await press("a", code: "KeyA", text: "a", modifiers: 2, commands: ["selectAll"], web)
        state = await fieldState(web)
        precondition(state == "hello world|0-0", "Ctrl+A with selectAll selected \(state)")
    }

    /// A name off the table is never an action, whatever it is: nothing happens, nothing hangs, and the key still arrives.
    @MainActor static func unknownCommandIsIgnored(_ web: WKWebView) async {
        await field("xy", web)
        await press("q", code: "KeyQ", text: "q", web)
        let names = ["undo", "redo", "terminate", "print", "performClose", "removeFromSuperview", "showContextMenuForSelection",
                     "insertText", "doCommandBySelector", "selectAll:"]
        let sent = Date()
        await press("a", code: "KeyA", text: "a", modifiers: 4, commands: names, web)
        let took = Date().timeIntervalSince(sent)
        let state = await fieldState(web)
        precondition(state == "xyq|3-3" && took < 1, "commands off the table did something: \(state) after \(took) s")
        await expect("log.some(e => e[0] == 'keydown' && e[5] == 'a')", web, "the key with unknown commands did not arrive")
        precondition(web.superview != nil && web.window?.isVisible == true, "the driven view or its panel went")
    }

    /// A key-down the page cancelled carries out none of its commands.
    @MainActor static func cancelledKeydownSkipsCommands(_ web: WKWebView) async {
        await field("hello world", web)
        await js("window.cancel = e => { if (e.metaKey) e.preventDefault() }; addEventListener('keydown', cancel)", web)
        await press("a", code: "KeyA", text: "a", modifiers: 4, commands: ["selectAll"], web)
        await expect("log.some(e => e[0] == 'keydown' && e[5] == 'a')", web, "the cancelled key did not arrive")
        let state = await fieldState(web)
        await js("removeEventListener('keydown', cancel)", web)
        precondition(state == "hello world|11-11", "a cancelled key-down carried out its commands: \(state)")
    }

    /// A right press on a page an alert holds answers within its bound: the page cannot say whether it handled the press
    /// until the alert closes, and the session's next input must not wait for that.
    @MainActor static func rightPressAnswersWhenPageIsHeld() async {
        let panel = DrivenPanel(contentRect: NSRect(x: -6000, y: -5000, width: 400, height: 300),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        panel.contentView = view
        panel.orderBack(nil)
        let holder = DialogHolder(), loaded = Loaded()
        view.uiDelegate = holder
        view.navigationDelegate = loaded
        // No menu may open once the alert lets the press through.
        await loaded.navigate { view.loadHTMLString("<body oncontextmenu='event.preventDefault()'>held</body>", baseURL: nil) }
        // Not awaited: the page answers nothing more while its alert is open.
        view.evaluateJavaScript("setTimeout(() => alert('held'), 0); 0", completionHandler: nil)
        for _ in 0..<100 where holder.held == nil { await pause(0.05) }
        precondition(holder.held != nil, "the alert never opened")
        let started = Date()
        var answered = false
        Task { @MainActor in
            _ = try? await DebuggerProtocol.run("Input.dispatchMouseEvent", ["type": "mousePressed", "x": 50, "y": 50, "button": "right",
                                                                            "clickCount": 1], in: view)
            answered = true
        }
        for _ in 0..<100 where !answered { await pause(0.05) }
        precondition(answered, "a right press on a page an alert holds never answered")
        let took = Date().timeIntervalSince(started)
        precondition(took < 3, "a right press on a page an alert holds took \(took) s")
        holder.held?()
        _ = try? await DebuggerProtocol.run("Input.dispatchMouseEvent", ["type": "mouseReleased", "x": 50, "y": 50, "button": "right",
                                                                        "clickCount": 1], in: view)
        panel.close()
    }

    @MainActor static func screenshotNotBlank(_ web: WKWebView) async {
        let backing = web.window!.backingScaleFactor
        let full = image(await cdp("Page.captureScreenshot", ["format": "png"], web))
        precondition(full.pixelsWide == Int(web.bounds.width * backing), "viewport capture is \(full.pixelsWide) px wide")
        var colors = Set<[Int]>()
        for x in stride(from: 0, to: full.pixelsWide, by: 8) {
            for y in stride(from: 0, to: full.pixelsHigh, by: 8) { colors.insert(pixel(full, x, y)) }
        }
        precondition(colors.count > 1, "the background page captured blank")

        // clip is in document CSS px (the extension sends scrollX/scrollY); #mark covers it. Also
        // with pinch magnification and a top inset, which leave devicePixelRatio alone.
        let ratio = await js("return devicePixelRatio", web) as! Double
        for (magnification, inset) in [(1.0, 0.0), (1.3, 60.0)] {
            web.magnification = magnification
            if #available(macOS 26, *) { web.obscuredContentInsets = NSEdgeInsets(top: inset, left: 0, bottom: 0, right: 0) }
            await js("scrollTo(0, 400)", web)
            await expect("scrollY == 400", web, "scroll")
            let clipped = image(await cdp("Page.captureScreenshot", [
                "format": "png", "clip": ["x": 320, "y": 470, "width": 100, "height": 50, "scale": 0.5]], web))
            precondition(abs(Double(clipped.pixelsWide) - 100 * ratio * 0.5) <= 1 && abs(Double(clipped.pixelsHigh) - 50 * ratio * 0.5) <= 1,
                         "clip is \(clipped.pixelsWide)x\(clipped.pixelsHigh), expected 100x50 CSS px at \(ratio) x 0.5, magnification \(magnification)")
            let center = pixel(clipped, clipped.pixelsWide / 2, clipped.pixelsHigh / 2)
            precondition(center[0] < 60 && center[2] > 150, "clip missed #mark at magnification \(magnification): \(center)")
        }
        web.magnification = 1
        if #available(macOS 26, *) { web.obscuredContentInsets = NSEdgeInsets() }
        // A clip past the viewport's right edge keeps only what is on screen.
        let edge = image(await cdp("Page.captureScreenshot", [
            "format": "png", "clip": ["x": 640 - 50, "y": 420, "width": 100, "height": 50, "scale": 1]], web))
        precondition(abs(Double(edge.pixelsWide) - 50 * ratio) <= 1, "edge clip is \(edge.pixelsWide) px wide")
        // clip.scale is held to a sane range: a negative one is the least, a huge one the most.
        for (scale, kept) in [(-1.0, 0.1), (50.0, 2.0)] {
            let scaled = image(await cdp("Page.captureScreenshot", [
                "format": "png", "clip": ["x": 320, "y": 470, "width": 100, "height": 50, "scale": scale]], web))
            precondition(abs(Double(scaled.pixelsWide) - 100 * ratio * kept) <= 1,
                         "clip.scale \(scale) gave \(scaled.pixelsWide) px, expected \(100 * ratio * kept)")
        }

        let jpeg = await cdp("Page.captureScreenshot", ["format": "jpeg", "quality": 50], web)
        precondition(Data(base64Encoded: jpeg["data"] as! String)!.starts(with: [0xFF, 0xD8]), "not a JPEG")
    }

    @MainActor static func evaluateReturnsByValue(_ web: WKWebView) async {
        func evaluate(_ expression: String, await awaitPromise: Bool = false, repl: Bool = false, in view: WKWebView = web) async -> [String: Any] {
            await cdp("Runtime.evaluate", ["expression": expression, "returnByValue": true,
                                          "awaitPromise": awaitPromise, "replMode": repl], view)
        }
        func result(_ response: [String: Any]) -> [String: Any] { response["result"] as! [String: Any] }
        func exception(_ response: [String: Any]) -> [String: Any] {
            (response["exceptionDetails"] as! [String: Any])["exception"] as! [String: Any]
        }

        var r = result(await evaluate("1+1"))
        precondition(r["type"] as? String == "number" && r["value"] as? Int == 2, "1+1: \(r)")
        r = result(await evaluate("Promise.resolve('x')", await: true))
        precondition(r["type"] as? String == "string" && r["value"] as? String == "x", "awaitPromise: \(r)")
        let boom = await evaluate("throw new Error('boom')")
        precondition((exception(boom)["description"] as? String)?.contains("boom") == true, "\(boom)")
        let thrown = exception(await evaluate("throw 'P'"))
        precondition(thrown["value"] as? String == "P", "a thrown string keeps its value: \(thrown)")

        // replMode, as the extension wraps code: top-level await and return, completion value kept.
        let wrap = { (code: String) in "{if(location.origin!==\"x\")0;P:{\(code);break P}\n}" }
        r = result(await evaluate(wrap("const a = await Promise.resolve(2);\na * 3"), await: true, repl: true))
        precondition(r["value"] as? Int == 6, "replMode await: \(r)")
        r = result(await evaluate(wrap("const t = 'ok'; return t"), await: true, repl: true))
        precondition(r["value"] as? String == "ok", "replMode return: \(r)")
        // A SyntaxError the code throws while running is its result, not a reason to run it again.
        let parse = await evaluate("window.runs = (window.runs || 0) + 1; JSON.parse('{')", repl: true)
        precondition(exception(parse)["className"] as? String == "SyntaxError", "\(parse)")
        let runs = await js("return runs", web) as? Int
        precondition(runs == 1, "code ran \(runs ?? 0) times")
        // An EvalError the code throws, or a page's own eval throws, is no CSP refusal either.
        let thrownEval = await evaluate("window.evalRuns = (window.evalRuns || 0) + 1; throw new EvalError('x')")
        precondition(exception(thrownEval)["className"] as? String == "EvalError", "\(thrownEval)")
        await js("window.realEval = eval; window.eval = c => { realEval(c); throw new EvalError('page'); }", web)
        _ = await evaluate("window.evalRuns++")
        await js("window.eval = realEval", web)
        let evalRuns = await js("return evalRuns", web) as? Int
        precondition(evalRuns == 2, "code ran \(evalRuns ?? 0) times for 2 evaluations")
        // A trailing loop in an async function body runs whole.
        _ = await evaluate("await 0;\nwindow.w = 0;\nwhile (w < 3) {\n  w++\n}", await: true, repl: true)
        let w = await js("return w", web) as? Int
        precondition(w == 3, "the trailing while loop ran to \(w ?? 0)")

        r = result(await evaluate("undefined"))
        precondition(r["type"] as? String == "undefined" && r["value"] == nil, "\(r)")
        r = result(await evaluate("null"))
        precondition(r["type"] as? String == "object" && r["subtype"] as? String == "null" && r["value"] is NSNull, "\(r)")
        r = result(await evaluate("[1, 'a']"))
        precondition(r["subtype"] as? String == "array" && (r["value"] as? [Any])?.count == 2, "\(r)")
        r = result(await evaluate("({a: {b: true}, n: document.body})"))
        precondition(((r["value"] as? [String: Any])?["a"] as? [String: Any])?["b"] as? Bool == true, "\(r)")
        r = result(await evaluate("NaN"))
        precondition(r["unserializableValue"] as? String == "NaN", "\(r)")
        precondition(DebuggerProtocol.remoteObject(true)["type"] as? String == "boolean")
        precondition(DebuggerProtocol.remoteObject(1)["type"] as? String == "number")

        // A page whose CSP forbids eval still runs expressions, with their completion value.
        let strict = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let loaded = Loaded()
        strict.navigationDelegate = loaded
        await loaded.navigate {
            strict.loadHTMLString("<meta http-equiv='Content-Security-Policy' content=\"script-src 'self'\">csp",
                                  baseURL: URL(string: "https://example.test/"))
        }
        r = result(await evaluate("var g = 20; g + 1", in: strict))
        precondition(r["value"] as? Int == 21, "under CSP: \(r)")
        r = result(await evaluate(wrap("await Promise.resolve(5)"), await: true, repl: true, in: strict))
        precondition(r["value"] as? Int == 5, "under CSP with await: \(r)")
        // A trailing loop runs every iteration; a trailing function declaration stays one.
        _ = await evaluate("window.loops = 0; for (const n of [1, 2, 3]) {\n  loops += n\n}", in: strict)
        let loops = await js("return loops", strict) as? Int
        precondition(loops == 6, "under CSP the trailing for loop summed \(loops ?? 0)")
        let declared = await evaluate("window.callSeven = () => seven();\nfunction seven() {\n  7\n}", in: strict)
        precondition(declared["exceptionDetails"] == nil, "\(declared)")
        r = result(await evaluate("callSeven()", in: strict))
        precondition(r["type"] as? String == "undefined", "the declared function returns \(r)")
    }

    /// `replMode` code wrapped as the extension (1.0.109) wraps it, its prelude included: a labelled block holding a bare
    /// block holding the code. The answer is the value of the last expression statement, seen through bare and labelled
    /// blocks at any depth, and never from inside another block.
    @MainActor static func replModeThroughBlocks(_ web: WKWebView) async {
        let label = "_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let origin = #""https://example.test""#
        let prelude = #"if(location.origin!==\#(origin))throw"This page's address is not the one Claude checked, so the script did not run. Read the tab again before retrying.";"#
        func respond(_ code: String) async -> [String: Any] {
            let expression = #"\#(prelude)if(location.origin!==\#(origin))throw"\#(label)";\#(label):{{\#(code)"# + "\n};break \(label)}"
            return await cdp("Runtime.evaluate", ["expression": expression, "returnByValue": true, "awaitPromise": true,
                                                  "replMode": true], web)
        }
        func evaluate(_ code: String) async -> [String: Any] {
            let response = await respond(code)
            precondition(response["exceptionDetails"] == nil, "\(code): \(response)")
            return response["result"] as! [String: Any]
        }
        for (code, expected) in [
            ("await Promise.resolve(42)", 42), ("await new Promise(r => setTimeout(r, 50)); 7", 7),
            ("const a = await Promise.resolve(5); a * 2", 10), ("await 1; 42 // the answer", 42), ("await 1; 42 /* } */", 42),
            ("await 1; { { 11 } }", 11), ("await 1; L: { M: { 12; break M } }", 12),
            // The code the earlier checks run, unchanged.
            ("const a = await Promise.resolve(2);\na * 3", 6),
        ] {
            let r = await evaluate(code)
            precondition(r["value"] as? Int == expected, "\(code): \(r)")
        }
        var r = await evaluate("await 1; ({a: 1})")
        precondition((r["value"] as? [String: Any])?["a"] as? Int == 1, "an object literal: \(r)")
        r = await evaluate("const t = 'ok'; return t")
        precondition(r["value"] as? String == "ok", "return: \(r)")
        // Code that ends in a block that is not bare runs whole, answers undefined, and is not reached into.
        r = await evaluate("await 1; for (const x of [1,2]) { window.n = x }")
        let n = await js("return n", web) as? Int
        precondition(r["type"] as? String == "undefined" && n == 2, "a trailing loop: \(r), n \(n ?? 0)")
        r = await evaluate("await 0;\nwindow.w = 0;\nwhile (w < 3) {\n  w++\n}")
        let w = await js("return w", web) as? Int
        precondition(r["type"] as? String == "undefined" && w == 3, "a trailing while loop: \(r), w \(w ?? 0)")
        // A body without braces is no statement of its own either: the loop runs whole, the condition answers undefined.
        for (code, counter, count) in [("await 1; window.m = 0; for (const i of [1,2])\n  m = i", "m", 2),
                                       ("await 1; window.w = 0; while (w < 3)\n  w++", "w", 3),
                                       ("await 1; window.w = 0; for (let i = 0; i < 3; i++)\n  w++", "w", 3)] {
            r = await evaluate(code)
            let ran = await js("return \(counter)", web) as? Int
            precondition(r["type"] as? String == "undefined" && ran == count, "\(code) reached into its body: \(r), \(counter) \(ran ?? -1)")
        }
        for code in ["await 1; window.x = true; if (x)\n  7", "await 1; window.x = false; if (x) 1\nelse\n  2", "await 1; do\n  3\nwhile (false)"] {
            r = await evaluate(code)
            precondition(r["type"] as? String == "undefined", "\(code) reached into its body: \(r)")
        }
        for code in ["await 1; if (true) { 3 }", "await 1; if (false) {} else { 3 }", "await 1; try { 3 } finally {}",
                     "await 1; try { throw 0 } catch { 3 }", "await 1; switch (1) { case 1: 3 }", "await 1; do { 3 } while (false)"] {
            r = await evaluate(code)
            precondition(r["type"] as? String == "undefined", "\(code) reached into its block: \(r)")
        }
        // A line break ends a statement only where the code no longer parses with it joined to the line above.
        // What the code does must be what it does unrewritten: a continuation line, a call or a tagged template on the next
        // line, a body without braces on the head's line or the next. The loop that never ends on a regression comes last.
        await js("window.calls = []; window.y = (...a) => { calls.push('y' + a.join('')); return 3 }; window.g = (...a) => { calls.push('g' + a.join('')); return 5 }", web)
        for (code, did, expected) in [
            ("await 1; window.m = 0; for (const i of [1,2])\n  m = m\n  + i", "m", "3"),
            ("await 1; calls.length = 0; if (true)\n  y\n  (4)", "calls", "y4"),
            ("await 1; calls.length = 0; for (const i of [1,2])\n  g\n  `t`", "calls", "gt,gt"),
            ("await 1; calls.length = 0; if (true) y\n(4)", "calls", "y4"),
            ("await 1; window.m = 0; if (false) m = 1\nelse m = 2\n  - 1", "m", "1"),
            ("await 1; window.n = 0; window.x = function (a) { n = a }\n(4)", "n", "4"),
            // Ten that try the rule.
            ("await 1; window.m = 2 // note\n+ 1", "m", "3"),
            ("await 1; calls.length = 0; window.x = `a\n${g(1)}\nb`; 7", "calls", "g1"),
            ("await 1; window.x = 1\n/2/g.length", "x", "Infinity"),
            ("await 1; window.n = 0; window.m = 0\n++n", "n", "1"),
            ("await 1; calls.length = 0; window.x = [g]\n[0]\nx(9)", "calls", "g9"),
            ("await 1; window.f = a =>\n  a + 1\nwindow.m = f(2)", "m", "3"),
            ("await 1; here:\n  window.m = 6", "m", "6"),
            ("await 1; window.x = Promise.resolve(2)\n  .then(v => v * 3)\nwindow.m = await x", "m", "6"),
            ("await 1; window.x = { a: 1 }\n?.a\nwindow.m = x", "m", "1"),
            ("await 1; window.x = 'a\\\nb'; window.m = x.length; 7", "m", "2"),
            ("await 1; window.w = 0; while (w < 3)\n  w = w\n  + 1", "w", "3"),
        ] {
            _ = await evaluate(code)
            let done = await js("return String(\(did))", web) as? String
            precondition(done == expected, "\(code) did \(did) = \(done ?? "nil"), not \(expected)")
        }
        // Where the tokens cannot know what JavaScript reads, the code stays unrewritten. Six inputs that
        // broke an earlier version first, the endless one last.
        for (code, did, expected) in [
            ("await 1; window.w = 0; while (w < 3) <!-- c\n  w++", "w", "3"),
            ("await 1; window.w = 0; while (w < 3)\n--> c\n  w++", "w", "3"),
            ("await 1; calls.length = 0; for (const i of [1,2]) <!-- c\n  g(i)", "calls", "g1,g2"),
            ("await 1; calls.length = 0; for (const i of [1,2])\n-->\n  g(i)", "calls", "g1,g2"),
            ("await 1; calls.length = 0; if (false) /[//]/\n+ g(1)", "calls", ""),
            // A lone \r ends a `//` comment, and the tokens would not know it: unrewritten.
            ("await 1; calls.length = 0; debugger // n\r y\n(4)", "calls", "y4"),
            ("await 1; window.m = 1 // n\r m = 2\nm", "m", "2"),
            ("await 1; window.w = 0; while (w < 3) /[//]/\n- w++", "w", "3"),
        ] {
            r = await evaluate(code)
            let done = await js("return String(\(did))", web) as? String
            precondition(done == expected && r["value"] == nil, "\(code) did \(did) = \(done ?? "nil"), not \(expected); answered \(r)")
        }
        // After the spread `...` a `/` opens a regular expression, its `<!--` no comment: the statement goes on across the
        // break below it, and it answers its value.
        r = await evaluate("await 1; window.x = [.../<!--/.source]\n/* c\n */\n+ g(3)")
        let joined = await js("return typeof x", web) as? String
        precondition(joined == "string" && r["value"] as? String == "<,!,-,-5", "a statement was split after a spread: x is \(joined ?? "nil"), answered \(r)")
        // The tokens propose, the engine's parses decide. Inputs that broke an earlier version, and one input per
        // guard that fails without it: what each must do, and its answer, undefined or the value named ("=": kept).
        // A `/` after a prefix `++` or `--` opens a regular expression the tokens read as division, and the `/` after
        // `1.5.in` divides where they read a regular expression: either way they run out of step there.
        for (code, did, expected, value) in [
            // Template text the tokens take for code: the parses refuse a candidate inside it.
            ("await 1; calls.length = 0; window.x = ++/`/.lastIndex; window.s = `a;g(1) // `", "calls + '|' + s", "|a;g(1) // ", "a;g(1) // "),
            ("await 1; calls.length = 0; window.x = 1. in /`/; window.s = `a;g(1) // `", "calls + '|' + s", "|a;g(1) // ", "=a;g(1) // "), // `.` ends `1.`
            ("await 1; calls.length = 0; window.x = typeof\u{a0}/`/; window.s = `a;g(1) // `", "calls + '|' + s", "|a;g(1) // ", "=a;g(1) // "), // U+00A0 parts words
            ("await 1; calls.length = 0; class C { #in = 4; v() { return this.#in / 2 + `/` } }; window.s = `a;g(1) } } // `", "calls + '|' + s",
             "|a;g(1) } } // ", "a;g(1) } } // "),
            ("await 1; calls.length = 0; class C { #if(a) { return a } v() { return this.#if(4) / 2 } }; new C().v()", "calls", "", "=2"), // `#if` no head
            ("await 1; calls.length = 0; window.w = 0; window.x = ++/`/.lastIndex; while (w++ < 3) // `;\n{ g(w) }", "calls", "g1,g2,g3", "5"), // `break;`
            // A declaration behind or holding a comment, or behind U+00A0: never wrapped, it stays hoisted or bound.
            ("await 1; calls.length = 0; f(); <!-- c\nfunction f() { g(1) }", "calls", "g1", "undefined"),
            ("await 1; calls.length = 0; f(); async /* c */ function f() { g(1) }", "calls", "g1", "undefined"),
            ("await 1; calls.length = 0; let /* c */ [a] = [g(1)]", "calls", "g1", "undefined"),
            ("await 1; calls.length = 0; f(); function\u{a0}f() { g(1) }", "calls", "g1", "undefined"),
            // Behind a `;` the tokens take for a comment's text, the next statement's `function` is hidden from them too.
            ("await 1; calls.length = 0; f0(); window.x = ++/\\//.lastIndex;function\nf0() { g(1) }", "calls", "g1", "undefined"),
            // A name written with an escape: `return` after the space cannot join it.
            ("await 1; calls.length = 0; var abc = 5, abreturn = v => 7, c = 1; window.x = g(a\\u{62}c)", "calls", "g5", "5"),
            // The join's control: the gap the tokens skip after `--/` holds code, so `;` in the break fails too.
            ("await 1; calls.length = 0; window.x = --/\\//.lastIndex; g\n\n(4)", "calls", "g4", "5"),
            // A class range whose order depends on the character at the break (`!`..` ` fails, `!`..`;` holds),
            // with the tokens out of step inside it. A line break in the break ends that regular expression, so `g\n(4)`
            // stays one call.
            ("await 1; calls.length = 0; var x = ++/[!-//]/.lastIndex, y = g\n(4)[0]/g.x", "calls", "g4", "undefined"),
            // The tokens end `above` inside a real `//` comment: joined with a space or `;` it swallows `(4`, so both fail,
            // while a line break and `;` would let `(4\n)` stand alone. The `;` join's failure keeps `g\n(4\n)` one call.
            ("await 1; calls.length = 0; window.x = ++/`/.lastIndex; window.s = g // `\n(4\n)", "calls", "g4", "5"),
            // The code's own label `$0` on a block in a function's body, the tokens out of step after `1.5.in`:
            // the tail check's labels are names the code does not hold, so its `break` cannot reach the code's `$0`.
            ("await 1; calls.length = 0; g(String(f1())); window.x = 1.5.in / 2 + `/`; function f1() { // `;{\n$0: { 7 } }",
             "calls", "gundefined", "undefined"),
            ("await 1; calls.length = 0; g(String(f1())); window.x = 1.5.in / 2 + `/`; function f1() { // `;{\n$0: { { 7 } } }",
             "calls", "gundefined", "undefined"),
            // Through the wrapper the check also labels the wrapper's two blocks, outside the function, so the code needs
            // `$0` and `$1` of its own for those `break`s as well.
            ("await 1; calls.length = 0; g(String(f1())); window.x = 1.5.in / 2 + `/`; function f1() { // `;{\n$0: { $1: { $2: { 7 } } } }",
             "calls", "gundefined", "undefined"),
            // The same labels with `$` written as an escape; the tail check reads it as `$`.
            ("await 1; calls.length = 0; g(String(f1())); window.x = 1.5.in / 2 + `/`; function f1() { // `;{\n\\u{24}0: { \\u{24}1: { \\u{24}2: { 7 } } } }",
             "calls", "gundefined", "undefined"),
            // After `debugger` a `/` opens a regular expression: the tokens stay in step.
            ("await 1; calls.length = 0; debugger\n/[!-//]/.x; window.s = g\n(4)[0]/g.x", "calls", "g4", "NaN"),
            ("await 1; calls.length = 0; debugger\n/[!-//]/.x; window.s = g\n(4) + 1", "calls", "g4", "=6"),
            // U+2028 ends a `//` comment, as a lone \r does above: unrewritten.
            ("await 1; calls.length = 0; debugger // n\u{2028} y\n(4)", "calls", "y4", "3"),
        ] {
            r = await evaluate(code)
            let done = await js("return String(\(did))", web) as? String
            let answer = r["value"].map { "\($0)" } ?? "undefined"
            let kept = value.hasPrefix("=") ? answer == value.dropFirst() : answer == "undefined" || answer == value
            precondition(done == expected && kept, "\(code) did \(did) = \(done ?? "nil"), not \(expected); answered \(answer), not \(value)")
        }
        // A `finally` block the tokens take for a bare block: the tail's labels refuse it, so the code throws as it does whole.
        let thrown = await respond("await 1; calls.length = 0; window.x = ++/`/.lastIndex; try { throw 3 } finally // `;\n{ g(1) }")
        let finallyRan = await js("return String(calls)", web) as? String
        let exception = (thrown["exceptionDetails"] as? [String: Any])?["exception"] as? [String: Any]
        precondition(exception?["value"] as? Int == 3 && finallyRan == "g1", "a finally block was lifted: \(thrown), calls \(finallyRan ?? "nil")")
        // The same class range before `let\n[a]`: the declaration spans the break, calls g(1) and throws its TypeError.
        let split = await respond("await 1; calls.length = 0; window.x = ++/[!-//]/.lastIndex; let\n[a] = [g(1)]/g.x")
        let letRan = await js("return String(calls)", web) as? String
        let error = (split["exceptionDetails"] as? [String: Any])?["exception"] as? [String: Any]
        precondition(error?["className"] as? String == "TypeError" && letRan == "g1", "a declaration was split: \(split), calls \(letRan ?? "nil")")
        // One case per rule: what each answers, through or not at all.
        for (code, expected) in [
            ("await 1; window.m = 1 <!-- m = 2\nm", "1"),                    // `<!--` anywhere: a comment
            ("await 1; window.m = 3\n--> m = 4\nm", "3"),                  // `-->` first on its line: a comment
            ("await 1; window.m = 0\n/* c */ --> m = 5\nm + 1", "undefined"), // `-->` after a comment: unrewritten
            ("await 1; window.m = 0; if (true) /\\)/.test(')') && (m = 8)\nm", "8"), // `/` after a head's `)`: a regular expression
            ("await 1; window.x = {a: 1}\n/ 2\nx", "undefined"),            // `/` after `}`: unrewritten
            ("await 1; window.o = {in: 4, return: 6}; o.in / 2 + 1. / 2 + o.return / 3", "4.5"), // after `.` and after a name: division
            ("await 1; window.of = 4; of / 2", "undefined"),                 // `/` after `of`, a name here: unrewritten
            ("await 1; window.x = 'a\\\nb'; x.length", "2"),               // a string's line continuation is no line break
            // Plausible code keeps its answer: coordinates arithmetic, and a comment after the closing brace.
            ("await 1; window.r = {left: 10, right: 30, top: 4, bottom: 8}; (r.left + r.right) / 2 + ',' + (r.top + r.bottom) / 2", "20,6"),
            ("await 1; { 9 } // done", "9"),
        ] {
            r = await evaluate(code)
            let answer = r["value"].map { "\($0)" } ?? "undefined"
            precondition(answer == expected, "\(code) answered \(answer), not \(expected)")
        }
        // Still answered: the next line's statement after a block, and after a name that is a keyword elsewhere.
        for (code, expected) in [("await 1; window.x = {do: 1}; x.do\n7", 7), ("await 1; window.x = {for(a){ return a }}; x.for(1)\n7", 7),
                                 ("await 1; if (true) /\\)/.test('x')\n7", 7), ("await 1; function f8() { return 8 }\nf8()", 8),
                                 ("await 1; for (;;) { break }\n6", 6)] {
            r = await evaluate(code)
            precondition(r["value"] as? Int == expected, "\(code): \(r)")
        }
        // A last expression over 160 lines keeps its answer; the budget counts the parses made.
        r = await evaluate("await 1;\nPromise.resolve(1)" + String(repeating: "\n  .then(v => v + 1)", count: 160))
        precondition(r["value"] as? Int == 161, "a long chain lost its answer: \(r)")
        // A function's body, an arrow's, a method's and a getter's keep answering undefined after a trailing declaration.
        _ = await evaluate("await 1; window.f = () => { 3 }")
        _ = await evaluate("await 1; window.g = function () { 3 }")
        _ = await evaluate("await 1; window.C = class { m() { 3 } }")
        _ = await evaluate("await 1; window.o = { get v() { 3 } }")
        _ = await evaluate("await 1; function h() { 3 }; window.h = h")
        let bodies = await js("return [f(), g(), new C().m(), o.v, h()].map(String).join()", web) as? String
        precondition(bodies == "undefined,undefined,undefined,undefined,undefined", "a body was reached into: \(bodies ?? "nil")")
        // The code runs once.
        _ = await js("window.ran = 0", web)
        r = await evaluate("ran++; await 1; ran")
        let ran = await js("return ran", web) as? Int
        precondition(r["value"] as? Int == 1 && ran == 1, "the code ran \(ran ?? 0) times: \(r)")
    }

    @MainActor static func unknownMethod(_ web: WKWebView) async {
        do {
            _ = try await DebuggerProtocol.run("Nope.nothing", [:], in: web)
            preconditionFailure("an unknown method succeeded")
        } catch let error as DebuggerProtocolError {
            precondition(error.code == -32601 && error.message == "'Nope.nothing' wasn't found", "\(error)")
        } catch {
            preconditionFailure("\(error)")
        }
        // A missing required parameter is Chrome's invalid parameters, not an empty value.
        do {
            _ = try await DebuggerProtocol.run("Input.insertText", [:], in: web)
            preconditionFailure("insertText without text succeeded")
        } catch let error as DebuggerProtocolError {
            precondition(error.code == -32602 && error.message == "Invalid parameters", "\(error)")
        } catch {
            preconditionFailure("\(error)")
        }
        for method in ["Page.enable", "Runtime.enable", "Network.enable", "Network.disable", "Network.setBypassServiceWorker",
                       "Page.startScreencast", "Page.stopScreencast", "Input.cancelDragging", "Emulation.setFocusEmulationEnabled"] {
            let answer = await cdp(method, [:], web)
            precondition(answer.isEmpty, "\(method): \(answer)")
        }
    }

    /// After all of the above, plus keys the page leaves unhandled (WebKit passes those on to the
    /// app), the person's window is still key, with their text view focused and empty.
    @MainActor static func backgroundTabKeepsUserFocus(_ web: WKWebView, person: PersonWindow, text: NSTextView,
                                                      panel: DrivenPanel, probe: MenuProbe) async {
        await js("document.activeElement.blur(); log.length = 0", web)
        await press("q", code: "KeyQ", text: "q", web)
        await press("j", code: "KeyJ", text: "j", modifiers: 4, web)
        await press("Escape", code: "Escape", web)
        await expect("log.filter(e => e[0] == 'keydown').length == 3", web, "the unhandled keys did not reach the page")
        await pause(0.5)
        precondition(person.isKeyWindow && NSApp.keyWindow === person, "the person's window lost key status")
        precondition(person.firstResponder === text, "the person's first responder changed")
        precondition(panel.keyRequests == 0 && !panel.isKeyWindow, "the driven page's panel became key")
        precondition(person.keys == 0 && text.string.isEmpty, "a driven key reached the person's window: \(text.string.debugDescription)")
        precondition(probe.fired == 0, "a driven key fired a menu item")
    }

    /// A key-down the translator made is known as one, so a monitor can tell it from the person's when the page leaves
    /// it unhandled; another key-down is not.
    @MainActor static func sentKeysAreKnown() async {
        let catcher = KeyCatcher(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        await press("Escape", code: "Escape", catcher)
        precondition(catcher.keyDowns.count == 1 && DebuggerProtocol.sent(catcher.keyDowns[0]), "a key it sent is not known as sent")
        let persons = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                       isARepeat: false, keyCode: 53)!
        precondition(!DebuggerProtocol.sent(persons), "the person's key is taken for one it sent")
    }

    @MainActor static func frameTreeFollowsDocument(_ web: WKWebView, loaded: Loaded) async {
        func frame() async -> [String: Any] {
            ((await cdp("Page.getFrameTree", [:], web))["frameTree"] as! [String: Any])["frame"] as! [String: Any]
        }
        let first = await frame()
        precondition(first["url"] as? String == web.url?.absoluteString, "\(first)")
        let again = await frame()
        precondition(again["loaderId"] as? String == first["loaderId"] as? String, "loaderId changed without a load")
        await loaded.navigate { web.loadHTMLString("<p>next", baseURL: URL(string: "https://example.test/next")) }
        let reloaded = await frame()
        precondition(reloaded["loaderId"] as? String != first["loaderId"] as? String, "loaderId kept across a load")
    }

    // MARK: - Helpers

    /// A command that must succeed.
    @MainActor static func cdp(_ method: String, _ params: [String: Any], _ view: WKWebView) async -> [String: Any] {
        do { return try await DebuggerProtocol.run(method, params, in: view) } catch {
            preconditionFailure("\(method) failed: \(error)")
        }
    }

    @discardableResult
    @MainActor static func js(_ body: String, _ view: WKWebView) async -> Any? {
        try! await view.callAsyncJavaScript(body, contentWorld: .page)
    }

    @MainActor static func expect(_ condition: String, _ view: WKWebView, _ what: String) async {
        for _ in 0..<60 {
            if await js("return Boolean(\(condition))", view) as? Bool == true { return }
            await pause(0.05)
        }
        let log = await js("return JSON.stringify(window.log)", view) ?? "none"
        preconditionFailure("\(what); page log: \(log)")
    }

    @MainActor static func click(_ x: Double, _ y: Double, button: String = "left", modifiers: Int = 0, _ view: WKWebView) async {
        _ = await cdp("Input.dispatchMouseEvent", ["type": "mouseMoved", "x": x, "y": y, "button": "none"], view)
        for type in ["mousePressed", "mouseReleased"] {
            _ = await cdp("Input.dispatchMouseEvent", ["type": type, "x": x, "y": y, "button": button, "clickCount": 1,
                                                       "modifiers": modifiers], view)
        }
    }

    /// As the extension sends a key: keyDown with text, rawKeyDown without.
    @MainActor static func press(_ key: String, code: String, text: String = "", modifiers: Int = 0, commands: [String] = [],
                                 _ view: WKWebView) async {
        _ = await cdp("Input.dispatchKeyEvent", ["type": text.isEmpty ? "rawKeyDown" : "keyDown", "key": key, "code": code,
                                                 "text": text, "modifiers": modifiers, "commands": commands], view)
        _ = await cdp("Input.dispatchKeyEvent", ["type": "keyUp", "key": key, "code": code, "modifiers": modifiers], view)
    }

    static func image(_ response: [String: Any]) -> NSBitmapImageRep {
        NSBitmapImageRep(data: Data(base64Encoded: response["data"] as! String)!)!
    }

    static func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
        var p = [Int](repeating: 0, count: 4)
        rep.getPixel(&p, atX: x, y: y)
        return p
    }

    static func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }
}
