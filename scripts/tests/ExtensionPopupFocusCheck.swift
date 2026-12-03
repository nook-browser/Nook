// Licensed under GPL-3.0. See LICENSE.
//
//  swiftc Nook/Managers/ExtensionManager/ExtensionPopupFocus.swift scripts/tests/ExtensionPopupFocusCheck.swift -o /tmp/x && /tmp/x
//
//  WebKit's extension popup popover clears its parent window's first responder as it closes.
//  With ExtensionPopupFocus.keepParentFocus a real popup must leave that responder alone.
//  The window sits off screen and the app is never activated.

import AppKit
import WebKit

final class Field: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
final class Check: NSObject, WKWebExtensionControllerDelegate, NSPopoverDelegate {
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    let field = Field(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
    var context: WKWebExtensionContext!
    var fixed = false
    var kept: [Bool] = []

    func webExtensionController(
        _ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
        for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard let popover = action.popupPopover else { fatalError("no popover") }
        if fixed { ExtensionPopupFocus.keepParentFocus }
        popover.animates = false
        popover.delegate = self
        popover.show(relativeTo: field.bounds, of: field, preferredEdge: .maxY)
        precondition(popover.isShown, "popover did not show")
        completionHandler(nil)
        // The click that dismisses the popup focuses a field first.
        precondition(window.makeFirstResponder(field))
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        kept.append(window.firstResponder === field)
        DispatchQueue.main.async { self.next() }
    }

    func next() {
        if kept.count == 2 {
            print("first responder kept: WebKit alone \(kept[0]), with keepParentFocus \(kept[1])")
            if kept[0] { print("note: this WebKit no longer clears the responder; keepParentFocus may be dead code") }
            precondition(kept[1], "the field lost first responder with keepParentFocus")
            print("ExtensionPopupFocusCheck passed")
            exit(0)
        }
        fixed = kept.count == 1
        context.performAction(for: nil)
    }
}

@main
struct ExtensionPopupFocusCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("popup-focus-\(getpid())")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! #"{"manifest_version":3,"name":"Popup","version":"1","action":{"default_popup":"popup.html"}}"#
            .write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try! "<!doctype html><body style='width:200px;height:100px'>popup</body>"
            .write(to: dir.appendingPathComponent("popup.html"), atomically: true, encoding: .utf8)

        let check = Check()
        check.window.contentView?.addSubview(check.field)
        check.window.orderFrontRegardless()
        let controller = WKWebExtensionController(configuration: .nonPersistent())
        controller.delegate = check

        Task { @MainActor in
            let ext = try! await WKWebExtension(resourceBaseURL: dir)
            check.context = WKWebExtensionContext(for: ext)
            try! controller.load(check.context)
            check.next()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { fatalError("timed out") }
        withExtendedLifetime(controller) { app.run() }
    }
}
