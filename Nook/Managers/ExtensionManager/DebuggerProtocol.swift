// Licensed under GPL-3.0. See LICENSE.
//
//  DebuggerProtocol.swift
//  Nook
//
//  The Chrome DevTools Protocol commands chrome.debugger clients send, run on one WKWebView.
//  Foundation and WebKit only (WebKit brings AppKit along), so DebuggerProtocolCheck compiles
//  this file as it is.
//
//  Input routing, measured on macOS 27.2 (DebuggerProtocolCheck repeats it on every run) with
//  the person's window key and a text view in it first responder; the driven view is not first
//  responder unless noted. Same results with the app inactive.
//
//                                        separate off-screen window    hidden host in the person's
//                                        or non-activating NSPanel     key window (alpha 0, clipped)
//    (a)  mouseDown/Up(with:) NSEvents   pass: trusted, element at     pass
//                                        the point
//    (b)  keyDown(with:) into an <input> keydown only, no text         keydown only, no text
//    (b') keyDown(with:), the view first pass: text, Backspace, Enter  not allowed: needs the person's
//         responder of its own window    submits                       first responder
//    (c)  insertText(_:)                 pass                          pass
//
//  Decision: native events everywhere, and keys only through (b'): a driven background page
//  lives in its own off-screen, non-activating NSPanel that never becomes key, with the view as
//  that panel's first responder. The host sets that up; this file never changes first responder.
//  Never in a hidden host inside the person's window: there, a page focusing a field (a click on
//  it, or element.focus()) makes WebKit take the person's first responder, even when the view's
//  acceptsFirstResponder is false.
//
//  Measured too, and handled below: a key the page leaves unhandled goes on to NSApp.sendEvent,
//  which hands it to the key window (the person's text view typed it; Cmd-letters fired menu
//  items); a right press or Control-click makes WebKit open a native context menu whose tracking
//  loop holds the main thread until dismissed; and a plain mouseMoved never reaches the page (see
//  mouse()). By reading WebKit, key and mouse-button events wait in a queue until the page has
//  handled the one before, while inserted text and scripts go at once; measured, a command answered
//  on queueing let the client's next one overtake it, so input commands answer once the page has
//  handled them (see waitUntilHandled()).
//

import Foundation
import WebKit

/// A CDP error, as Chrome reports it.
struct DebuggerProtocolError: Error {
    let code: Int
    let message: String
}

@MainActor
enum DebuggerProtocol {
    /// `waits` false hands an input event to the view without waiting for the page to handle it.
    static func run(_ method: String, _ params: [String: Any], in view: WKWebView, waits: Bool = true) async throws -> [String: Any] {
        _ = guards
        do {
            switch method {
            case "Page.captureScreenshot": return try await screenshot(params, view)
            case "Page.getFrameTree": return try await frameTree(view)
            case "Runtime.evaluate": return try await evaluate(params, view)
            case "Input.dispatchMouseEvent": try await mouse(params, view); if waits { await waitUntilHandled(view) }
            case "Input.dispatchKeyEvent":
                let commands = try key(params, view)
                // The same round trip and bound say whether the page let the key-down through, for its commands.
                if waits, await waitUntilHandled(view, reading: commands.isEmpty ? "" : "return !!window.nookKeyDown && !nookKeyDown.defaultPrevented") {
                    carryOut(commands, view)
                }
            case "Input.insertText":
                guard let text = params["text"] as? String else { throw invalidParameters }
                view.insertText(text)
            case "Page.enable", "Runtime.enable", "Network.enable", "Network.disable", "Network.setBypassServiceWorker",
                 "Page.startScreencast", "Page.stopScreencast", "Input.cancelDragging", "Emulation.setFocusEmulationEnabled":
                break
            default:
                throw DebuggerProtocolError(code: -32601, message: "'\(method)' wasn't found")
            }
            return [:]
        } catch let error as DebuggerProtocolError {
            throw error
        } catch {
            // WebKit's own failures (page gone, snapshot refused) as CDP's generic server error.
            throw DebuggerProtocolError(code: -32000, message: error.localizedDescription)
        }
    }

    /// A CDP RemoteObject, by value, for what JavaScript returned or any plain value.
    static func remoteObject(_ value: Any?) -> [String: Any] {
        guard let value else { return ["type": "undefined"] }
        switch value {
        case is NSNull:
            return ["type": "object", "subtype": "null", "value": NSNull()]
        case let string as String:
            return ["type": "string", "value": string]
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return ["type": "boolean", "value": number.boolValue]
        case let number as NSNumber where !number.doubleValue.isFinite:
            // No JSON form; CDP sends these as text.
            let double = number.doubleValue
            return ["type": "number", "unserializableValue": double.isNaN ? "NaN" : double > 0 ? "Infinity" : "-Infinity"]
        case let number as NSNumber:
            return ["type": "number", "value": number]
        case let array as [Any]:
            return ["type": "object", "subtype": "array", "value": array]
        default:
            return ["type": "object", "value": value]
        }
    }

