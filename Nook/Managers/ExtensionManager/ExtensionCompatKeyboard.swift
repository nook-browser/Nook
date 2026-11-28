// Licensed under GPL-3.0. See LICENSE.
//
//  ExtensionCompatKeyboard.swift
//  Nook
//
//  Who may move the keyboard into or out of an extension's side panel. WebKit makes a web view first responder when its
//  page calls `focus()`, also from a view that does not hold the keyboard (measured: an offscreen tab's page took
//  it from the hosted chat), and AppKit has the old first responder resign before the new one is asked. Remove when WebKit
//  leaves the first responder alone for a page that does not hold the keyboard. Foundation and WebKit only, so the bridge
//  check compiles it as it is.
//

import Foundation
import WebKit

/// A web view whose first responder changes the gate judges (`ExtensionCompatKeyboard`): the tab's page, a panel's page,
/// a panel's hosted frame.
@MainActor
protocol KeyboardHolder: NSView {}

@MainActor
final class ExtensionCompatKeyboard {
    /// The panel a view belongs to (its page view or its hosted frame's view), as an identity; nil outside every panel.
    var panel: (NSView) -> AnyObject? = { _ in nil }
    /// The view that gets the keyboard when the one a refused request took it from has gone: the tab's page.
    var fallback: (NSWindow) -> NSView? = { _ in nil }
    /// Whether a request into a panel is refused while `control`, a native text field, holds the keyboard. It gets the
    /// keyboard back with its text and selection; a field that ends its editing when it loses the keyboard is not.
    var refusesForNative: (_ control: NSView) -> Bool = { _ in true }

    @MainActor
    private final class Watched {
        var observation: NSKeyValueObservation?
        /// The first responder before the change under way: AppKit reports a change before the new first responder's
        /// `becomeFirstResponder` runs (measured).
        weak var previous: NSResponder?
        /// The control whose field editor just gave the keyboard to the window, and the editor's selection: AppKit ends a
        /// text field's editing that way, and takes the editor out of the window, before it asks the new first responder
        /// (measured), so the window is not what held the keyboard. Until the run loop runs.
        weak var editing: NSView?
        var editingSelection: [NSValue] = []
        /// The holder a refused request gives the keyboard back to on the next turn, with the selection to put back.
        weak var restoring: NSView?
        var selection: [NSValue] = []
    }
    private var watched: [ObjectIdentifier: Watched] = [:]
    /// The window whose person's mouse-down or key-down AppKit is dispatching now. The run loop does not run while AppKit
    /// dispatches an event, and a page's request arrives from a run loop source, so the mark ends when the run loop runs.
    private weak var dispatching: NSWindow?
    private var observer: CFRunLoopObserver?
    /// The view Nook is handing the keyboard to now (`moveKeyboard`).
    private weak var handing: NSView?

    /// Follows a window's first responder from now on.
    func watch(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard watched[id] == nil else { return }
        let entry = Watched()
        entry.observation = window.observe(\.firstResponder, options: [.old, .new]) { [weak entry] _, change in
            MainActor.assumeIsolated {
                guard let entry else { return }
                let old = change.oldValue ?? nil, new = change.newValue ?? nil
                entry.previous = old
                if new is NSWindow, let editor = old as? NSTextView, editor.isFieldEditor {
                    entry.editing = editor.delegate as? NSView
                    entry.editingSelection = editor.selectedRanges
                } else if new is NSWindow {
                    entry.editing = nil
                }
            }
        }
        watched[id] = entry
        watchRunLoop()
    }

    func forget(_ window: NSWindow) {
        watched[ObjectIdentifier(window)] = nil
    }

    /// The person's mouse-down or key-down in `window` is being dispatched: what AppKit does with it is theirs.
    func personActs(in window: NSWindow) {
        dispatching = window
    }

