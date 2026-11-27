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
//  mouse()). Key and mouse events wait in WebKit until the page has handled the one before, while
//  inserted text and scripts go at once, so input commands answer once the page has handled them
//  (see waitUntilHandled()).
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
    static func run(_ method: String, _ params: [String: Any], in view: WKWebView) async throws -> [String: Any] {
        _ = guards
        do {
            switch method {
            case "Page.captureScreenshot": return try await screenshot(params, view)
            case "Page.getFrameTree": return try await frameTree(view)
            case "Runtime.evaluate": return try await evaluate(params, view)
            case "Input.dispatchMouseEvent": try await mouse(params, view); await waitUntilHandled(view)
            case "Input.dispatchKeyEvent": try key(params, view); await waitUntilHandled(view)
            case "Input.insertText": view.insertText(params["text"] as? String ?? "")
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
            configuration.snapshotWidth = NSNumber(value: rect.width / view.magnification * number(clip["scale"] ?? 1))
        }
        let image = try await view.takeSnapshot(configuration: configuration)
        let jpeg = params["format"] as? String == "jpeg"
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let data = bitmap.representation(using: jpeg ? .jpeg : .png,
                                               properties: jpeg ? [.compressionFactor: number(params["quality"] ?? 80) / 100] : [:])
        else { throw DebuggerProtocolError(code: -32000, message: "Unable to capture screenshot") }
        return ["data": data.base64EncodedString()]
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
    /// and any menu it caught has closed.
    private static func pressOpeningMenu(_ event: NSEvent, _ view: WKWebView) async {
        let fired: Bool? = await withCheckedContinuation { done in
            // Sent before the press, so the page listens by the time the press arrives.
            view.callAsyncJavaScript(watchContextMenu, arguments: [:], in: nil, in: world) {
                done.resume(returning: (try? $0.get()) as? Bool)
            }
            menuDeadline = Date() + 0.5
            send(event, to: view)
        }
        var handled = fired == false
        if fired == true {
            // The page finished handling the press before this runs, so defaultPrevented is final.
            handled = (try? await view.callAsyncJavaScript("return nookContextMenu.defaultPrevented", contentWorld: world)) as? Bool == true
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

    private static func key(_ params: [String: Any], _ view: WKWebView) throws {
        let type = params["type"] as? String
        let text = params["text"] as? String ?? ""
        if type == "char" { return view.insertText(text) }
        guard type == "keyDown" || type == "rawKeyDown" || type == "keyUp" else { throw invalidParameters }
        let mac = macKey(params["code"] as? String ?? "") ?? macKey(params["key"] as? String ?? "")
        // With text WebKit types it; without, the key's own character drives its key binding (Backspace, arrows).
        let characters = text.isEmpty ? mac?.characters ?? "" : text
        guard let event = NSEvent.keyEvent(
            with: type == "keyUp" ? .keyUp : .keyDown, location: .zero, modifierFlags: modifiers(params),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: mac?.keyCode ?? 0xFFFF)
        else { throw invalidParameters }
        if event.type == .keyUp { return view.keyUp(with: event) }
        sentKeys = sentKeys.suffix(15) + [event]
        view.keyDown(with: event)
    }

    /// Returns once the page has handled the event just handed to the view, or after 500 ms. WebKit holds key and
    /// mouse events until the page has handled the one before, and sends inserted text and scripts at once, so an
    /// answer on handing over let the client's next command overtake the event (measured on a page slow to handle
    /// keys: insertText typed before a Backspace sent ahead of it). A script sent now follows the event to the page
    /// and answers after its acknowledgement. A page that cannot answer (a dialog, a long script, no process) only
    /// delays the command.
    private static func waitUntilHandled(_ view: WKWebView) async {
        let (answered, done) = AsyncStream.makeStream(of: Void.self)
        view.callAsyncJavaScript("", arguments: [:], in: nil, in: world) { _ in done.finish() }
        let bound = Task { try? await Task.sleep(for: .milliseconds(500)); done.finish() }
        for await _ in answered {}
        bound.cancel()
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
            // shortcut: this path awaits a returned promise even without awaitPromise; the extension always sets it.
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
    /// the last expression statement, ahead of a `break label` and the braces closing its block, as
    /// in the block the extension wraps code in. A statement that cannot be an expression statement
    /// (a block, function or class declaration) is never wrapped, and braces closing a loop or block
    /// are not a tail, so a trailing loop runs whole. The longest such expression wins, so a line
    /// continuing the one above stays in it. Null when the code is no async function body at all.
    private static let rewrite = #"""
        const AsyncFunction = (async () => {}).constructor;
        const parses = body => { try { new AsyncFunction(body); return true; } catch { return false; } };
        if (!parses(code)) return null;
        const tail = /^[\s;]*(break\s+[\w$]+[\s;]*(\}[\s;]*)*)?$/;
        const declaration = /^(\s|\/\/[^\n]*\n|\/\*[\s\S]*?\*\/)*(\{|function\b|async\s+function\b|class\b|let\s*\[)/;
        // shortcut: 300 parses at most; past that, long code returns undefined instead of its last value.
        let tries = 300;
        for (let end = code.search(/[\s;]*(break\s+[\w$]+[\s;]*(\}[\s;]*)*)?$/); end <= code.length && tries > 0; end++) {
          if (!tail.test(code.slice(end))) continue;
          let best = null;
          for (let i = end; i >= 0 && tries > 0; i--) {
            if (i > 0 && !';{}\n'.includes(code[i - 1])) continue;
            tries--;
            const statement = code.slice(i, end);
            const body = `${code.slice(0, i)}return (${statement}\n)${code.slice(end)}`;
            if (!declaration.test(statement) && parses(body)) best = body; else if (best) break;
          }
          if (best) return best;
        }
        return code;
        """#

    // MARK: - Parameters

    private static let invalidParameters = DebuggerProtocolError(code: -32602, message: "Invalid parameters")

    /// A JSON number from the client, or 0; never NaN or infinite.
    private static func number(_ value: Any?) -> Double {
        let double = (value as? NSNumber)?.doubleValue ?? 0
        return double.isFinite ? double : 0
    }
}