    // MARK: - Page

    private static func screenshot(_ params: [String: Any], _ view: WKWebView) async throws -> [String: Any] {
        let configuration = WKSnapshotConfiguration()
        if let clip = params["clip"] as? [String: Any] {
            // Chrome's clip is in document CSS px; the snapshot rect is in the view's points.
            let scroll = try await view.callAsyncJavaScript("return [scrollX, scrollY]", contentWorld: world) as? [Double] ?? [0, 0]
            let origin = viewPoint(number(clip["x"]) - scroll[0], number(clip["y"]) - scroll[1], view)
            let scale = view.pageZoom * view.magnification
            let rect = CGRect(x: origin.x, y: origin.y, width: number(clip["width"]) * scale, height: number(clip["height"]) * scale)
                .intersection(view.bounds)
            guard !rect.isNull, rect.width >= 1, rect.height >= 1 else {
                throw DebuggerProtocolError(code: -32000, message: "Unable to capture screenshot")
            }
            configuration.rect = rect
            // In points; the image comes back at the backing scale, as Chrome's at devicePixelRatio,
            // which pinch magnification leaves alone.
            // ponytail: clip.scale is held to 0.1...2, so no capture is more than twice the view's pixels each way; widen the
            // top if a client needs a larger image.
            let clipScale = min(max(number(clip["scale"] ?? 1), 0.1), 2)
            configuration.snapshotWidth = NSNumber(value: rect.width / view.magnification * clipScale)
        }
        let image = try await view.takeSnapshot(configuration: configuration)
        let jpeg = params["format"] as? String == "jpeg"
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = await encoded(pixels, jpeg ? "public.jpeg" : "public.png", quality: jpeg ? number(params["quality"] ?? 80) / 100 : nil)
        else { throw DebuggerProtocolError(code: -32000, message: "Unable to capture screenshot") }
        return ["data": data]
    }

    /// Screenshots are encoded here, one at a time, so they answer in the order their snapshots came, and off the main
    /// thread, which a 1280 x 800 page at 2x held 19 ms for a JPEG and 35 for a PNG, a TIFF made first (measured).
    /// ponytail: the queue holds every snapshot waiting to be encoded, 16 MB each at 1280 x 800 at 2x and about 59 MB at
    /// 5K; the Claude extension awaits each shot, so one waits at a time. Bound it if a client ever sends many at once.
    private static let encoder = DispatchQueue(label: "DebuggerProtocol.screenshot", qos: .userInitiated)

    /// `image` in base64 as a JPEG of `quality` (0 to 1) or, with none, a PNG; nil when it cannot be encoded.
    private static func encoded(_ image: CGImage, _ type: String, quality: Double?) async -> String? {
        await withCheckedContinuation { done in
            encoder.async {
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return done.resume(returning: nil) }
                CGImageDestinationAddImage(destination, image, quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
                done.resume(returning: CGImageDestinationFinalize(destination) ? (data as Data).base64EncodedString() : nil)
            }
        }
    }

    /// The main frame only. A document's timeOrigin is its own, so it is the loader id that a
    /// load changes and a same-document navigation keeps.
    private static func frameTree(_ view: WKWebView) async throws -> [String: Any] {
        let script = "return [location.href, location.origin, document.contentType, String(performance.timeOrigin)]"
        guard let page = try await view.callAsyncJavaScript(script, contentWorld: world) as? [String], page.count == 4 else {
            throw DebuggerProtocolError(code: -32000, message: "No frame")
        }
        return ["frameTree": ["frame": ["id": "main", "loaderId": page[3], "url": page[0],
                                        "securityOrigin": page[1], "mimeType": page[2]]]]
    }

    // MARK: - Input

    private static func mouse(_ params: [String: Any], _ view: WKWebView) async throws {
        // convert(_:to: nil) flips the view point and places it in the window.
        let point = view.convert(viewPoint(number(params["x"]), number(params["y"]), view), to: nil)
        let flags = modifiers(params)
        if params["type"] as? String == "mouseWheel" {
            let scale = view.pageZoom * view.magnification
            return try wheel(at: point, dx: number(params["deltaX"]) * scale, dy: number(params["deltaY"]) * scale, flags, view)
        }
        let button = buttons[params["button"] as? String ?? "none"]
        let kind: NSEvent.EventType? = switch params["type"] as? String {
        case "mousePressed": button?.down
        case "mouseReleased": button?.up
        // WKWebView has no mouseMoved: of its own: its tracking area takes moves only with the real
        // pointer over it, and a page whose window is not key gets them for scrollbars only. A drag
        // with no button down reaches the page as a trusted mousemove (buttons 0, read from the
        // hardware), though without CSS :hover.
        case "mouseMoved": button?.dragged ?? .leftMouseDragged
        default: nil
        }
        // CDP's clickCount defaults to 0, and WebKit fires no click for a press counted 0.
        guard let kind, let event = NSEvent.mouseEvent(
            with: kind, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
            clickCount: max(0, params["clickCount"] as? Int ?? 0), pressure: kind == button?.down ? 1 : 0)
        else { throw invalidParameters }
        if kind == .rightMouseDown || (kind == .leftMouseDown && flags.contains(.control)) {
            await pressOpeningMenu(event, view)
        } else {
            send(event, to: view)
        }
    }

