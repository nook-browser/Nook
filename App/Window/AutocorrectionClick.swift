// Licensed under GPL-3.0. See LICENSE.
//
//  AutocorrectionClick.swift
//  Nook
//
//  While WebKit's autocorrection bubble shows, AppKit spends the next click in the window on accepting the correction: the
//  view under the pointer gets neither the keyboard nor the click (measured, Task 21: no first responder change, no
//  mouseDown). Ending the correction just before a browser window dispatches a click lets the click through; the correction
//  is accepted, as AppKit's own handling of that click accepts it. The bubble is a window of its own, so its close button
//  still rejects. Remove when AppKit delivers that click.
//

import AppKit
import WebKit

@MainActor
enum AutocorrectionClick {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let window = event.window, TitlebarDragRegion.isBrowserWindow(window) {
                MainActor.assumeIsolated { endCorrections(in: window, at: event.locationInWindow) }
            }
            return event
        }
    }

    /// The bubble of the web view that holds the keyboard, and the clicked page's, which shows one for its own field when it
    /// moves its focus while another view holds the keyboard (measured).
    private static func endCorrections(in window: NSWindow, at point: NSPoint) {
        // A page's refused request leaves the window first responder until its holder gets the keyboard back.
        let holder = window.firstResponder as? WKWebView ?? ExtensionSidePanelHost.shared.keyboard.restoring(in: window) as? WKWebView
        let clicked = window.contentView?.hitTest(point).flatMap { sequence(first: $0, next: \.superview).first { $0 is WKWebView } }
        for view in [holder, clicked].compactMap({ $0 }) { NSSpellChecker.shared.dismissCorrectionIndicator(for: view) }
    }
}
