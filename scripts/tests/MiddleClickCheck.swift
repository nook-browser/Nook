// Licensed under GPL-3.0. See LICENSE.
//
//  swiftc Packages/NookWeb/Sources/NookWeb/WKNavigationAction+MiddleClick.swift scripts/tests/MiddleClickCheck.swift -o /tmp/x && /tmp/x
//
//  WebKit sends a middle click on a link to the navigation delegate as a load in the link's own
//  frame. The shipped test for it must say yes to that load, target=_blank included, and no to
//  a left click. Real clicks on a real web view off screen; nothing is ever loaded.

import AppKit
import WebKit

final class Recorder: NSObject, WKNavigationDelegate {
    var loaded = false
    var clicks: [Bool] = []
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if loaded { clicks.append(action.nookIsMiddleClickedLink) }
        decisionHandler(loaded ? .cancel : .allow)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }
}

@main
struct MiddleClickCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        /// Clicks a link that fills the page and returns what the shipped test said of each load WebKit asked about.
        func click(_ button: CGMouseButton, attributes: String = "") -> [Bool] {
            let recorder = Recorder()
            let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            web.navigationDelegate = recorder
            window.contentView = web
            web.loadHTMLString("<body style='margin:0'><a href='https://example.com/' \(attributes) style='display:block;height:300px'>link</a>", baseURL: URL(string: "https://example.org/"))
            window.orderBack(nil)
            for _ in 0..<100 where !recorder.loaded { spin(0.1) }
            precondition(recorder.loaded, "the page never loaded")
            spin(0.3)
            // An event with no window reads its location as the view's own, so the point is the link's middle.
            func send(_ type: CGEventType) -> NSEvent {
                let point = CGPoint(x: 200, y: NSScreen.screens[0].frame.height - 150)
                let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)!
                event.setIntegerValueField(.mouseEventClickState, value: 1)
                return NSEvent(cgEvent: event)!
            }
            if button == .center {
                web.otherMouseDown(with: send(.otherMouseDown))
                spin(0.05)
                web.otherMouseUp(with: send(.otherMouseUp))
            } else {
                web.mouseDown(with: send(.leftMouseDown))
                spin(0.05)
                web.mouseUp(with: send(.leftMouseUp))
            }
            for _ in 0..<15 where recorder.clicks.isEmpty { spin(0.1) }
            window.close()
            return recorder.clicks
        }

        let left = click(.left)
        precondition(left == [false], "a left click on a link must ask once and not read as a middle click, got \(left)")
        // A WebKit that asks nothing for a middle click has nothing to cancel; one that asks must be recognized.
        let middle = click(.center)
        precondition(middle.allSatisfy { $0 }, "a middle click's load was not recognized")
        let blank = click(.center, attributes: "target=_blank")
        precondition(blank.allSatisfy { $0 }, "a middle click's load to a new window was not recognized")
        print("MiddleClickCheck passed (WebKit asked about \(middle.count + blank.count) of 2 middle clicks)")
    }
}