    /// A mark of the event or of the field editor's hand-over lasts until the run loop runs again.
    private func watchRunLoop() {
        guard observer == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, 0) {
            [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.dispatching = nil
                self.watched.values.forEach { $0.editing = nil }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    /// Moves the keyboard for the person or for Nook: never refused.
    func moveKeyboard(to view: NSView, in window: NSWindow) {
        handing = view
        defer { handing = nil }
        window.makeFirstResponder(view)
    }

    /// The view a refused request will give the keyboard back to in `window`, if one is pending.
    func restoring(in window: NSWindow) -> NSView? {
        watched[ObjectIdentifier(window)]?.restoring
    }

    /// `leaving` closes, hides or goes in this turn: a restore pending for it or for a view inside it gives the keyboard to
    /// `instead`, as the hand-over away from it does, so the keyboard never ends on the window or on a view that is gone.
    func redirectRestore(from leaving: NSView, to instead: NSView, in window: NSWindow) {
        guard let entry = watched[ObjectIdentifier(window)], entry.restoring?.isDescendant(of: leaving) == true else { return }
        entry.restoring = instead
        entry.selection = []
    }

    private func isTheirs(_ window: NSWindow) -> Bool {
        dispatching === window || handing != nil || NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
    }

    /// From a judged view's `becomeFirstResponder`. Into a panel, from anywhere outside that panel, and out of a panel into
    /// a page, only the person (a mouse-down or key-down being dispatched) or Nook (`moveKeyboard`) moves the keyboard; a
    /// page's request is refused and the holder gets the keyboard back on the next turn. Inside one panel (its page and its
    /// own hosted frame) a page may move it, as in Chrome, where the frame is part of the panel's page. VoiceOver and Switch
    /// Control move focus the way a page does, so with either on nothing is refused.
    /// ponytail: a Tab key that WebKit passes out of a page later, as it does, is refused across a panel's boundary, since
    /// panels are not in the key view loop; put them in it if Tab must cross.
    /// ponytail: a focus another assistive app (not VoiceOver or Switch Control) sets arrives like a page's `focus()` and
    /// is refused (measured with a probe setting `AXFocused` from another process); to tell it apart, watch for
    /// `AXEnhancedUserInterface` or `AXManualAccessibility` set on the application.
    func mayBecomeFirstResponder(_ view: NSView) -> Bool {
        guard let window = view.window, let entry = watched[ObjectIdentifier(window)] else { return true }
        // While a refused request's restore is pending the window holds the keyboard, for the holder that gets it back.
        guard let holder = (entry.previous as? NSView) ?? entry.editing ?? entry.restoring, holder !== view, holder.window === window,
              !isTheirs(window) else { return true }
        let into = panel(view), from = panel(holder)
        let refused = into != nil ? into !== from && (holder is KeyboardHolder || refusesForNative(holder)) : from != nil
        guard refused else { return true }
        restore(holder, in: window, entry)
        return false
    }

    /// AppKit makes the window first responder when the new one refuses. The holder, or the tab's page when the holder has
    /// gone, gets the keyboard back on the next turn; one restore per turn, however many requests were refused.
    private func restore(_ holder: NSView, in window: NSWindow, _ entry: Watched) {
        guard entry.restoring == nil else { return }
        entry.restoring = holder
        entry.selection = holder === entry.editing ? entry.editingSelection : []
        DispatchQueue.main.async { [weak self, weak window, weak entry] in
            guard let self, let window, let entry else { return }
            // Read now: the holder's panel or frame may have gone meanwhile and sent the restore elsewhere.
            let holder = entry.restoring, selection = entry.selection
            entry.restoring = nil
            entry.selection = []
            // The person or Nook gave the keyboard to something else meanwhile.
            guard window.firstResponder === window else { return }
            guard let target = holder?.window === window ? holder : self.fallback(window) else { return }
            self.moveKeyboard(to: target, in: window)
            if target === holder, !selection.isEmpty, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
                editor.selectedRanges = selection
            }
        }
    }
}