    /// CSS px of the viewport to view points, as DevPick measures them: page zoom times pinch
    /// magnification, below the top inset a mini window's page scrolls under.
    private static func viewPoint(_ x: Double, _ y: Double, _ view: WKWebView) -> NSPoint {
        let scale = view.pageZoom * view.magnification
        var top = 0.0
        if #available(macOS 26, *) { top = view.obscuredContentInsets.top }
        return NSPoint(x: x * scale, y: y * scale + top)
    }

    private static func send(_ event: NSEvent, to view: WKWebView) {
        switch event.type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .rightMouseDown: view.rightMouseDown(with: event)
        case .rightMouseUp: view.rightMouseUp(with: event)
        case .rightMouseDragged: view.rightMouseDragged(with: event)
        case .otherMouseDown: view.otherMouseDown(with: event)
        case .otherMouseUp: view.otherMouseUp(with: event)
        case .otherMouseDragged: view.otherMouseDragged(with: event)
        default: break
        }
    }

    private static let buttons: [String: (down: NSEvent.EventType, up: NSEvent.EventType, dragged: NSEvent.EventType)] = [
        "left": (.leftMouseDown, .leftMouseUp, .leftMouseDragged),
        "right": (.rightMouseDown, .rightMouseUp, .rightMouseDragged),
        "middle": (.otherMouseDown, .otherMouseUp, .otherMouseDragged),
    ]

    /// A right press or Control-click, after which WebKit opens its context menu unless the page
    /// prevents contextmenu. The menu guard is armed only until the page has handled the press, at
    /// most 500 ms, so it never closes a menu of the person's; the press returns once it is off
    /// and any menu it caught has closed. A page a dialog holds answers nothing: each wait is bounded.
    private static func pressOpeningMenu(_ event: NSEvent, _ view: WKWebView) async {
        // Sent before the press, so the page listens by the time the press arrives.
        let fired = await answer(of: watchContextMenu, in: view, within: .seconds(1)) {
            menuDeadline = Date() + 0.5
            send(event, to: view)
        }
        var handled = fired == false
        if fired == true {
            // The page finished handling the press before this runs, so defaultPrevented is final.
            handled = await answer(of: "return nookContextMenu.defaultPrevented", in: view, within: .milliseconds(500)) == true
        }
        // No contextmenu came, or the page prevented it: WebKit opens no menu.
        if handled { menuDeadline = .distantPast }
        // WebKit drops mouse events while its menu is up, so the press ends once that menu has closed.
        let limit = Date() + 2
        while Date() < menuDeadline || closingMenu != nil, Date() < limit {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// True once the page has dispatched contextmenu, false when none came within 500 ms.
    private static let watchContextMenu = #"""
        return await new Promise(resolve => {
          const seen = e => { clearTimeout(timer); removeEventListener('contextmenu', seen, true); window.nookContextMenu = e; resolve(true); };
          const timer = setTimeout(() => { removeEventListener('contextmenu', seen, true); resolve(false); }, 500);
          addEventListener('contextmenu', seen, true);
        });
        """#

    /// NSEvent has no wheel constructor, so this goes through CGEvent. A windowless event reports
    /// its screen location as locationInWindow, which is what WebKit reads, so the window point
    /// goes in as the screen location (CG's origin is the primary screen's top left).
    private static func wheel(at point: NSPoint, dx: Double, dy: Double, _ flags: NSEvent.ModifierFlags, _ view: WKWebView) throws {
        let delta = { (value: Double) in Int32(max(-100_000, min(100_000, -value))) }
        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: delta(dy), wheel2: delta(dx), wheel3: 0) else { throw invalidParameters }
        wheel.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
        wheel.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        guard let event = NSEvent(cgEvent: wheel) else { throw invalidParameters }
        view.scrollWheel(with: event)
    }

    /// Hands the key event to the view. Answers the editing commands to carry out once the page has handled it.
    private static func key(_ params: [String: Any], _ view: WKWebView) throws -> [Selector] {
        let type = params["type"] as? String
        let text = params["text"] as? String ?? ""
        if type == "char" { view.insertText(text); return [] }
        guard type == "keyDown" || type == "rawKeyDown" || type == "keyUp" else { throw invalidParameters }
        let mac = macKey(params["code"] as? String ?? "") ?? macKey(params["key"] as? String ?? "")
        // With text WebKit types it; without, the key's own character drives its key binding (Backspace, arrows).
        let characters = text.isEmpty ? mac?.characters ?? "" : text
        guard let event = NSEvent.keyEvent(
            with: type == "keyUp" ? .keyUp : .keyDown, location: .zero, modifierFlags: modifiers(params),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: mac?.keyCode ?? 0xFFFF)
        else { throw invalidParameters }
        if event.type == .keyUp { view.keyUp(with: event); return [] }
        let commands = editingCommands(params["commands"], for: event)
        // Sent before the key, so the page listens by the time the key arrives.
        if !commands.isEmpty {
            view.callAsyncJavaScript(watchKeyDown, arguments: ["code": params["code"] as? String ?? "", "key": params["key"] as? String ?? "",
                                                               "bits": params["modifiers"] as? Int ?? 0], in: nil, in: world)
        }
        sentKeys = sentKeys.suffix(15) + [event]
        view.keyDown(with: event)
        return commands
    }

    /// The only names a client's `commands` may carry out, without their colon. No other string ever becomes
    /// a selector. ponytail: undo and redo are left out: a web view's undo manager is its window's, which a driven page in
    /// the person's window shares with the person's own fields, so an agent's undo could take back the person's typing.
    private static let editingActions: [String: Selector] = [
        "selectAll": #selector(NSResponder.selectAll(_:)), "copy": #selector(NSText.copy(_:)), "cut": #selector(NSText.cut(_:)),
        "paste": #selector(NSText.paste(_:)), "pasteAsPlainText": #selector(NSTextView.pasteAsPlainText(_:)),
        "delete": #selector(NSText.delete(_:)),
    ]

    /// The actions of a key-down's `commands` that WebKit would not carry out itself: none unless AppKit reads the key as
    /// `noop:` alone (the Cmd-letter shortcuts). Measured: every other key the extension sends commands for is bound, and
    /// WebKit already runs its command once.
    private static func editingCommands(_ names: Any?, for event: NSEvent) -> [Selector] {
        let actions = (names as? [Any] ?? []).prefix(16).compactMap { ($0 as? String).flatMap { editingActions[$0] } }
        guard !actions.isEmpty else { return [] }
        let bindings = Bindings(frame: .zero)
        bindings.interpretKeyEvents([event])
        return bindings.commands == ["noop:"] ? actions : []
    }

    /// Records what AppKit makes of a key event. It sits in no window and inserts nothing, so no responder sees the key.
    private final class Bindings: NSView {
        var commands: [String] = []
        override func doCommand(by selector: Selector) { commands.append(NSStringFromSelector(selector)) }
        override func insertText(_ insertString: Any) { commands.append("insertText:") }
    }

    /// Records the client's key-down as the page dispatches it: the next one with its code (else its key, in any case, as
    /// the event's characters come from its text or code) and its modifiers, so a key still queued from before is not
    /// taken for it. Whether the page cancelled it is read once the page has handled it.
    /// ponytail: the main frame's key-downs only; with the focus in a frame none is seen, and the commands are skipped.
    private static let watchKeyDown = #"""
        if (window.nookKeyDownWatch) removeEventListener('keydown', nookKeyDownWatch, true);
        window.nookKeyDown = null;
        window.nookKeyDownWatch = e => {
          if ((code ? e.code !== code : !!key && e.key.toLowerCase() !== key.toLowerCase()) || e.altKey !== !!(bits & 1) || e.ctrlKey !== !!(bits & 2)
              || e.metaKey !== !!(bits & 4) || e.shiftKey !== !!(bits & 8)) return;
          removeEventListener('keydown', nookKeyDownWatch, true);
          window.nookKeyDown = e;
        };
        addEventListener('keydown', nookKeyDownWatch, true);
        """#

    /// Carries out the commands through the view's own actions of those names, in order.
    private static func carryOut(_ commands: [Selector], _ view: WKWebView) {
        for command in commands where view.responds(to: command) { _ = view.perform(command, with: nil) }
    }

    /// Returns once the page has handled the key or mouse-button event just handed to the view (see the header), or after
    /// 500 ms, past which the next command follows only the event being handled, not those queued behind it. A wheel is
    /// best effort: measured, its listeners have run but its scroll may land later. WebKit runs public evaluations as a
    /// user gesture only while the script runs (measured), so this one, empty or a read, gives the document no activation.
    /// True only when `script` answered true within the bound.
    @discardableResult
    private static func waitUntilHandled(_ view: WKWebView, reading script: String = "") async -> Bool {
        await answer(of: script, in: view, within: .milliseconds(500)) == true
    }

    /// What `script` answers in Nook's world, or nil when it answers no Bool within `bound`. `sent` runs once it is on its way.
    private static func answer(of script: String, in view: WKWebView, within bound: Duration, sent: () -> Void = {}) async -> Bool? {
        let (answered, done) = AsyncStream.makeStream(of: Bool?.self)
        view.callAsyncJavaScript(script, arguments: [:], in: nil, in: world) { done.yield((try? $0.get()) as? Bool); done.finish() }
        sent()
        let timer = Task { try? await Task.sleep(for: bound); done.finish() }
        var value: Bool?
        for await answer in answered { value = answer }
        timer.cancel()
        return value
    }

    /// The Mac key code and unmodified character of a DOM `code` or `key`.
    private static func macKey(_ name: String) -> (keyCode: UInt16, characters: String)? {
        if let named = namedKeys[name] { return named }
        let base = name.hasPrefix("Key") || name.hasPrefix("Digit") ? String(name.suffix(1)).lowercased() : name.lowercased()
        guard base.count == 1, let index = layout.firstIndex(of: Character(base)) else { return nil }
        return (UInt16(index), base)
    }

    /// The US layout's printable keys, each at the index that is its Mac key code (10 is ISO §).
    private static let layout = Array("asdfhgzxcv§bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.\t `")

    private static let namedKeys: [String: (keyCode: UInt16, characters: String)] = [
        "Enter": (36, "\r"), "Tab": (48, "\t"), "Space": (49, " "), "Backspace": (51, "\u{7f}"), "Escape": (53, "\u{1b}"),
        "Delete": (117, "\u{f728}"), "Home": (115, "\u{f729}"), "End": (119, "\u{f72b}"),
        "PageUp": (116, "\u{f72c}"), "PageDown": (121, "\u{f72d}"),
        "ArrowLeft": (123, "\u{f702}"), "ArrowRight": (124, "\u{f703}"), "ArrowDown": (125, "\u{f701}"), "ArrowUp": (126, "\u{f700}"),
        "Minus": (27, "-"), "Equal": (24, "="), "BracketLeft": (33, "["), "BracketRight": (30, "]"), "Backslash": (42, "\\"),
        "Semicolon": (41, ";"), "Quote": (39, "'"), "Backquote": (50, "`"), "Comma": (43, ","), "Period": (47, "."), "Slash": (44, "/"),
    ]

    /// CDP's bitmask: Alt 1, Ctrl 2, Meta 4, Shift 8.
    private static func modifiers(_ params: [String: Any]) -> NSEvent.ModifierFlags {
        let bits = params["modifiers"] as? Int ?? 0
        var flags: NSEvent.ModifierFlags = []
        if bits & 1 != 0 { flags.insert(.option) }
        if bits & 2 != 0 { flags.insert(.control) }
        if bits & 4 != 0 { flags.insert(.command) }
        if bits & 8 != 0 { flags.insert(.shift) }
        return flags
    }

    /// The last key-downs made here, so the monitor below can tell them from the person's.
    private static var sentKeys: [NSEvent] = []

    /// Whether `event` is a key-down made here. One the page leaves unhandled comes back through NSApp.sendEvent, where
    /// another local monitor may see it before the one below drops it; it is not the person's.
    static func sent(_ event: NSEvent) -> Bool { sentKeys.contains { $0 === event } }
    /// Until when a context menu that starts tracking belongs to a press made here.
    private static var menuDeadline = Date.distantPast
    /// That menu, from when it is cancelled until it has closed.
    private static var closingMenu: NSMenu?

    private static let guards: Void = {
        // A key the page leaves unhandled comes back through NSApp.sendEvent, to the person's key
        // window and the menu bar. CDP keys never reach the browser in Chrome either.
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            sent(event) ? nil : event
        }
        _ = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                guard Date() < menuDeadline, let menu = note.object as? NSMenu else { return }
                menuDeadline = .distantPast
                closingMenu = menu
                // Cancelled now, or on the next main-queue turn, the menu can stay up; from inside
                // its own tracking loop it closes.
                menu.perform(#selector(NSMenu.cancelTrackingWithoutAnimation), with: nil, afterDelay: 0, inModes: [.eventTracking])
            }
        }
        _ = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                if note.object as? NSMenu === closingMenu { closingMenu = nil }
            }
        }
    }()

    // MARK: - Runtime

    private static func evaluate(_ params: [String: Any], _ view: WKWebView) async throws -> [String: Any] {
        let expression = params["expression"] as? String ?? ""
        let arguments: [String: Any] = ["expression": expression, "awaitPromise": params["awaitPromise"] as? Bool ?? false,
                                        "replMode": params["replMode"] as? Bool ?? false]
        var outcome = try await view.callAsyncJavaScript(evaluation, arguments: arguments, contentWorld: .page) as? [String: Any] ?? [:]
        if outcome["retry"] != nil,
           let body = try await view.callAsyncJavaScript(rewrite, arguments: ["code": expression], contentWorld: world) as? String {
            // ponytail: this path awaits a returned promise even without awaitPromise; the extension always sets it.
            let run = "\(settle)\ntry { return plain(await (async () => {\n\(body)\n})()); } catch (e) { return failure(e); }"
            outcome = try await view.callAsyncJavaScript(run, contentWorld: .page) as? [String: Any] ?? [:]
        }
        let thrown = (outcome["error"] as? [String]).map { ["type": "object", "subtype": "error", "className": $0[0], "description": $0[1]] }
            ?? (outcome["thrown"] as? [String: Any]).map { remoteObject($0["value"]) }
        guard let thrown else { return ["result": remoteObject(outcome["value"])] }
        return ["result": thrown, "exceptionDetails": ["text": "Uncaught", "exception": thrown]]
    }

    /// Nook's own world, where the page's CSP does not forbid eval and the page cannot replace globals.
    private static let world = WKContentWorld.world(name: "NookDebugger")

    /// A value as returnByValue sends it, and a thrown one.
    private static let settle = #"""
        const plain = v => {
          if (v === undefined) return {};
          if (v === null || ['string', 'number', 'boolean'].includes(typeof v)) return {value: v};
          try { return {value: JSON.parse(JSON.stringify(v) ?? 'null')}; } catch { return {value: String(v)}; }
        };
        const failure = e => e instanceof Error
          ? {error: [String(e.name), `${e.name}: ${e.message}${e.stack ? '\n' + e.stack : ''}`]}
          : {thrown: plain(e)};
        """#

    /// Indirect eval: global scope and the completion value, as Chrome's evaluate.
    private static let evaluation = settle + #"""
        let value;
        try {
          value = (0, eval)(expression);
        } catch (e) {
          // CSP refusing eval, or in replMode code eval cannot parse (top-level await, return): no
          // code ran, so it runs again as an async function. CSP refuses the Function constructor
          // too, which a page does not replace; `throw 0` first parses it all and runs none.
          const cspRefuses = () => { try { new ((() => {}).constructor)(''); } catch (p) { return p instanceof EvalError; } };
          const unparsed = () => { try { (0, eval)('throw 0;\n' + expression); } catch (p) { return p instanceof SyntaxError; } };
          if ((e instanceof EvalError && cspRefuses()) || (replMode && e instanceof SyntaxError && unparsed())) return {retry: true, ...failure(e)};
          return failure(e);
        }
        try { return plain(awaitPromise ? await value : value); } catch (e) { return failure(e); }
        """#

    /// The code as an async function body that returns its completion value: `return (…)` around
    /// the last expression statement, seen through the bare and labelled blocks that end the code, at
    /// any depth, past `;` and `break label`, as in the extension's wrapper (measured in 1.0.109: a
    /// labelled block holding a bare block holding the code). A brace closing any other block (a loop's,
    /// a condition's, a function's, a class's, an object's) ends the tail, so such code runs whole. A
    /// statement that cannot be an expression statement (a block, function or class declaration) is
    /// never wrapped. The longest such expression wins, so a line continuing the one above stays in it.
    /// Null when the code is no async function body at all.
    private static let rewrite = #"""
        const AsyncFunction = (async () => {}).constructor;
        let made = 0;
        const parses = body => { made++; try { new AsyncFunction(body); return true; } catch { return false; } };
        if (!parses(code)) return null;
        // The tokens, enough to pair braces: comments, and what strings, templates and regular expressions hold, are
        // skipped. A block is bare when its `{` starts a statement (first, or after `;`, `{` or `}`) or follows a label.
        // The tokens only propose where the last statement starts and ends; the engine's parses decide whether
        // a proposal is kept. Each parse below says what it vouches for. One decision is left to the tokens: whether the
        // statement is a declaration (see `declares`).
        // Where the tokens cannot know what JavaScript reads, the code stays unrewritten: a lone `\r`, U+2028
        // or U+2029 (they end a `//` comment, and the join test below drops what the tokens skip as one); a `-->` after a
        // comment on its line; a `/` after `}` (block or object), or after `of`, `yield` or `await` (each a name
        // somewhere: `await` in a nested function that is not async); a string or regular expression that meets a line
        // break, and unpaired parentheses (the tokens are out of step). A `/` after `)` opens a regular expression only
        // after the head of `if`, `while`, `for` or `with`; after `.` it divides, after the spread `...` it opens one.
        if (/\r(?!\n)|[\u2028\u2029]/.test(code)) return code;
        const tokens = [], open = [], parens = [], word = /(?!\s)[\w$\u0080-\uffff]/;
        // A `word` holds no white space, Unicode's included (U+00A0 parts `function` from its name).
        // After `debugger`, `break` or `continue` a `/` cannot divide: it opens a regular expression on the next line.
        const regexAfter = /^(return|typeof|instanceof|in|new|delete|void|throw|case|do|else|extends|debugger|break|continue)$/;
        const starts = t => !t || t.text === ';' || t.text === '{' || t.text === '}';
        let i = 0, from = 0;
        const push = (text, kind, bare, extra) => tokens.push({ text, kind, bare, start: from, end: i, ...extra });
        const lineEnd = () => { const n = code.indexOf('\n', i); i = n < 0 ? code.length : n; };
        // Where the line of a `-->` at i starts, looked for no further back than the token before it: each look crosses
        // only the gap since that token, so all of them together stay linear in the length of the code.
        const lineStart = t => { let b = i; while (b > (t ? t.end : 0) && code[b - 1] !== '\n') b--; return b; };
        // A template's text up to its end or its next `${`.
        const template = () => {
          for (; i < code.length; i++) {
            if (code[i] === '\\') i++;
            else if (code[i] === '`') { i++; push('`', 'value'); return true; }
            else if (code[i] === '$' && code[i + 1] === '{') { i += 2; open.push(null); push('${', 'punct'); return true; }
          }
          return false;
        };
        while (i < code.length) {
          const c = code[i], t = tokens[tokens.length - 1];
          from = i;
          if (/\s/.test(c)) i++;
          // Annex B's HTML-like comments: `<!--` anywhere a token starts, `-->` first on its line.
          else if ((c === '/' && code[i + 1] === '/') || code.startsWith('<!--', i)) lineEnd();
          else if (code.startsWith('-->', i) && (!t || lineStart(t) > t.end)) {
            if (/\S/.test(code.slice(lineStart(t), i))) return code;
            lineEnd();
          }
          else if (c === '/' && code[i + 1] === '*') { const n = code.indexOf('*/', i + 2); if (n < 0) return code; i = n + 2; }
          else if (c === '"' || c === "'") {
            for (i++; i < code.length && code[i] !== c; i++) {
              if (code[i] === '\n') return code;
              if (code[i] === '\\') { i++; if (code[i] === '\r' && code[i + 1] === '\n') i++; }
            }
            if (i++ >= code.length) return code;
            push(c, 'value');
          } else if (c === '`') { i++; if (!template()) return code; }
          else if (c === '/' && t && (t.text === '}' || (t.kind === 'word' && !t.name && /^(of|yield|await)$/.test(t.text)))) return code;
          else if (c === '/' && (!t || (t.kind === 'punct' && !']}.'.includes(t.text) && t.text !== '++' && t.text !== '--' && (t.text !== ')' || t.head))
                                 || (t.kind === 'word' && !t.name && regexAfter.test(t.text)))) {
            let inClass = false;
            for (i++; i < code.length && (inClass || code[i] !== '/'); i++) {
              if (code[i] === '\n') return code;
              if (code[i] === '\\') { i++; if (code[i] === '\n') return code; }
              else if (code[i] === '[') inClass = true; else if (code[i] === ']') inClass = false;
            }
            if (i++ >= code.length) return code;
            while (i < code.length && word.test(code[i])) i++;
            push('/', 'value');
          } else if (word.test(c) || c === '#') {
            const start = i++, before = tokens[tokens.length - 2];
            while (i < code.length && word.test(code[i])) i++;
            // A property name is never a keyword: a private `#name`, and a word after `.` or `?.`, unless that `.` ends a
            // number (`1. in x`).
            // ponytail: after a fraction or a legacy octal number the `.` is taken for a number's end (`1.5.in / 2` and
            // `07.in / 2` read `in` as the operator), so the tokens run out of step and the parses below decide; `break`,
            // `continue` and `debugger` after such a `.` are misread the same way (answers only); read numbers whole if
            // such code turns up.
            push(code.slice(start, i), 'word', undefined, { name: c === '#' || (!!t && t.text === '.' && !(before && /^[\d_]+$/.test(before.text))) });
          } else if (c === '(') {
            // A head's `(`: of `if`, `while`, `for`, `for await` or `with`. A method of that name is read as a head too.
            const before = tokens[tokens.length - 2];
            parens.push(!!t && t.kind === 'word' && !t.name && (/^(if|while|for|with)$/.test(t.text)
                        || (t.text === 'await' && !!before && before.text === 'for' && !before.name)));
            i++;
            push('(', 'punct');
          } else if (c === ')') {
            if (!parens.length) return code;
            i++;
            push(')', 'punct', undefined, { head: parens.pop() });
          } else if (c === '{') {
            const before = tokens[tokens.length - 2], third = tokens[tokens.length - 3];
            i++;
            // A bare block keeps where it opens (one past its brace, so never 0).
            open.push((starts(t) || (t.text === ':' && !!before && before.kind === 'word' && starts(third))) && i);
            push('{', 'punct');
          } else if (c === '}') {
            if (!open.length) return code;
            const bare = open.pop();
            i++;
            if (bare === null) { if (!template()) return code; } else push('}', 'punct', bare);
          } else if (code.startsWith('...', i)) { i += 3; push('...', 'punct'); }
          else if ((c === '+' || c === '-' || c === '<') && code[i + 1] === c) { i += 2; push(c + c, 'punct'); }
          else { i++; push(c, 'punct'); }
        }
        if (open.length || parens.length) return code;
        // The tail: `;`, `break label` and the braces of bare blocks. The last expression statement ends before it.
        let k = tokens.length;
        const blocks = [];
        for (;;) {
          const t = tokens[k - 1];
          if (t && t.bare) blocks.push(t.bare - 1);
          if (t && (t.text === ';' || t.text === 'break' || t.bare)) k--;
          else if (t && t.kind === 'word' && k > 1 && tokens[k - 2].text === 'break') k -= 2;
          else break;
        }
        const end = k ? tokens[k - 1].end : 0;
        if (!end) return code;
        // U+0001 parses inside a string, template, regular expression or comment (outside an escape) and never between
        // tokens: where it parses at the end, the end lies in such text, and the code stays unrewritten.
        // The labelled text puts a label before each bare block of the tail and a `break` to it at the end: it parses only
        // where each of those braces opens a block statement that holds the end.
        const probe = (at, text) => parses(code.slice(0, at) + text + code.slice(at));
        // Its labels start with one `$` more than the longest run of `$` in the code, each escaped `$` (`\u{24}` with any
        // leading zeros, or the four-digit form) read as one: no name the code holds can be one of them, so each `break`
        // can reach only the label written here. One pass over the code finds that run.
        const plain = code.replace(/\\u(?:\{0*24\}|0024)/g, () => '$');
        let run = 0, labelled = '', at = 0;
        for (const m of plain.matchAll(/\$+/g)) run = Math.max(run, m[0].length);
        const mark = '$'.repeat(run + 1);
        blocks.forEach((b, n) => { labelled += `${code.slice(at, b)} ${mark}${n}:`; at = b; });
        labelled += code.slice(at, end) + blocks.map((_, n) => `;break ${mark}${n}`).join('') + code.slice(end);
        if (probe(end, '\x01') || (blocks.length && !parses(labelled))) return code;
        // ponytail: the search stops once `budget` parses are made, those above included (its last candidate may add 4):
        // 300 for code up to 50 KB, and for larger code as many as keep one call to some 15 MB of parsed text, never
        // fewer than 30, because this runs on the page's thread; so a long last statement in very large code answers
        // undefined. A line costs a parse, a line holding braces or a statement more: with 300, a last statement keeps
        // its answer up to some 290 lines, rows of objects up to some 98, a callback's body up to some 73.
        const budget = Math.max(30, Math.min(300, Math.floor(15e6 / code.length)));
        let best = null, j = tokens.length - 1;
        for (let s = end; s >= 0 && made < budget; s--) {
          if (s > 0 && !';{}\n'.includes(code[s - 1])) continue;
          while (j >= 0 && tokens[j].end > s) j--;
          const next = tokens[j + 1], after = tokens[j + 2];
          // Inside a token (a template's text, a string's line continuation), or behind a `;`, `{` or `}` the tokens take
          // for a comment's text: not tried. Where that is right, the `break;` probe below refuses it too; where the tokens
          // are wrong and the `;` is code, the statement after it may open with a declaration they cannot see.
          if ((next && next.start < s) || (s > 0 && code[s - 1] !== '\n' && (j < 0 || tokens[j].end !== s))) continue;
          // After a line break, joined with a space the code must no longer parse: the statement above ends at the
          // break. It must parse with `;` in the break and with a line break and `;`. Where the tokens
          // end `above` inside a regular expression, or a string not right after a backslash, that line break ends it there
          // and the third text fails. Right after a string's backslash (a line continuation), inside a template's text or
          // a comment, the first two texts differ only in that text, so both parse or neither.
          // A refusal ends the search if it has kept a candidate, so a break the code runs across is never crossed.
          if (code[s - 1] === '\n' && j >= 0) {
            const above = code.slice(0, tokens[j].end), below = code.slice(next ? next.start : s);
            if (parses(above + ' ' + below) || !parses(above + ';' + below) || !parses(above + '\n;' + below)) { if (best) break; continue; }
          }
          // A declaration in `return (` still parses but loses its hoisting or its binding, so no parse vouches for this
          // test: it reads the first tokens at the candidate, so no comment between them can hide a declaration.
          const declares = next && (/^(\{|@|function|class)$/.test(next.text)
                                    || (after && ((next.text === 'async' && after.text === 'function') || (next.text === 'let' && after.text === '['))));
          // The space keeps `return` from joining a name that ends just before the candidate (`a\u{62}` + `return`).
          const body = `${code.slice(0, s)} return (${code.slice(s, end)}\n)${code.slice(end)}`;
          // `break;` parses at the candidate only inside a loop or a `switch`, or inside text or a comment: where it parses,
          // the candidate is refused, so it never lies in text and its `return` never cuts a loop short.
          if (!declares && parses(body) && !probe(s, 'break;')) best = body; else if (best) break;
        }
        return best ?? code;
        """#

    // MARK: - Parameters

    private static let invalidParameters = DebuggerProtocolError(code: -32602, message: "Invalid parameters")

    /// A JSON number from the client, or 0; never NaN or infinite.
    private static func number(_ value: Any?) -> Double {
        let double = (value as? NSNumber)?.doubleValue ?? 0
        return double.isFinite ? double : 0
    }
}
